const std = @import("std");
const c = std.c;
const os = @import("os.zig");

pub const max_header = 8192;
const eql = std.mem.eql;

pub const Request = struct {
    method: []const u8,
    path: []const u8,
    length: usize = 0,
    bl_length: ?usize = null,
    write_factory: ?bool = null,
    content_type: []const u8 = "",
    body_prefix: []const u8 = "",
};

fn parseLength(value: []const u8) !usize {
    if (value.len == 0) return error.InvalidRequest;
    for (value) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidRequest;
    return std.fmt.parseInt(usize, value, 10) catch error.InvalidRequest;
}

pub fn parse(bytes: []const u8) !Request {
    var lines = std.mem.splitSequence(u8, bytes, "\r\n");
    var first = std.mem.splitScalar(u8, lines.next() orelse return error.InvalidRequest, ' ');
    const method = first.next() orelse return error.InvalidRequest;
    const target = first.next() orelse return error.InvalidRequest;
    const version = first.next() orelse return error.InvalidRequest;
    if (first.next() != null or (!eql(u8, version, "HTTP/1.1") and !eql(u8, version, "HTTP/1.0")) or
        target.len == 0 or target[0] != '/') return error.InvalidRequest;
    for (target) |ch| if (ch <= 32 or ch == 127) return error.InvalidRequest;
    const q = std.mem.indexOfScalar(u8, target, '?');
    var result: Request = .{ .method = method, .path = target[0 .. q orelse target.len] };
    var length_seen = false;
    var type_seen = false;
    while (lines.next()) |line| {
        const sep = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidRequest;
        const key = line[0..sep];
        if (key.len == 0) return error.InvalidRequest;
        for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return error.InvalidRequest;
        const value = std.mem.trim(u8, line[sep + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(key, "Content-Length")) {
            if (length_seen) return error.InvalidRequest;
            result.length = try parseLength(value);
            length_seen = true;
        } else if (std.ascii.eqlIgnoreCase(key, "X-BL-Length")) {
            if (result.bl_length != null) return error.InvalidRequest;
            result.bl_length = try parseLength(value);
        } else if (std.ascii.eqlIgnoreCase(key, "X-Write-Factory")) {
            if (result.write_factory != null) return error.InvalidRequest;
            result.write_factory = if (eql(u8, value, "1")) true else if (eql(u8, value, "0")) false else return error.InvalidRequest;
        } else if (std.ascii.eqlIgnoreCase(key, "Content-Type")) {
            if (type_seen) return error.InvalidRequest;
            result.content_type = value;
            type_seen = true;
        } else if (std.ascii.eqlIgnoreCase(key, "Transfer-Encoding") or std.ascii.eqlIgnoreCase(key, "Expect")) {
            return error.UnsupportedRequest;
        }
    }
    return result;
}

pub fn receive(fd: c.fd_t, buf: *[max_header]u8) !Request {
    var len: usize = 0;
    while (len < buf.len) {
        const n = try os.read(fd, buf[len..]);
        if (n == 0) return error.SocketClosed;
        len += n;
        if (std.mem.indexOf(u8, buf[0..len], "\r\n\r\n")) |end| {
            var result = try parse(buf[0..end]);
            result.body_prefix = buf[end + 4 .. len];
            if (result.body_prefix.len > result.length) return error.InvalidRequest;
            return result;
        }
    }
    return error.HeaderTooLarge;
}

pub fn head(fd: c.fd_t, status: []const u8, content_type: []const u8, len: u64, filename: ?[]const u8) !void {
    var buf: [1024]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&buf, "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n" ++
        "Connection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n" ++
        "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\n", .{ status, content_type, len });
    try os.sendAll(fd, prefix);
    if (filename) |name| try os.sendAll(fd, try std.fmt.bufPrint(&buf, "Content-Disposition: attachment; filename=\"{s}\"\r\n", .{name}));
    try os.sendAll(fd, "\r\n");
}

pub fn reply(fd: c.fd_t, status: []const u8, message: []const u8) !void {
    try head(fd, status, "text/plain; charset=utf-8", message.len, null);
    try os.sendAll(fd, message);
}

pub fn listener(ip: [4]u8, port: u16) !c.fd_t {
    const fd = try os.check("socket", c.socket(c.AF.INET, c.SOCK.STREAM | c.SOCK.CLOEXEC, 0));
    errdefer os.close(fd);
    const yes: c_int = 1;
    _ = try os.check("SO_REUSEADDR", c.setsockopt(fd, c.SOL.SOCKET, c.SO.REUSEADDR, &yes, @sizeOf(c_int)));
    const addr: c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(ip) };
    _ = try os.check("bind", c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.in)));
    _ = try os.check("listen", c.listen(fd, 8));
    return fd;
}

pub fn setTimeouts(fd: c.fd_t) !void {
    // SO_*TIMEO uses the kernel's old timeval ABI (two native longs).
    const Timeval = extern struct { sec: c_long, usec: c_long };
    const timeout: Timeval = .{ .sec = 15, .usec = 0 };
    _ = try os.check("SO_RCVTIMEO", c.setsockopt(fd, c.SOL.SOCKET, c.SO.RCVTIMEO, &timeout, @sizeOf(Timeval)));
    _ = try os.check("SO_SNDTIMEO", c.setsockopt(fd, c.SOL.SOCKET, c.SO.SNDTIMEO, &timeout, @sizeOf(Timeval)));
}
