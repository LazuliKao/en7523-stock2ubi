const std = @import("std");

pub const peb_size = 0x20000;
pub const page_size = 0x800;
pub const oob_size = 0x80;
pub const data_offset = 2 * page_size;
pub const leb_size = peb_size - data_offset;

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
