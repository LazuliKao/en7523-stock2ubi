const std = @import("std");
const c = std.c;
const os = @import("../os.zig");
const mtd = @import("../mtd.zig");
const partitions_mod = @import("../layout.zig");
const identity = @import("identity.zig");
const layout = @import("layout.zig");
const bootstrap = @import("bootstrap.zig");
const factory = @import("factory.zig");

const Partition = partitions_mod.Partition;
pub const Limits = struct { bl: usize, fip: usize };
pub const limits: Limits = .{ .bl = bootstrap.max_bl_size, .fip = bootstrap.max_fip_size };
pub var upload: [limits.bl + limits.fip]u8 = undefined;
pub const validUploadSize = bootstrap.validUploadSize;
var write_buf: [layout.peb_size]u8 = undefined;
var factory_image: [factory.size]u8 = undefined;
var factory_window: [std.compress.flate.max_window_len]u8 = undefined;

fn openFactory(partition: Partition) !c.fd_t {
    if (partition.size < factory.min_reserve_size) return error.UnknownStockFactoryLayout;
    const fd = try mtd.open(partition.index, false);
    errdefer os.close(fd);
    var magic: [factory.magic.len]u8 = undefined;
    try mtd.readAt(fd, factory.magic_offset, &magic);
    if (!std.mem.eql(u8, &magic, factory.magic)) return error.UnknownStockFactoryLayout;
    return fd;
}

pub fn detect() !bool {
    var config_buf: [4096]u8 = undefined;
    const config = (try os.readOptionalText("/usr/etc/deviceParaStatic.conf", &config_buf)) orelse return false;
    var compatible_buf: [4096]u8 = undefined;
    const compatible = (try os.readOptionalText("/proc/device-tree/compatible", &compatible_buf)) orelse return false;
    return identity.matches(config, compatible);
}

fn readIdentitySource(fd: c.fd_t, source: *factory.IdentitySource) !void {
    try mtd.readAt(fd, factory.almac_offset, &source.almac);
    try mtd.readAt(fd, factory.serial_offset, &source.serial);
}

fn prepareFactory(partitions: []const Partition, source: *factory.Source) !factory.Identity {
    const fd = try openFactory(try partitions_mod.byName(partitions, factory.reserve_name));
    defer os.close(fd);
    try readIdentitySource(fd, &source.identity);
    try mtd.readAt(fd, factory.eeprom_offset, &source.eeprom);
    try mtd.readAt(fd, factory.bob_offset, &source.bob);
    return factory.render(&factory_image, &factory_window, source);
}

pub fn factoryExport(partitions: []const Partition, name_buf: []u8) !struct { image: *const [factory.size]u8, name: []const u8 } {
    var source: factory.Source = undefined;
    const unit = try prepareFactory(partitions, &source);
    return .{ .image = &factory_image, .name = try downloadName(name_buf, unit, "_factory.bin") };
}

pub fn prepareAutomaticFactory(partitions: []const Partition) !*const [factory.payload_size]u8 {
    var source: factory.Source = undefined;
    _ = try prepareFactory(partitions, &source);
    if (!factory.hasSupportedBob(&factory_image)) return error.InvalidBobCalibration;
    return factory_image[0..factory.payload_size];
}

pub fn backupName(out: []u8, partitions: []const Partition) ![]const u8 {
    const fd = try openFactory(try partitions_mod.byName(partitions, factory.reserve_name));
    defer os.close(fd);
    var source: factory.IdentitySource = undefined;
    try readIdentitySource(fd, &source);
    const unit = try factory.parseIdentity(&factory_image, &factory_window, &source);
    return downloadName(out, unit, ".tar");
}

fn downloadName(out: []u8, unit: factory.Identity, suffix: []const u8) ![]const u8 {
    var safe_serial: [@sizeOf(@FieldType(factory.IdentitySource, "serial"))]u8 = undefined;
    for (safe_serial[0..unit.serial.len], unit.serial) |*dest, ch|
        dest.* = if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_') ch else '_';
    const mac = std.fmt.bytesToHex(unit.mac, .upper);
    return std.fmt.bufPrint(out, "{s}_{s}{s}", .{ safe_serial[0..unit.serial.len], &mac, suffix });
}

