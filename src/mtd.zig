const std = @import("std");
const c = std.c;
const os = @import("os.zig");
const layout = @import("layout.zig");
const bootstrap = @import("bootstrap.zig");
const factory = @import("factory.zig");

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

fn info(fd: c.fd_t) !Info {
    var value: Info = undefined;
    _ = try os.check("MEMGETINFO", c.ioctl(fd, ioc(2, 1, Info), &value));
    return value;
}

fn seek(fd: c.fd_t, offset: u32) !void {
    if (try os.check("MTD seek", c.lseek(fd, offset, 0)) != offset) return error.MtdSeekMismatch;
}

pub fn readAt(fd: c.fd_t, offset: u32, data: []u8) !void {
    try seek(fd, offset);
    try os.readExact(fd, data);
}

pub fn validateStock() !void {
    var buf: [256]u8 = undefined;
    const release = try os.readText("/proc/sys/kernel/osrelease", &buf);
    if (!std.mem.eql(u8, release, "5.4.55")) return error.UnsupportedStockKernel;
    const compatible = try os.readText("/proc/device-tree/compatible", &buf);
    if (!std.mem.eql(u8, compatible, "econet,en7523")) return error.UnsupportedBoard;
}

pub fn readPartitions(gpa: std.mem.Allocator, buf: []u8) ![]layout.Partition {
    return layout.parseProcMtd(gpa, try os.readText("/proc/mtd", buf));
}

fn offsetOf(index: u32) !u32 {
    var path_buf: [80]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "/sys/class/mtd/mtd{d}/offset", .{index}, 0);
    var buf: [64]u8 = undefined;
    const text = try os.readText(path, &buf);
    return std.fmt.parseInt(u32, text, 0) catch error.InvalidMtdOffset;
}

pub fn openFactory(partition: layout.Partition) !c.fd_t {
    if (partition.size < factory.min_reserve_size) return error.UnknownStockFactoryLayout;
    const fd = try open(partition.index, false);
    errdefer os.close(fd);
    var magic: [factory.magic.len]u8 = undefined;
    try readAt(fd, factory.magic_offset, &magic);
    if (!std.mem.eql(u8, &magic, factory.magic)) return error.UnknownStockFactoryLayout;
    return fd;
}

pub const Targets = struct {
    end: u32,
    map: layout.FlashMap = .{},
    fds: [layout.write_parents.len]c.fd_t = @splat(-1),

    pub fn openChecked(partitions: []const layout.Partition, end: u32) !Targets {
        if (end < bootstrap.end(1) or end > bootstrap.end(bootstrap.max_fip_size) or end % layout.peb_size != 0)
            return error.InvalidFlashRange;
        try validateStock();
        const reserve = try layout.byName(partitions, factory.reserve_name);
        os.close(try openFactory(reserve));
        if (end > try offsetOf(reserve.index)) return error.InvalidFlashRange;

        var self: Targets = .{ .end = end };
        errdefer self.close();
        for (layout.write_parents, &self.fds) |name, *fd| {
            if (self.map.covered >= end) break;
            const partition = try layout.byName(partitions, name);
            try self.map.append(try offsetOf(partition.index), partition.size);
            fd.* = try open(partition.index, true);
            const m = try info(fd.*);
            if (m.kind != 4 or m.size != partition.size or m.erase_size != partition.erase_size or m.erase_size != layout.peb_size or
                m.write_size != layout.page_size or m.oob_size != layout.oob_size)
                return error.UnexpectedNandGeometry;
            if ((m.flags & 0x400) == 0) return error.MtdNotWritable;
        }
        var abs: u32 = 0;
        while (abs < end) : (abs += layout.peb_size) {
            const block = self.map.blockAt(abs) orelse return error.InvalidFlashRange;
            var offset: i64 = block.offset;
            const rc = try os.check("MEMGETBADBLOCK", c.ioctl(self.fds[block.device], ioc(1, 11, i64), &offset));
            if (rc != 0) return error.BadBlockInBootstrap;
        }
        return self;
    }

    pub fn close(self: *Targets) void {
        for (&self.fds) |*fd| {
            if (fd.* >= 0) os.close(fd.*);
            fd.* = -1;
        }
    }

    pub fn writeVerify(self: *const Targets, abs: u32, data: *const [layout.peb_size]u8) !void {
        if (abs >= self.end) return error.InvalidFlashRange;
        const block = self.map.blockAt(abs) orelse return error.InvalidFlashRange;
        const fd = self.fds[block.device];
        std.log.info("programming NAND offset 0x{x:0>8}", .{abs});
        var erase: Erase = .{ .start = block.offset, .length = layout.peb_size };
        _ = try os.check("MEMERASE", c.ioctl(fd, ioc(1, 2, Erase), &erase));
        for (0..layout.peb_size / layout.page_size) |i| {
            const offset = i * layout.page_size;
            const page = data[offset..][0..layout.page_size];
            if (std.mem.allEqual(u8, page, 0xff)) continue;
            try seek(fd, block.offset + @as(u32, @intCast(offset)));
            const n = try os.check("MTD page write", c.write(fd, page, page.len));
            if (n != page.len) return error.MtdShortWrite;
        }
        try seek(fd, block.offset);
        var actual: [layout.page_size]u8 = undefined;
        for (0..layout.peb_size / layout.page_size) |i| {
            try os.readExact(fd, &actual);
            if (!std.mem.eql(u8, &actual, data[i * layout.page_size ..][0..layout.page_size]))
                return error.MtdReadbackMismatch;
        }
    }
};
