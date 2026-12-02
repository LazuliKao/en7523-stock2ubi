const std = @import("std");
const c = std.c;
const os = @import("os.zig");
const http = @import("http.zig");
const mtd = @import("mtd.zig");
const layout = @import("layout.zig");
const bootstrap = @import("bootstrap.zig");
const factory = @import("factory.zig");
const tar = @import("tar.zig");
const eql = std.mem.eql;
const gpa = std.heap.page_allocator;

const html = @embedFile("index.html");
const upload_type = "application/octet-stream";
const max_mtd_text = 16 * 1024;
const zeroes: [2 * tar.block_size]u8 = @splat(0);
var buffer: [64 * 1024]u8 = undefined;
var write_buf: [layout.peb_size]u8 = undefined;
var upload: [bootstrap.max_bl_size + bootstrap.max_fip_size]u8 = undefined;
var factory_image: [factory.size]u8 = undefined;
var factory_window: [std.compress.flate.max_window_len]u8 = undefined;

const Options = struct {
    ip: [4]u8 = @splat(0),
    port: u16 = 3333,
    backup_only: bool = false,
    check: bool = false,
};

fn parseListen(opt: *Options, text: []const u8) !void {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return error.InvalidListenAddress;
    var parts = std.mem.splitScalar(u8, text[0..colon], '.');
    for (&opt.ip) |*value| {
        const part = parts.next() orelse return error.InvalidListenAddress;
        value.* = std.fmt.parseInt(u8, part, 10) catch return error.InvalidListenAddress;
    }
    opt.port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return error.InvalidListenAddress;
    if (parts.next() != null or opt.port == 0) return error.InvalidListenAddress;
}

fn parseOptions(args: std.process.Args) !?Options {
    var iterator = std.process.Args.Iterator.init(args);
    _ = iterator.skip();
    var opt: Options = .{};
    while (iterator.next()) |arg| {
        if (eql(u8, arg, "--help") or eql(u8, arg, "-h")) {
            std.debug.print("Usage: en7523-stock2ubi [--listen IPv4:PORT] [--backup-only | --check]\n", .{});
            return null;
        } else if (eql(u8, arg, "--check")) {
            opt.check = true;
        } else if (eql(u8, arg, "--backup-only")) {
            opt.backup_only = true;
        } else if (eql(u8, arg, "--listen")) {
            try parseListen(&opt, iterator.next() orelse return error.InvalidListenAddress);
        } else return error.UnknownArgument;
    }
    if (opt.check and opt.backup_only) return error.ConflictingArguments;
    return opt;
}

fn preflight(partitions: []const layout.Partition) !void {
    // Before an upload is available, only check blocks common to all valid sizes.
    var targets = try mtd.Targets.openChecked(partitions, bootstrap.end(1));
    targets.close();
}

const Session = struct {
    partitions: []const layout.Partition,
    backup_only: bool,
    preflight_error: ?anyerror = null,
    flash_started: bool = false,
};

pub fn main(init: std.process.Init.Minimal) !void {
    const opts = (try parseOptions(init.args)) orelse return;
    if (c.geteuid() != 0) return error.RootRequired;
    try mtd.validateStock();
    var mtd_text: [max_mtd_text]u8 = undefined;
    const partitions = try mtd.readPartitions(gpa, &mtd_text);
    defer gpa.free(partitions);
    if (opts.check) {
        try preflight(partitions);
        try lockMemory();
        std.debug.print("HL202 stock layout, writable MTD geometry and minimum bootstrap range checks passed. The full range is checked after upload. No write was performed.\n", .{});
        return;
    }

    var session: Session = .{ .partitions = partitions, .backup_only = opts.backup_only };
    if (!opts.backup_only) preflight(partitions) catch |err| {
        session.preflight_error = err;
        std.log.err("flash preflight: {s}; backups are available", .{@errorName(err)});
    };

    const listener = try http.listener(opts.ip, opts.port);
    defer os.close(listener);
    if (std.mem.allEqual(u8, &opts.ip, 0)) {
        std.log.info("Open http://<device-ip>:{d}/", .{opts.port});
    } else {
        std.log.info("Open http://{d}.{d}.{d}.{d}:{d}/", .{ opts.ip[0], opts.ip[1], opts.ip[2], opts.ip[3], opts.port });
    }

    while (true) {
        const fd = c.accept4(listener, null, null, c.SOCK.CLOEXEC);
        switch (c.errno(fd)) {
            .SUCCESS => {},
            .INTR, .CONNABORTED => continue,
            else => |err| return os.fail("accept", err),
        }
        const reboot_now = serve(fd, &session) catch |err| failed: {
            std.log.err("HTTP connection: {s}", .{@errorName(err)});
            break :failed false;
        };
        os.close(fd);
        if (reboot_now) {
            c.sync();
            try os.reboot();
        }
    }
}

