const std = @import("std");
const partitions = @import("layout.zig");
const layout = @import("hl202/layout.zig");
const boot = @import("hl202/bootstrap.zig");
const factory = @import("hl202/factory.zig");
const identity = @import("hl202/identity.zig");
const http = @import("http.zig");
const tar = @import("tar.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expectEqualSlices = std.testing.expectEqualSlices;

const mtd_header = "dev:    size   erasesize  name";
const stock_mtd = mtd_header ++ "\n" ++
    \\mtd0: 00080000 00020000 "bootloader"
    \\mtd1: 00040000 00020000 "romfile"
    \\mtd2: 00420aed 00020000 "kernel"
    \\mtd3: 01ae0000 00020000 "rootfs"
    \\mtd4: 02800000 00020000 "tclinux"
    \\mtd5: 00420aed 00020000 "kernel_slave"
    \\mtd6: 01ae0000 00020000 "rootfs_slave"
    \\mtd7: 02800000 00020000 "tclinux_slave"
    \\mtd8: 01000000 00020000 "opt0"
    \\mtd9: 01000000 00020000 "opt1"
    \\mtd10: 06600000 00020000 "ubifs"
    \\mtd11: 00200000 00020000 "config"
    \\mtd12: 00240000 00020000 "reservearea"
;

test "parse live MTD numbers, sizes, and names, including sparse and changed layouts" {
    const gpa = std.testing.allocator;
    const stock = try partitions.parseProcMtd(gpa, stock_mtd);
    defer gpa.free(stock);
    try expectEqual(13, stock.len);
    try expectEqual(0x420aed, partitions.byIndex(stock, 2).?.size);
    try expectEqual(12, (try partitions.byName(stock, "reservearea")).index);

    const changed = try partitions.parseProcMtd(gpa, mtd_header ++
        "\r\nmtd8: 00260000 00020000 \"reservearea\"\r\nmtd23: 000a0000 00010000 \"kernel backup\"\r\nmtd31: 00040000 00020000 \"bootloader\"\n");
    defer gpa.free(changed);
    try expectEqual(3, changed.len);
    try expectEqual(null, partitions.byIndex(changed, 0));
    try expectEqualSlices(u8, "kernel backup", partitions.byIndex(changed, 23).?.name);
    try expectEqual(0x10000, partitions.byIndex(changed, 23).?.erase_size);
    try expectEqual(8, (try partitions.byName(changed, "reservearea")).index);
    try expectError(error.MissingMtdPartition, partitions.byName(changed, "romfile"));

    const ambiguous = try partitions.parseProcMtd(gpa, stock_mtd ++ "\nmtd24: 00080000 00020000 \"bootloader\"");
    defer gpa.free(ambiguous);
    try expectError(error.AmbiguousMtdName, partitions.byName(ambiguous, "bootloader"));
    try expectError(error.UnexpectedMtdMap, partitions.parseProcMtd(gpa, stock_mtd[0 .. stock_mtd.len - 1]));
    try expectError(error.UnexpectedMtdMap, partitions.parseProcMtd(gpa, stock_mtd ++ "\nmtd0: 00080000 00020000 \"bootloader\""));
}

test "HL202 detection requires both stock model evidence and EN7523 platform" {
    const stock = "Manufacturer=H3CT\nModelName=HL202-DU\nInternalVersion=V100R001B07D006SP1202\n";
    const exact = "Manufacturer = H3CT\r\nModelName=HL202-DU-C\r\n";
    const platform = "econet,en7523";
    try expect(identity.matches(stock, platform));
    try expect(identity.matches(exact, "h3c,hl202-du-c\x00" ++ platform ++ "\x00"));
    try expect(identity.matches("Manufacturer=H3CT\nModelName=HL202-DU\n", platform));
    try expect(identity.matches("Manufacturer=H3CT\nModelName=HL202-DU\nInternalVersion=other\n", platform));
    try expect(!identity.matches("Manufacturer=other\nModelName=HL202-DU\n", platform));
    try expect(!identity.matches("Manufacturer=H3CT\nModelName=HM2004-DU\n", platform));
    try expect(!identity.matches(exact ++ "ModelName=Other\n", platform));
    try expect(!identity.matches(stock, "econet,en75230"));
}

test "only map aligned blocks in a contiguous writable prefix" {
    var map: layout.FlashMap = .{};
    try expectError(error.InvalidFlashRange, map.append(0x20000, 0x40000));
    try expectError(error.InvalidFlashRange, map.append(0, 0x40001));
    try map.append(0, 0x60000);
    try expectError(error.InvalidFlashRange, map.append(0x80000, 0x40000));
    try expectError(error.InvalidFlashRange, map.append(0x40000, 0x40000));
    try map.append(0x60000, 0x40000);
    try expectEqual(null, map.blockAt(0xa0000));
    try map.append(0xa0000, 0x100000);
    try expectEqual(layout.Block{ .device = 0, .offset = 0 }, map.blockAt(0).?);
    try expectEqual(layout.Block{ .device = 0, .offset = 0x40000 }, map.blockAt(0x40000).?);
    try expectEqual(layout.Block{ .device = 1, .offset = 0 }, map.blockAt(0x60000).?);
    try expectEqual(layout.Block{ .device = 1, .offset = 0x20000 }, map.blockAt(0x80000).?);
    try expectEqual(layout.Block{ .device = 2, .offset = 0 }, map.blockAt(0xa0000).?);
    try expectEqual(layout.Block{ .device = 2, .offset = 0x20000 }, map.blockAt(0xc0000).?);
    try expectEqual(null, map.blockAt(0x8ffff));
    try expectEqual(null, map.blockAt(0x1a0000));
}

fn get(comptime T: type, data: []const u8, offset: usize) T {
    return std.mem.readInt(T, data[offset..][0..@sizeOf(T)], .big);
}

fn checkBootstrap(fip_size: usize, expected_fip_blocks: u32, expected_end: u32, calibration: ?*const [factory.payload_size]u8) !void {
    const gpa = std.testing.allocator;
    const fip = try gpa.alloc(u8, fip_size);
    defer gpa.free(fip);
    for (fip, 0..) |*b, i| b.* = @truncate(i ^ (i >> 16));
    const peb = try gpa.create([layout.peb_size]u8);
    defer gpa.destroy(peb);
    try expectEqual(expected_end, boot.end(fip.len, calibration != null));
    const block_count = boot.blockCount(fip.len, calibration != null);
    var data_written: usize = 0;
    var calibration_written: usize = 0;
    var prefix = std.hash.Crc32.init();
    for (0..block_count) |i| {
        boot.render(peb, i, fip, calibration, 0x72f31284);
        if (i == block_count - 1 and calibration != null) boot.armCleanup(peb, i, ~prefix.final());
        try expectEqualSlices(u8, "UBI#", peb[0..4]);
        try expectEqual(0x800, get(u32, peb, 16));
        try expectEqual(0x1000, get(u32, peb, 20));
        try expectEqual(0x72f31284, get(u32, peb, 24));
        try expectEqual(~std.hash.Crc32.hash(peb[0..60]), get(u32, peb, 60));
        if (i == block_count - 1) {
            try expectEqualSlices(u8, "EOF", peb[5..8]);
            if (calibration != null) {
                try expectEqualSlices(u8, "HL2CLEAN", peb[28..36]);
                try expectEqual(i, get(u32, peb, 36));
                try expectEqual(~prefix.final(), get(u32, peb, 40));
            } else {
                try expect(std.mem.allEqual(u8, peb[28..60], 0));
            }
            try expect(std.mem.allEqual(u8, peb[64..], 0xff));
            continue;
        }
        prefix.update(peb);
        try expectEqualSlices(u8, "\x00\x00\x00", peb[5..8]);
        const vid = peb[0x800..][0..64];
        const data = peb[0x1000..];
        try expectEqualSlices(u8, "UBI!", vid[0..4]);
        try expectEqual(~std.hash.Crc32.hash(vid[0..60]), get(u32, vid, 60));
        if (i < 2) {
            try expectEqual(1, vid[5]);
            try expectEqual(5, vid[7]);
            try expectEqual(0x7fffefff, get(u32, vid, 8));
            try expectEqual(i, get(u32, vid, 12));
            try expectEqual(9, get(u32, data, 0));
            try expectEqualSlices(u8, "fip\x00", data[16..20]);
            const first_unused: usize = if (calibration != null) 2 else 1;
            if (calibration != null) {
                const record = data[172..344];
                try expectEqual(5, get(u32, record, 0));
                try expectEqual(1, get(u32, record, 4));
                try expectEqual(1, record[12]);
                try expectEqual(7, get(u16, record, 14));
                try expectEqualSlices(u8, "factory\x00", record[16..24]);
                try expectEqual(~std.hash.Crc32.hash(record[0..168]), get(u32, record, 168));
            }
            // The ATF scanner uses this known CRC for unused records.
            for (first_unused..128) |r| try expectEqual(0xf116c36b, get(u32, data, r * 172 + 168));
        } else if (i < 2 + expected_fip_blocks) {
            try expectEqual(2, vid[5]);
            try expectEqual(0, get(u32, vid, 8));
            try expectEqual(i - 2, get(u32, vid, 12));
            try expectEqual(expected_fip_blocks, get(u32, vid, 24));
            const size = get(u32, vid, 20);
            try expectEqual(@min(layout.leb_size, fip.len - data_written), size);
            try expectEqualSlices(u8, fip[data_written..][0..size], data[0..size]);
            try expectEqual(~std.hash.Crc32.hash(data[0..size]), get(u32, vid, 32));
            try expect(std.mem.allEqual(u8, data[size..], 0xff));
            data_written += size;
        } else {
            const payload = calibration orelse return error.UnexpectedFactoryBlock;
            try expectEqual(1, vid[5]);
            try expectEqual(0, vid[7]);
            try expectEqual(1, get(u32, vid, 8));
            try expectEqual(i - 2 - expected_fip_blocks, get(u32, vid, 12));
            try expect(std.mem.allEqual(u8, vid[16..40], 0));
            const size = @min(layout.leb_size, payload.len - calibration_written);
            try expectEqualSlices(u8, payload[calibration_written..][0..size], data[0..size]);
            try expect(std.mem.allEqual(u8, data[size..], 0xff));
            calibration_written += size;
        }
    }
    try expectEqual(fip.len, data_written);
    try expectEqual(if (calibration) |payload| payload.len else 0, calibration_written);
}

test "render two UBI tables, reconstruct variable FIP sizes and place the EOF block" {
    try checkBootstrap(layout.leb_size, 1, 0xa0000, null);
    try checkBootstrap(layout.leb_size + 1, 2, 0xc0000, null);
    try checkBootstrap(450019, 4, 0x100000, null); // The previously verified pair.
    try checkBootstrap(boot.max_fip_size, 9, 0x1a0000, null);
}

test "reserve a dynamic factory volume, store its payload and move EOF after it" {
    const calibration: [factory.payload_size]u8 = @splat(0x42);
    try checkBootstrap(450019, 4, 0x120000, &calibration);
    try checkBootstrap(boot.max_fip_size, 9, 0x1c0000, &calibration);
}

test "boot pair upload bounds apply independently to both images" {
    try expect(boot.validUploadSize(83794, 83794 + 450019));
    try expect(boot.validUploadSize(boot.max_bl_size, boot.max_bl_size + boot.max_fip_size));
    try expect(!boot.validUploadSize(0, 1));
    try expect(!boot.validUploadSize(1, 0));
    try expect(!boot.validUploadSize(1, 1));
    try expect(!boot.validUploadSize(boot.max_bl_size + 1, boot.max_bl_size + 2));
    try expect(!boot.validUploadSize(1, 1 + boot.max_fip_size + 1));
}

test "HTTP uploads require unambiguous framing" {
    const req = try http.parse("POST /flash HTTP/1.1\r\nContent-Type: application/octet-stream\r\ncontent-length: 533813\r\nx-bl-length: 83794");
    try expectEqualSlices(u8, "/flash", req.path);
    try expectEqual(533813, req.length);
    try expectEqual(@as(?usize, 83794), req.bl_length);
    try expectEqualSlices(u8, "application/octet-stream", req.content_type);
    try expectEqual(null, req.write_factory);
    try expectEqual(@as(?bool, true), (try http.parse("POST /flash HTTP/1.1\r\nx-write-factory: 1")).write_factory);
    try expectEqual(@as(?bool, false), (try http.parse("POST /flash HTTP/1.1\r\nX-Write-Factory: 0")).write_factory);
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nX-Write-Factory: 0\r\nX-Write-Factory: 1"));
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nX-Write-Factory: true"));
    try expectEqualSlices(u8, "/", (try http.parse("GET /?x=1 HTTP/1.1")).path);
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nContent-Length: 1\r\ncontent-length: 1"));
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nX-BL-Length: 1\r\nx-bl-length: 2"));
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nX-BL-Length: +12"));
    try expectError(error.UnsupportedRequest, http.parse("POST /flash HTTP/1.1\r\nTransfer-Encoding: chunked"));
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nContent-Length: +12"));
}

test "USTAR size handles non-page-aligned kernel backup" {
    var h = tar.header("mtd02-kernel.bin", 0x420aed);
    try expectEqualSlices(u8, "ustar\x0000", h[257..265]);
    try expectEqual(0x420aed, try std.fmt.parseInt(usize, h[124..135], 8));
    try expectEqual(275, tar.padding(0x420aed));
    const stored = try std.fmt.parseInt(usize, h[148..154], 8);
    @memset(h[148..156], ' ');
    var sum: usize = 0;
    for (h) |b| sum += b;
    try expectEqual(sum, stored);
}

test "export a padded stock gzip label and calibration as HL2-512K" {
    // gzip of <Device AL-MAC="a2:11:22:33:44:fe"/>, followed by erased NAND bytes.
    const gz = [_]u8{
        0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff, 0xb3, 0x71, 0x49, 0x2d,
        0xcb, 0x4c, 0x4e, 0x55, 0x70, 0xf4, 0xd1, 0xf5, 0x75, 0x74, 0xb6, 0x55, 0x4a, 0x34,
        0xb2, 0x32, 0x34, 0xb4, 0x32, 0x32, 0xb2, 0x32, 0x36, 0xb6, 0x32, 0x31, 0xb1, 0x4a,
        0x4b, 0x55, 0xd2, 0xb7, 0x03, 0x00, 0x2a, 0x30, 0x55, 0x18, 0x24, 0x00, 0x00, 0x00,
    };
    const gpa = std.testing.allocator;
    const out = try gpa.create([factory.size]u8);
    defer gpa.destroy(out);
    const window = try gpa.create([std.compress.flate.max_window_len]u8);
    defer gpa.destroy(window);
    var source: factory.Source = .{
        .identity = .{ .almac = @splat(0xff), .serial = "TEST01234567".* },
        .eeprom = @splat(0x24),
        .bob = @splat(0x75),
    };
    source.identity.almac[0..gz.len].* = gz;
    _ = try factory.render(out, window, &source);
    try expectEqualSlices(u8, "HL2-512K", out[0..8]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\xfe", out[0x10..0x16]);
    try expectEqualSlices(u8, &source.identity.serial, out[0x20..0x2c]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\x00", out[0x40..0x46]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\x03", out[0x60..0x66]);
    try expectEqualSlices(u8, &source.eeprom, out[0x1000..0x2000]);
    try expectEqualSlices(u8, &source.bob, out[0x2000..0x20e1]);
    try expect(std.mem.allEqual(u8, out[0x20e1..], 0xff));
    try expect(!factory.hasSupportedBob(out));
    source.bob[0x94..0x98].* = "\x01\x07\x05\x07".*;
    _ = try factory.render(out, window, &source);
    try expect(factory.hasSupportedBob(out));

    source.identity.almac[gz.len - 8] ^= 1;
    try expectError(error.InvalidLabelGzip, factory.render(out, window, &source));
}
