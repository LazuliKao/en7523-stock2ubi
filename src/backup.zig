const std = @import("std");
const c = std.c;
const http = @import("http.zig");
const mtd = @import("mtd.zig");
const os = @import("os.zig");
const Partition = @import("layout.zig").Partition;
const tar = @import("tar.zig");

const zeroes: [2 * tar.block_size]u8 = @splat(0);
var buffer: [64 * 1024]u8 = undefined;

pub fn check(partitions: []const Partition) !void {
    for (partitions) |p| os.close(try mtd.open(p.index, false));
}

fn nameFor(out: *[80]u8, partition: Partition) ![]const u8 {
    // Keep the kernel label in the UI; use filename-safe characters in TAR and HTTP.
    var safe: [60]u8 = undefined;
    const n = @min(safe.len, partition.name.len);
    for (safe[0..n], partition.name[0..n]) |*dest, ch|
        dest.* = if (std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-' or ch == '_') ch else '_';
    return std.fmt.bufPrint(out, "mtd{d:0>2}-{s}.bin", .{ partition.index, safe[0..n] });
}

fn streamPartition(fd: c.fd_t, source: c.fd_t, size: usize) !void {
    var left = size;
    while (left != 0) {
        const chunk = buffer[0..@min(left, buffer.len)];
        try os.readExact(source, chunk);
        try os.sendAll(fd, chunk);
        left -= chunk.len;
    }
}

pub fn one(fd: c.fd_t, partition: Partition) !void {
    const source = mtd.open(partition.index, false) catch {
        return http.reply(fd, "500 Internal Server Error", "无法打开此 MTD 分区，请查看设备日志。\n");
    };
    defer os.close(source);
    var name_buf: [80]u8 = undefined;
    try http.head(fd, "200 OK", "application/octet-stream", partition.size, try nameFor(&name_buf, partition));
    try streamPartition(fd, source, partition.size);
}

pub fn all(fd: c.fd_t, partitions: []const Partition, filename: []const u8) !void {
    const gpa = std.heap.page_allocator;
    const sources = try gpa.alloc(c.fd_t, partitions.len);
    defer gpa.free(sources);
    @memset(sources, -1);
    defer for (sources) |source| {
        if (source >= 0) os.close(source);
    };
    var len: u64 = zeroes.len;
    for (partitions, sources) |p, *source| {
        len += tar.block_size + @as(u64, p.size) + tar.padding(p.size);
        source.* = mtd.open(p.index, false) catch {
            return http.reply(fd, "500 Internal Server Error", "部分 MTD 分区无法打开，请尝试单独下载并查看设备日志。\n");
        };
    }
    try http.head(fd, "200 OK", "application/x-tar", len, filename);
    for (partitions, sources) |p, source| {
        var name_buf: [80]u8 = undefined;
        const h = tar.header(try nameFor(&name_buf, p), p.size);
        try os.sendAll(fd, &h);
        try streamPartition(fd, source, p.size);
        try os.sendAll(fd, zeroes[0..tar.padding(p.size)]);
    }
    try os.sendAll(fd, &zeroes);
    std.log.info("all {d} MTD partitions streamed", .{partitions.len});
}
