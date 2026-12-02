const std = @import("std");

pub const peb_size = 0x20000;
pub const page_size = 0x800;
pub const oob_size = 0x80;
pub const data_offset = 2 * page_size;
pub const leb_size = peb_size - data_offset;
pub const Partition = struct { index: u32, name: []const u8, size: u32, erase_size: u32 };

/// Parse the kernel's current MTD table. Names reference the input buffer.
pub fn parseProcMtd(gpa: std.mem.Allocator, text: []const u8) ![]Partition {
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    if (!std.mem.startsWith(u8, lines.next() orelse return error.UnexpectedMtdMap, "dev:"))
        return error.UnexpectedMtdMap;
    var result: std.ArrayList(Partition) = .empty;
    errdefer result.deinit(gpa);
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const id = fields.next() orelse return error.UnexpectedMtdMap;
        if (id.len < 5 or !std.mem.startsWith(u8, id, "mtd") or id[id.len - 1] != ':')
            return error.UnexpectedMtdMap;
        const index_text = id[3 .. id.len - 1];
        for (index_text) |ch| if (!std.ascii.isDigit(ch)) return error.UnexpectedMtdMap;
        const index = std.fmt.parseInt(u32, index_text, 10) catch return error.UnexpectedMtdMap;
        if (byIndex(result.items, index) != null) return error.UnexpectedMtdMap;
        const size = std.fmt.parseInt(u32, fields.next() orelse "", 16) catch return error.UnexpectedMtdMap;
        const erase = std.fmt.parseInt(u32, fields.next() orelse "", 16) catch return error.UnexpectedMtdMap;
        const quoted = std.mem.trimEnd(u8, fields.rest(), " \t");
        if (quoted.len < 3 or quoted[0] != '"' or quoted[quoted.len - 1] != '"' or size == 0 or erase == 0)
            return error.UnexpectedMtdMap;
        const name = quoted[1 .. quoted.len - 1];
        if (!std.unicode.utf8ValidateSlice(name)) return error.UnexpectedMtdMap;
        try result.append(gpa, .{ .index = index, .name = name, .size = size, .erase_size = erase });
    }
    if (result.items.len == 0) return error.UnexpectedMtdMap;
    return result.toOwnedSlice(gpa);
}

pub fn byIndex(partitions: []const Partition, index: u32) ?Partition {
    for (partitions) |p| if (p.index == index) return p;
    return null;
}

pub fn byName(partitions: []const Partition, name: []const u8) !Partition {
    var match: ?Partition = null;
    for (partitions) |p| {
        if (!std.mem.eql(u8, p.name, name)) continue;
        if (match != null) return error.AmbiguousMtdName;
        match = p;
    }
    return match orelse error.MissingMtdPartition;
}

// Only these HL202 parent partitions may back writes. Their MTD numbers,
// boundaries and the number needed for a given FIP come from the live device.
pub const write_parents = [_][]const u8{ "bootloader", "romfile", "tclinux" };
pub const Block = struct { device: usize, offset: u32 };
pub const FlashMap = struct {
    starts: [write_parents.len]u32 = undefined,
    count: usize = 0,
    covered: u32 = 0,

    pub fn append(self: *FlashMap, start: u32, size: u32) !void {
        if (self.count == self.starts.len or start != self.covered or size == 0 or size % peb_size != 0)
            return error.InvalidFlashRange;
        self.covered = std.math.add(u32, start, size) catch return error.InvalidFlashRange;
        self.starts[self.count] = start;
        self.count += 1;
    }

    pub fn blockAt(self: *const FlashMap, abs: u32) ?Block {
        if (abs % peb_size != 0 or abs >= self.covered) return null;
        var i = self.count;
        while (i > 0) {
            i -= 1;
            if (abs >= self.starts[i]) return .{ .device = i, .offset = abs - self.starts[i] };
        }
        return null;
    }
};
