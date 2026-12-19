const std = @import("std");
const c = std.c;
const os = @import("os.zig");
const http = @import("http.zig");
const mtd = @import("mtd.zig");
const layout = @import("layout.zig");
const hl202 = @import("hl202/stock.zig");
const backup = @import("backup.zig");
const eql = std.mem.eql;
const gpa = std.heap.page_allocator;

const html = @embedFile("index.html");
const upload_type = "application/octet-stream";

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

const Profile = enum { hl202_du_c };

fn detectProfile() ?Profile {
    const matches = hl202.detect() catch |err| {
        std.log.warn("HL202 probe: {s}; using generic MTD mode", .{@errorName(err)});
        return null;
    };
    return if (matches) .hl202_du_c else null;
}

const Session = struct {
    partitions: []const layout.Partition,
    profile: ?Profile,
    backup_only: bool,
    preflight_error: ?anyerror = null,
    flash_started: bool = false,
};

pub fn main(init: std.process.Init.Minimal) !void {
    const opts = (try parseOptions(init.args)) orelse return;
    if (c.geteuid() != 0) return error.RootRequired;
    var mtd_text: [mtd.table_capacity]u8 = undefined;
    const partitions = try mtd.readPartitions(gpa, &mtd_text);
    defer gpa.free(partitions);
    const profile = detectProfile();
    if (opts.check) {
        try backup.check(partitions);
        if (profile) |device| switch (device) {
            .hl202_du_c => {
                try hl202.preflight(partitions);
                try hl202.lockMemory();
                std.debug.print("HL202-DU-C: MTD read access, writable NAND geometry and minimum bootstrap range checks passed. The full range is checked after upload. No write was performed.\n", .{});
            },
        } else std.debug.print("Generic MTD: {d} partition device(s) opened read-only. No migration profile detected.\n", .{partitions.len});
        return;
    }

    var session: Session = .{ .partitions = partitions, .profile = profile, .backup_only = opts.backup_only };
    if (profile) |device| {
        std.log.info("detected migration profile: {s}", .{@tagName(device)});
        if (!opts.backup_only) switch (device) {
            .hl202_du_c => hl202.preflight(partitions) catch |err| {
                session.preflight_error = err;
                std.log.err("flash preflight: {s}; backups are available", .{@errorName(err)});
            },
        };
    } else std.log.info("generic MTD backup mode ({d} partitions)", .{partitions.len});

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
    const verified = std.mem.startsWith(u8, request.path, "/verified/");
    const path = if (verified) request.path["/verified".len..] else request.path;

    if (eql(u8, request.method, "GET") and request.length == 0) {
        if (eql(u8, path, "/")) {
            try serveIndex(fd, session);
        } else if (eql(u8, path, "/factory.bin")) {
            const profile = session.profile orelse {
                try http.reply(fd, "404 Not Found", "当前设备不支持校准数据导出。\n");
                return false;
            };
            var name_buf: [40]u8 = undefined;
            const data = (switch (profile) {
                .hl202_du_c => hl202.factoryExport(session.partitions, &name_buf),
            }) catch |err| {
                std.log.err("factory export: {s}", .{@errorName(err)});
                try http.reply(fd, "500 Internal Server Error", "无法从原厂 reservearea 生成 factory.bin。请下载原始分区并查看设备日志。\n");
                return false;
            };
            try backup.image(fd, data.image, data.name, verified);
        } else if (eql(u8, path, "/backup.tar")) {
            if (session.flash_started) {
                try http.reply(fd, "409 Conflict", "已开始写入，本次运行中不再提供原厂备份。\n");
            } else {
                var name_buf: [40]u8 = undefined;
                const name = if (session.profile) |device| switch (device) {
                    .hl202_du_c => hl202.backupName(&name_buf, session.partitions) catch |err| name: {
                        std.log.warn("backup filename: {s}; using fallback name", .{@errorName(err)});
                        break :name "hl202-stock-backup.tar";
                    },
                } else "mtd-backup.tar";
                try backup.all(fd, session.partitions, name, verified);
            }
        } else if (std.mem.startsWith(u8, path, "/backup/")) {
            const index = std.fmt.parseInt(u32, path["/backup/".len..], 10) catch null;
            const partition = if (index) |i| layout.byIndex(session.partitions, i) else null;
            if (partition == null) {
                try http.reply(fd, "404 Not Found", "分区不存在。\n");
            } else if (session.flash_started) {
                try http.reply(fd, "409 Conflict", "已开始写入，本次运行中不再提供原厂备份。\n");
            } else {
                try backup.one(fd, partition.?, verified);
            }
        } else try http.reply(fd, "404 Not Found", "页面不存在。\n");
    } else if (!verified and eql(u8, request.method, "POST") and eql(u8, path, "/flash")) {
        if (session.profile) |profile| return switch (profile) {
            .hl202_du_c => flashHl202(fd, session, request),
        };
        try http.reply(fd, "404 Not Found", "当前设备没有可用的刷写配置。\n");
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
    const can_write_factory = mode.len == 0 and if (session.profile) |profile| switch (profile) {
        .hl202_du_c => available: {
            _ = hl202.prepareAutomaticFactory(session.partitions) catch |err| {
                std.log.warn("automatic factory unavailable: {s}", .{@errorName(err)});
                break :available false;
            };
            break :available true;
        },
    } else false;
    var data: std.Io.Writer.Allocating = .init(gpa);
    defer data.deinit();
    try std.json.Stringify.value(.{
        .profile = session.profile,
        .mode = mode,
        .partitions = session.partitions,
        .can_write_factory = can_write_factory,
        .limits = if (session.profile) |profile| switch (profile) {
            .hl202_du_c => hl202.limits,
        } else null,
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

fn flashHl202(fd: c.fd_t, session: *Session, request: http.Request) !bool {
    if (session.backup_only or session.preflight_error != null or session.flash_started) {
        try http.reply(fd, "409 Conflict", "当前状态不可刷写，请查看页面和 Telnet 日志。\n");
        return false;
    }
    const bl_length = request.bl_length orelse 0;
    if (!hl202.validUploadSize(bl_length, request.length) or !eql(u8, request.content_type, upload_type)) {
        try http.reply(fd, "400 Bad Request", "BL1+BL2 / FIP 上传大小或类型错误。\n");
        return false;
    }
    const body = hl202.upload[0..request.length];
    @memcpy(body[0..request.body_prefix.len], request.body_prefix);
    try os.readExact(fd, body[request.body_prefix.len..]);
    const write_factory = request.write_factory orelse false;
    hl202.install(gpa, body[0..bl_length], body[bl_length..], write_factory, &session.flash_started) catch |err| {
        if (session.flash_started) std.log.err("NAND may be partially programmed; keep the device powered", .{});
        try reportFlashError(fd, err, session.flash_started);
        return false;
    };
    if (write_factory) std.log.info("converted factory volume verified", .{});
    const prefix_end = @import("hl202/bootstrap.zig").end(body.len - bl_length, write_factory);
    std.log.info("bootstrap verified; physical prefix ends at 0x{x}; U-Boot cleanup {s}", .{
        prefix_end, if (write_factory) "armed" else "not armed (no factory copy)",
    });
    var message_buf: [768]u8 = undefined;
    const message = try std.fmt.bufPrint(&message_buf,
        "已写入并校验物理前缀 [0, 0x{x:0>8})。\n{s}\n" ++
        "即将重启，请保持通电、保留备份，并通过 U-Boot 的网络地址访问恢复页面。\n",
        .{ prefix_end, if (write_factory)
            "本机 factory 卷已校验。配套 U-Boot 将在首启挂接 UBI 前自动清理剩余 NAND，保留引导和 factory。"
        else
            "未转换 factory，未启用自动清理。需从备份恢复本机 factory 并完成离线初始化。" });
    http.reply(fd, "200 OK", message) catch |err|
        std.log.err("flash result response: {s}", .{@errorName(err)});
    return true;
}

fn reportFlashError(fd: c.fd_t, err: anyerror, started: bool) !void {
    std.log.err("flash: {s}", .{@errorName(err)});
    if (err == error.FactoryConversionFailed)
        return http.reply(fd, "422 Unprocessable Content", "原厂校准数据无法自动转换，未写入 NAND。请检查 Telnet 日志并确认已保存本机校准数据。\n");
    var buf: [256]u8 = undefined;
    const message = if (started)
        try std.fmt.bufPrint(&buf, "刷写失败：{s}。详情见 Telnet 日志。\n", .{@errorName(err)})
    else
        try std.fmt.bufPrint(&buf, "刷写检查失败：{s}。未写入 NAND，详情见 Telnet 日志。\n", .{@errorName(err)});
    try http.reply(fd, if (started) "500 Internal Server Error" else "422 Unprocessable Content", message);
}
