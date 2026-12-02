const std = @import("std");
const c = std.c;
const os = @import("os.zig");
const layout = @import("layout.zig");

pub const table_capacity = 16 * 1024;

const Info = extern struct {
    kind: u8,
    flags: u32,
    size: u32,
    erase_size: u32,
    write_size: u32,
    oob_size: u32,
    padding: u64,
};
const Erase = extern struct { start: u32, length: u32 };

fn ioc(direction: u32, number: u32, comptime T: type) c_int {
    return @bitCast((direction << 30) | (@as(u32, @sizeOf(T)) << 16) | ('M' << 8) | number);
}

comptime {
    if (@sizeOf(Info) != 32 or @offsetOf(Info, "flags") != 4 or @sizeOf(Erase) != 8)
        @compileError("unexpected Linux MTD UAPI struct layout");
}

pub fn devicePath(buf: []u8, index: usize) ![:0]u8 {
    return std.mem.printSentinel(buf, "/dev/mtd{d}", .{index}, 0);
}

pub fn open(index: usize, writable: bool) !c.fd_t {
    var buf: [32]u8 = undefined;
    const path = try devicePath(&buf, index);
    const rc = c.open(path.ptr, .{ .ACCMODE = if (writable) .RDWR else .RDONLY, .CLOEXEC = true });
    if (c.errno(rc) != .SUCCESS) std.log.err("{s}: {s}", .{ path, if (writable) "read/write" else "read-only" });
    return os.check("open MTD", rc);
}

pub fn info(fd: c.fd_t) !Info {
    var value: Info = undefined;
    _ = try os.check("MEMGETINFO", c.ioctl(fd, ioc(2, 1, Info), &value));
    return value;
}

pub fn seek(fd: c.fd_t, offset: u32) !void {
    if (try os.check("MTD seek", c.lseek(fd, offset, 0)) != offset) return error.MtdSeekMismatch;
}

pub fn readAt(fd: c.fd_t, offset: u32, data: []u8) !void {
    try seek(fd, offset);
    try os.readExact(fd, data);
}

pub fn readPartitions(gpa: std.mem.Allocator, buf: []u8) ![]layout.Partition {
    return layout.parseProcMtd(gpa, try os.readText("/proc/mtd", buf));
}

pub fn offsetOf(index: u32) !u32 {
    var path_buf: [80]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "/sys/class/mtd/mtd{d}/offset", .{index}, 0);
    var buf: [64]u8 = undefined;
    const text = try os.readText(path, &buf);
    return std.fmt.parseInt(u32, text, 0) catch error.InvalidMtdOffset;
}

pub fn isBadBlock(fd: c.fd_t, at: u32) !bool {
    var offset: i64 = at;
    return (try os.check("MEMGETBADBLOCK", c.ioctl(fd, ioc(1, 11, i64), &offset))) != 0;
}

pub fn eraseBlock(fd: c.fd_t, start: u32, length: u32) !void {
    var erase: Erase = .{ .start = start, .length = length };
    _ = try os.check("MEMERASE", c.ioctl(fd, ioc(1, 2, Erase), &erase));
}