fn serve(fd: c.fd_t, session: *Session) !bool {
    try http.setTimeouts(fd);
    var header_buf: [http.max_header]u8 = undefined;
    const request = http.receive(fd, &header_buf) catch |err| {
        if (err != error.SocketClosed and err != error.SystemCallFailed)
            try http.reply(fd, "400 Bad Request", "无效 HTTP 请求。\n");
        return false;
    };
    const path = request.path;

    if (eql(u8, request.method, "GET") and request.length == 0) {
        if (eql(u8, path, "/")) {
            try serveIndex(fd, session);
        } else if (eql(u8, path, "/factory.bin")) {
            prepareFactory(session.partitions) catch |err| {
                std.log.err("factory export: {s}", .{@errorName(err)});
                try http.reply(fd, "500 Internal Server Error", "无法从原厂 reservearea 生成 factory.bin。请下载原始分区并查看设备日志。\n");
                return false;
            };
            try http.head(fd, "200 OK", upload_type, factory.size, "factory.bin");
            try os.sendAll(fd, &factory_image);
        } else if (eql(u8, path, "/backup.tar")) {
            if (session.flash_started) {
                try http.reply(fd, "409 Conflict", "已开始写入，本次运行中不再提供原厂备份。\n");
            } else {
                try backupAll(fd, session.partitions);
            }
        } else if (std.mem.startsWith(u8, path, "/backup/")) {
            const index = std.fmt.parseInt(u32, path["/backup/".len..], 10) catch null;
            const partition = if (index) |i| layout.byIndex(session.partitions, i) else null;
            if (partition == null) {
                try http.reply(fd, "404 Not Found", "分区不存在。\n");
            } else if (session.flash_started) {
                try http.reply(fd, "409 Conflict", "已开始写入，本次运行中不再提供原厂备份。\n");
            } else {
                try backupOne(fd, partition.?);
            }
        } else try http.reply(fd, "404 Not Found", "页面不存在。\n");
    } else if (eql(u8, request.method, "POST") and eql(u8, path, "/flash")) {
        return flashRequest(fd, session, request);
    } else if (eql(u8, request.method, "GET") or eql(u8, request.method, "POST")) {
        try http.reply(fd, "404 Not Found", "页面不存在。\n");
    } else try http.reply(fd, "405 Method Not Allowed", "不支持此请求。\n");
    return false;
}

fn serveIndex(fd: c.fd_t, session: *const Session) !void {
    const mode: []const u8 = if (session.flash_started)
        "已尝试写入；本次运行已锁定。若写入报错，请保持通电并查看 Telnet 日志。"
    else if (session.backup_only)
        "当前为仅备份模式。"
    else if (session.preflight_error) |err|
        @errorName(err)
    else
        "";
    var data: std.Io.Writer.Allocating = .init(gpa);
    defer data.deinit();
    try std.json.Stringify.value(.{
        .mode = mode,
        .partitions = session.partitions,
        .limits = .{ .bl = bootstrap.max_bl_size, .fip = bootstrap.max_fip_size },
    }, .{}, &data.writer);
    const json = data.written();
    // Kernel partition names are data, including any '<' inside a script block.
    const escaped_len = json.len + 5 * std.mem.count(u8, json, "<");

    @setEvalBranchQuota(4 * html.len);
    const prefix = "id=\"device-data\">";
    const placeholder = "null";
    const marker = prefix ++ placeholder ++ "</script>";
    const at = comptime std.mem.indexOf(u8, html, marker).? + prefix.len;
    try http.head(fd, "200 OK", "text/html; charset=utf-8", html.len - placeholder.len + escaped_len, null);
    try os.sendAll(fd, html[0..at]);
    var parts = std.mem.splitScalar(u8, json, '<');
    try os.sendAll(fd, parts.first());
    while (parts.next()) |part| {
        try os.sendAll(fd, "\\u003c");
        try os.sendAll(fd, part);
    }
    try os.sendAll(fd, html[at + placeholder.len ..]);
}

