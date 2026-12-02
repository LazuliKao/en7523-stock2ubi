const std = @import("std");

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
