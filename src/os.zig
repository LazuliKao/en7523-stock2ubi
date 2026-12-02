const std = @import("std");
const linux = std.os.linux;
const c = std.c;

pub fn fail(comptime op: []const u8, err: c.E) error{SystemCallFailed} {
    std.log.err("{s}: errno={d} ({s})", .{ op, @backingInt(err), @tagName(err) });
    return error.SystemCallFailed;
}

pub fn check(comptime op: []const u8, rc: anytype) !@TypeOf(rc) {
    const err = c.errno(rc);
    if (err != .SUCCESS) return fail(op, err);
    return rc;
}

pub fn close(fd: c.fd_t) void {
    _ = c.close(fd);
}

pub fn read(fd: c.fd_t, buf: []u8) !usize {
    while (true) {
        const rc = c.read(fd, buf.ptr, buf.len);
        switch (c.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            else => |err| return fail("read", err),
        }
    }
}

pub fn readExact(fd: c.fd_t, buf: []u8) !void {
    var pos: usize = 0;
    while (pos < buf.len) {
        const n = try read(fd, buf[pos..]);
        if (n == 0) return error.UnexpectedEndOfFile;
        pos += n;
    }
}

pub fn sendAll(fd: c.fd_t, buf: []const u8) !void {
    var pos: usize = 0;
    while (pos < buf.len) {
        const rc = c.send(fd, @ptrCast(buf[pos..].ptr), buf.len - pos, c.MSG.NOSIGNAL);
        switch (c.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return error.SocketClosed;
                pos += @intCast(rc);
            },
            .INTR => continue,
            else => |err| return fail("send", err),
        }
    }
}

pub fn readText(path: [:0]const u8, buf: []u8) ![]const u8 {
    return (try readTextFile(path, buf, false)) orelse unreachable;
}

pub fn readOptionalText(path: [:0]const u8, buf: []u8) !?[]const u8 {
    return readTextFile(path, buf, true);
}

fn readTextFile(path: [:0]const u8, buf: []u8, optional: bool) !?[]const u8 {
    const rc = c.open(path.ptr, .{ .CLOEXEC = true });
    if (optional and (c.errno(rc) == .NOENT or c.errno(rc) == .NOTDIR)) return null;
    if (c.errno(rc) != .SUCCESS) std.log.err("opening {s}", .{path});
    const fd = try check("open", rc);
    defer close(fd);
    var pos: usize = 0;
    while (pos < buf.len) {
        const n = try read(fd, buf[pos..]);
        if (n == 0) return std.mem.trim(u8, buf[0..pos], " \t\r\n\x00");
        pos += n;
    }
    return error.TextFileTooLarge;
}

pub fn random(buf: []u8) !void {
    const fd = try check("open /dev/urandom", c.open("/dev/urandom", .{ .CLOEXEC = true }));
    defer close(fd);
    try readExact(fd, buf);
}

pub fn reboot() !void {
    // MTD character device closes and explicit readback precede this call.
    var rest: c.timespec = .{ .sec = 1, .nsec = 0 };
    while (true) {
        const req = rest;
        const rc = c.nanosleep(&req, &rest);
        if (c.errno(rc) != .INTR) break;
    }
    const rc = linux.reboot(.MAGIC1, .MAGIC2, .RESTART, null);
    const err = linux.errno(rc);
    return fail("reboot", err);
}