fn nameFor(out: *[80]u8, partition: layout.Partition) ![]const u8 {
    // Keep the kernel label in the UI; only use filename-safe characters in TAR and HTTP.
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

fn backupOne(fd: c.fd_t, partition: layout.Partition) !void {
    const source = try mtd.open(partition.index, false);
    defer os.close(source);
    var name_buf: [80]u8 = undefined;
    try http.head(fd, "200 OK", upload_type, partition.size, try nameFor(&name_buf, partition));
    try streamPartition(fd, source, partition.size);
}

fn prepareFactory(partitions: []const layout.Partition) !void {
    const fd = try mtd.openFactory(try layout.byName(partitions, factory.reserve_name));
    defer os.close(fd);
    var source: factory.Source = undefined;
    try mtd.readAt(fd, factory.almac_offset, &source.almac);
    try mtd.readAt(fd, factory.serial_offset, &source.serial);
    try mtd.readAt(fd, factory.eeprom_offset, &source.eeprom);
    try mtd.readAt(fd, factory.bob_offset, &source.bob);
    try factory.render(&factory_image, &factory_window, &source);
}

fn backupAll(fd: c.fd_t, partitions: []const layout.Partition) !void {
    const sources = try gpa.alloc(c.fd_t, partitions.len);
    defer gpa.free(sources);
    @memset(sources, -1);
    defer for (sources) |source| {
        if (source >= 0) os.close(source);
    };
    var len: u64 = zeroes.len;
    for (partitions, sources) |p, *source| {
        len += tar.block_size + @as(u64, p.size) + tar.padding(p.size);
        source.* = try mtd.open(p.index, false);
    }
    try http.head(fd, "200 OK", "application/x-tar", len, "hl202-stock-backup.tar");
    for (partitions, sources) |p, source| {
        var name_buf: [80]u8 = undefined;
        const h = tar.header(try nameFor(&name_buf, p), p.size);
        try os.sendAll(fd, &h);
        try streamPartition(fd, source, p.size);
        try os.sendAll(fd, zeroes[0..tar.padding(p.size)]);
    }
    try os.sendAll(fd, &zeroes);
    std.log.info("all {d} stock partitions streamed", .{partitions.len});
}

fn flashRequest(fd: c.fd_t, session: *Session, request: http.Request) !bool {
    if (session.backup_only or session.preflight_error != null or session.flash_started) {
        try http.reply(fd, "409 Conflict", "当前状态不可刷写，请查看页面和 Telnet 日志。\n");
        return false;
    }
    const bl_length = request.bl_length orelse 0;
    if (!bootstrap.validUploadSize(bl_length, request.length) or !eql(u8, request.content_type, upload_type)) {
        try http.reply(fd, "400 Bad Request", "BL1+BL2 / FIP 上传大小或类型错误。\n");
        return false;
    }
    const body = upload[0..request.length];
    @memcpy(body[0..request.body_prefix.len], request.body_prefix);
    try os.readExact(fd, body[request.body_prefix.len..]);
    install(session, body[0..bl_length], body[bl_length..]) catch |err| {
        if (session.flash_started) std.log.err("NAND may be partially programmed; keep the device powered", .{});
        try reportFlashError(fd, err);
        return false;
    };
    std.log.info("bootstrap and first eraseblock verified; rebooting into U-Boot", .{});
    http.reply(fd, "200 OK", "引导区已写入并读回校验，即将重启。\n请将电脑直连千兆口的网卡改为 192.168.1.2/24，访问 http://192.168.1.1/。\n首次启动正式 OpenWrt 前，请按下方步骤写入本机 factory.bin。\n") catch |err|
        std.log.err("flash result response: {s}", .{@errorName(err)});
    return true;
}

fn reportFlashError(fd: c.fd_t, err: anyerror) !void {
    std.log.err("flash: {s}", .{@errorName(err)});
    var buf: [192]u8 = undefined;
    try http.reply(fd, "500 Internal Server Error", try std.fmt.bufPrint(&buf, "刷写失败：{s}。详情见 Telnet 日志。\n", .{@errorName(err)}));
}

fn install(session: *Session, bl: []const u8, fip: []const u8) !void {
    var mtd_text: [max_mtd_text]u8 = undefined;
    const partitions = try mtd.readPartitions(gpa, &mtd_text);
    defer gpa.free(partitions);
    var targets = try mtd.Targets.openChecked(partitions, bootstrap.end(fip.len));
    defer targets.close();
    var seq: u32 = 0;
    try os.random(std.mem.asBytes(&seq));
    seq = @max(seq, 1);
    try lockMemory();
    session.flash_started = true;
    for (0..bootstrap.blockCount(fip.len)) |i| {
        bootstrap.render(&write_buf, i, fip, seq);
        try targets.writeVerify(@intCast((1 + i) * layout.peb_size), &write_buf);
    }
    @memset(&write_buf, 0xff);
    @memcpy(write_buf[0..bl.len], bl);
    try targets.writeVerify(0, &write_buf);
}

fn lockMemory() !void {
    // Keep the binary and flash workspace resident across erasure of the old boot path.
    _ = try os.check("mlockall", c.mlockall(.{ .CURRENT = true }));
}