const Targets = struct {
    end: u32,
    map: layout.FlashMap = .{},
    fds: [layout.write_parents.len]c.fd_t = @splat(-1),

    fn openChecked(partitions: []const Partition, end: u32) !Targets {
        if (end < bootstrap.end(1, false) or end > bootstrap.end(limits.fip, true) or end % layout.peb_size != 0)
            return error.InvalidFlashRange;
        if (!try detect()) return error.UnsupportedStockBoard;
        const reserve = try partitions_mod.byName(partitions, factory.reserve_name);
        os.close(try openFactory(reserve));
        if (end > try mtd.offsetOf(reserve.index)) return error.InvalidFlashRange;

        var self: Targets = .{ .end = end };
        errdefer self.close();
        for (layout.write_parents, &self.fds) |name, *fd| {
            if (self.map.covered >= end) break;
            const partition = try partitions_mod.byName(partitions, name);
            try self.map.append(try mtd.offsetOf(partition.index), partition.size);
            fd.* = try mtd.open(partition.index, true);
            const m = try mtd.info(fd.*);
            if (m.kind != 4 or m.size != partition.size or m.erase_size != partition.erase_size or m.erase_size != layout.peb_size or
                m.write_size != layout.page_size or m.oob_size != layout.oob_size)
                return error.UnexpectedNandGeometry;
            if ((m.flags & 0x400) == 0) return error.MtdNotWritable;
        }
        var abs: u32 = 0;
        while (abs < end) : (abs += layout.peb_size) {
            const block = self.map.blockAt(abs) orelse return error.InvalidFlashRange;
            if (try mtd.isBadBlock(self.fds[block.device], block.offset)) return error.BadBlockInBootstrap;
        }
        return self;
    }

    fn close(self: *Targets) void {
        for (&self.fds) |*fd| {
            if (fd.* >= 0) os.close(fd.*);
            fd.* = -1;
        }
    }

    fn writeVerify(self: *const Targets, abs: u32, data: *const [layout.peb_size]u8) !void {
        if (abs >= self.end) return error.InvalidFlashRange;
        const block = self.map.blockAt(abs) orelse return error.InvalidFlashRange;
        const fd = self.fds[block.device];
        std.log.info("programming NAND offset 0x{x:0>8}", .{abs});
        try mtd.eraseBlock(fd, block.offset, layout.peb_size);
        for (0..layout.peb_size / layout.page_size) |i| {
            const offset = i * layout.page_size;
            const page = data[offset..][0..layout.page_size];
            if (std.mem.allEqual(u8, page, 0xff)) continue;
            try mtd.seek(fd, block.offset + @as(u32, @intCast(offset)));
            const n = try os.check("MTD page write", c.write(fd, page, page.len));
            if (n != page.len) return error.MtdShortWrite;
        }
        try mtd.seek(fd, block.offset);
        var actual: [layout.page_size]u8 = undefined;
        for (0..layout.peb_size / layout.page_size) |i| {
            try os.readExact(fd, &actual);
            if (!std.mem.eql(u8, &actual, data[i * layout.page_size ..][0..layout.page_size]))
                return error.MtdReadbackMismatch;
        }
    }
};

pub fn preflight(partitions: []const Partition) !void {
    // Check the prefix shared by all payloads; install checks the entire actual span.
    var targets = try Targets.openChecked(partitions, bootstrap.end(1, false));
    targets.close();
}

pub fn install(gpa: std.mem.Allocator, bl: []const u8, fip: []const u8, write_factory: bool, flash_started: *bool) !void {
    if (bl.len == 0 or bl.len > limits.bl or fip.len == 0 or fip.len > limits.fip)
        return error.InvalidFlashRange;
    var mtd_text: [mtd.table_capacity]u8 = undefined;
    const partitions = try mtd.readPartitions(gpa, &mtd_text);
    defer gpa.free(partitions);
    var targets = try Targets.openChecked(partitions, bootstrap.end(fip.len, write_factory));
    defer targets.close();
    const calibration = if (write_factory) prepareAutomaticFactory(partitions) catch |err| {
        std.log.err("factory conversion before flash: {s}", .{@errorName(err)});
        return error.FactoryConversionFailed;
    } else null;
    var seq: u32 = 0;
    try os.random(std.mem.asBytes(&seq));
    seq = @max(seq, 1);
    try lockMemory();
    flash_started.* = true;
    const eof_index = bootstrap.blockCount(fip.len, write_factory) - 1;
    var prefix = std.hash.Crc32.init();
    for (0..eof_index) |i| {
        bootstrap.render(&write_buf, i, fip, calibration, seq);
        try targets.writeVerify(@intCast((1 + i) * layout.peb_size), &write_buf);
        prefix.update(&write_buf);
    }
    bootstrap.render(&write_buf, eof_index, fip, calibration, seq);
    // Do not authorize erasing the stock calibration until its converted copy
    // has passed the NAND readback above.
    if (calibration != null) bootstrap.armCleanup(&write_buf, eof_index, ~prefix.final());
    try targets.writeVerify(@intCast((1 + eof_index) * layout.peb_size), &write_buf);
    @memset(&write_buf, 0xff);
    @memcpy(write_buf[0..bl.len], bl);
    try targets.writeVerify(0, &write_buf);
}

pub fn lockMemory() !void {
    // Keep the binary and flash workspace resident across erasure of the old boot path.
    _ = try os.check("mlockall", c.mlockall(.{ .CURRENT = true }));
}
