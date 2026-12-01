const std = @import("std");

pub const peb_size = 0x20000;
pub const page_size = 0x800;
pub const oob_size = 0x80;
pub const data_offset = 2 * page_size;
pub const leb_size = peb_size - data_offset;
pub const reserve = 12;

pub const Partition = struct { name: []const u8, size: u32 };
pub const partitions = [_]Partition{
    .{ .name = "bootloader", .size = 0x00080000 },
    .{ .name = "romfile", .size = 0x00040000 },
    .{ .name = "kernel", .size = 0x00420aed },
    .{ .name = "rootfs", .size = 0x01ae0000 },
    .{ .name = "tclinux", .size = 0x02800000 },
    .{ .name = "kernel_slave", .size = 0x00420aed },
    .{ .name = "rootfs_slave", .size = 0x01ae0000 },
    .{ .name = "tclinux_slave", .size = 0x02800000 },
    .{ .name = "opt0", .size = 0x01000000 },
    .{ .name = "opt1", .size = 0x01000000 },
    .{ .name = "ubifs", .size = 0x06600000 },
    .{ .name = "config", .size = 0x00200000 },
    .{ .name = "reservearea", .size = 0x00240000 },
};

pub const Device = struct { index: usize, base: u32 };
pub const devices = [_]Device{
    .{ .index = 0, .base = 0 },
    .{ .index = 1, .base = 0x80000 },
    .{ .index = 4, .base = 0xc0000 },
};

pub const Block = struct { device: usize, offset: u32 };
pub fn blockAt(abs: u32) ?Block {
    if (abs % peb_size != 0) return null;
    for (devices, 0..) |dev, i| {
        if (abs >= dev.base and abs - dev.base <= partitions[dev.index].size - peb_size)
            return .{ .device = i, .offset = abs - dev.base };
    }
    return null;
}

pub const PartitionSet = std.StaticBitSet(partitions.len);

pub fn validateProcMtd(text: []const u8) !void {
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    if (!std.mem.startsWith(u8, lines.next() orelse return error.UnexpectedMtdMap, "dev:"))
        return error.UnexpectedMtdMap;
    var found: PartitionSet = .empty;
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const id = fields.next() orelse return error.UnexpectedMtdMap;
        if (id.len < 5 or !std.mem.startsWith(u8, id, "mtd") or id[id.len - 1] != ':')
            return error.UnexpectedMtdMap;
        const index = std.fmt.parseInt(usize, id[3 .. id.len - 1], 10) catch return error.UnexpectedMtdMap;
        if (index >= partitions.len or found.isSet(index)) return error.UnexpectedMtdMap;
        const size = std.fmt.parseInt(u32, fields.next() orelse "", 16) catch return error.UnexpectedMtdMap;
        const erase = std.fmt.parseInt(u32, fields.next() orelse "", 16) catch return error.UnexpectedMtdMap;
        const name = fields.next() orelse return error.UnexpectedMtdMap;
        if (name.len < 2 or name[0] != '"' or name[name.len - 1] != '"' or fields.next() != null or
            !std.mem.eql(u8, name[1 .. name.len - 1], partitions[index].name) or
            size != partitions[index].size or erase != peb_size)
            return error.UnexpectedMtdMap;
        found.set(index);
    }
    if (found.count() != partitions.len) return error.UnexpectedMtdMap;
}
