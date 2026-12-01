const std = @import("std");
const layout = @import("layout.zig");
const boot = @import("bootstrap.zig");
const factory = @import("factory.zig");
const http = @import("http.zig");
const tar = @import("tar.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expectEqualSlices = std.testing.expectEqualSlices;

const stock_mtd =
    \\dev:    size   erasesize  name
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

test "recognize the complete stock map and reject truncated or changed maps" {
    try layout.validateProcMtd(stock_mtd);
    try expectError(error.UnexpectedMtdMap, layout.validateProcMtd(stock_mtd[0 .. stock_mtd.len - 1]));
    try expectError(error.UnexpectedMtdMap, layout.validateProcMtd(stock_mtd ++ "\nmtd13: 00100000 00020000 \"another\""));
    try expectError(error.UnexpectedMtdMap, layout.validateProcMtd(stock_mtd ++ "\nmtd0: 00080000 00020000 \"bootloader\""));
}

test "translate only aligned writes to the expected stock parents" {
    try expectEqual(layout.Block{ .device = 0, .offset = 0 }, layout.blockAt(0).?);
    try expectEqual(layout.Block{ .device = 0, .offset = 0x60000 }, layout.blockAt(0x60000).?);
    try expectEqual(layout.Block{ .device = 1, .offset = 0 }, layout.blockAt(0x80000).?);
    try expectEqual(layout.Block{ .device = 1, .offset = 0x20000 }, layout.blockAt(0xa0000).?);
    try expectEqual(layout.Block{ .device = 2, .offset = 0 }, layout.blockAt(0xc0000).?);
    try expectEqual(layout.Block{ .device = 2, .offset = 0x20000 }, layout.blockAt(0xe0000).?);
    try expectEqual(null, layout.blockAt(0x8ffff));
    try expectEqual(null, layout.blockAt(0x28c0000));
}

fn get(comptime T: type, data: []const u8, offset: usize) T {
    return std.mem.readInt(T, data[offset..][0..@sizeOf(T)], .big);
}

test "render two UBI tables, reconstruct the exact FIP and terminate BL2 scanning" {
    const gpa = std.testing.allocator;
    const fip = try gpa.create([boot.fip_size]u8);
    defer gpa.destroy(fip);
    for (fip, 0..) |*b, i| b.* = @truncate(i ^ (i >> 16));
    const peb = try gpa.create([layout.peb_size]u8);
    defer gpa.destroy(peb);
    try expectEqual(0x100000, boot.end);
    var data_written: usize = 0;
    for (0..boot.block_count) |i| {
        boot.render(peb, i, fip, 0x72f31284);
        try expectEqualSlices(u8, "UBI#", peb[0..4]);
        try expectEqual(0x800, get(u32, peb, 16));
        try expectEqual(0x1000, get(u32, peb, 20));
        try expectEqual(0x72f31284, get(u32, peb, 24));
        try expectEqual(~std.hash.Crc32.hash(peb[0..60]), get(u32, peb, 60));
        if (i == boot.block_count - 1) {
            try expectEqualSlices(u8, "EOF", peb[5..8]);
            try expect(std.mem.allEqual(u8, peb[64..], 0xff));
            continue;
        }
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
            // The ATF scanner uses this known CRC for unused records.
            for (1..128) |r| try expectEqual(0xf116c36b, get(u32, data, r * 172 + 168));
        } else {
            try expectEqual(2, vid[5]);
            try expectEqual(0, get(u32, vid, 8));
            try expectEqual(i - 2, get(u32, vid, 12));
            try expectEqual(4, get(u32, vid, 24));
            const size = get(u32, vid, 20);
            try expectEqualSlices(u8, fip[data_written..][0..size], data[0..size]);
            try expectEqual(~std.hash.Crc32.hash(data[0..size]), get(u32, vid, 32));
            try expect(std.mem.allEqual(u8, data[size..], 0xff));
            data_written += size;
        }
    }
    try expectEqual(boot.fip_size, data_written);
}

test "HTTP uploads require unambiguous framing" {
    const req = try http.parse("POST /flash HTTP/1.1\r\nContent-Type: application/octet-stream\r\ncontent-length: 533813");
    try expectEqualSlices(u8, "/flash", req.path);
    try expectEqual(boot.upload_size, req.length);
    try expectEqualSlices(u8, "application/octet-stream", req.content_type);
    try expectEqualSlices(u8, "/", (try http.parse("GET /?x=1 HTTP/1.1")).path);
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nContent-Length: 1\r\ncontent-length: 1"));
    try expectError(error.UnsupportedRequest, http.parse("POST /flash HTTP/1.1\r\nTransfer-Encoding: chunked"));
    try expectError(error.InvalidRequest, http.parse("POST /flash HTTP/1.1\r\nContent-Length: +12"));
}

test "USTAR size handles non-page-aligned kernel backup" {
    var h = tar.header("mtd02-kernel.bin", 0x420aed);
    try expectEqualSlices(u8, "ustar\x0000", h[257..265]);
    try expectEqual(0x420aed, try std.fmt.parseInt(usize, h[124..135], 8));
    try expectEqual(0x420c00, tar.paddedSize(0x420aed));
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
        .almac = @splat(0xff),
        .serial = "TEST01234567".*,
        .eeprom = @splat(0x24),
        .bob = @splat(0x75),
    };
    source.almac[0..gz.len].* = gz;
    try factory.render(out, window, &source);
    try expectEqualSlices(u8, "HL2-512K", out[0..8]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\xfe", out[0x10..0x16]);
    try expectEqualSlices(u8, &source.serial, out[0x20..0x2c]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\x00", out[0x40..0x46]);
    try expectEqualSlices(u8, "\xa2\x11\x22\x33\x44\x03", out[0x60..0x66]);
    try expectEqualSlices(u8, &source.eeprom, out[0x1000..0x2000]);
    try expectEqualSlices(u8, &source.bob, out[0x2000..0x20e1]);
    try expect(std.mem.allEqual(u8, out[0x20e1..], 0xff));

    source.almac[gz.len - 8] ^= 1;
    try expectError(error.InvalidLabelGzip, factory.render(out, window, &source));
}
