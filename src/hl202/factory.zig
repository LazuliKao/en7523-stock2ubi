const std = @import("std");
const flate = std.compress.flate;

pub const size = 0x80000;
const compact_bob_offset = 0x2000;
pub const payload_size = compact_bob_offset + @sizeOf(@FieldType(Source, "bob"));
pub const reserve_name = "reservearea";
pub const magic_offset = 0x140000;
pub const magic = "\x21\x43\x34\x12";
pub const almac_offset = 0x80000;
pub const serial_offset = 0x14102c;
pub const eeprom_offset = 0x4c000;
pub const bob_offset = 0x1c0400;

pub const IdentitySource = struct {
    almac: [0x4000]u8,
    serial: [12]u8,
};

pub const Identity = struct {
    serial: []const u8,
    mac: [6]u8,
};

pub const Source = struct {
    identity: IdentitySource,
    eeprom: [0x1000]u8,
    bob: [0xe1]u8,
};

pub const min_reserve_size = @max(
    magic_offset + magic.len,
    almac_offset + @sizeOf(@FieldType(IdentitySource, "almac")),
    serial_offset + @sizeOf(@FieldType(IdentitySource, "serial")),
    eeprom_offset + @sizeOf(@FieldType(Source, "eeprom")),
    bob_offset + @sizeOf(@FieldType(Source, "bob")),
);

pub fn hasSupportedBob(image: *const [size]u8) bool {
    // PON-mode word used by the OpenWrt EN7571 driver.
    const offset = compact_bob_offset + 0x94;
    return switch (std.mem.readInt(u32, image[offset..][0..4], .little)) {
        0x07050701, 0xe7050701, 0xa7050701 => true,
        else => false,
    };
}

fn labelMac(text: []const u8) ![6]u8 {
    const tag = "AL-MAC=\"";
    var remaining = text;
    while (std.mem.find(u8, remaining, tag)) |at| {
        remaining = remaining[at + tag.len ..];
        if (remaining.len < 18) break;
        if (remaining[17] != '"') continue;
        const mac = parseMac(remaining[0..17]) orelse continue;
        if ((mac[0] & 1) == 0 and !std.mem.allEqual(u8, &mac, 0)) return mac;
    }
    return error.MissingLabelMac;
}

fn parseMac(text: *const [17]u8) ?[6]u8 {
    var mac: [6]u8 = undefined;
    for (&mac, 0..) |*byte, i| {
        const offset = 3 * i;
        if (i != 0 and text[offset - 1] != ':') return null;
        if (!std.ascii.isHex(text[offset]) or !std.ascii.isHex(text[offset + 1])) return null;
        byte.* = std.fmt.parseInt(u8, text[offset..][0..2], 16) catch return null;
    }
    return mac;
}

pub fn parseIdentity(scratch: *[size]u8, window: *[flate.max_window_len]u8, source: *const IdentitySource) !Identity {
    const serial = std.mem.trim(u8, &source.serial, "\x00 ");
    if (serial.len == 0) return error.MissingGponSerial;
    for (serial) |b| if (b < ' ' or b > '~') return error.InvalidGponSerial;

    const text = if (std.mem.find(u8, &source.almac, "\x1f\x8b\x08")) |at| text: {
        var input: std.Io.Reader = .fixed(source.almac[at..]);
        var gzip: flate.Decompress = .init(&input, .gzip, window);
        const len = gzip.reader.readSliceShort(scratch) catch return error.InvalidLabelGzip;
        if (len == scratch.len) return error.LabelDataTooLarge;
        const footer = gzip.container_metadata.gzip;
        if (footer.count != len or footer.crc != std.hash.Crc32.hash(scratch[0..len]))
            return error.InvalidLabelGzip;
        break :text scratch[0..len];
    } else &source.almac;
    return .{ .serial = serial, .mac = try labelMac(text) };
}

/// Convert HL202-DU-C stock reservearea fields to the HL2-512K layout.
/// The output buffer is reused for bounded gzip decompression before packing.
pub fn render(out: *[size]u8, window: *[flate.max_window_len]u8, source: *const Source) !Identity {
    for ([_][]const u8{ &source.eeprom, &source.bob }) |field| {
        if (std.mem.allEqual(u8, field, 0xff) or std.mem.allEqual(u8, field, 0))
            return error.MissingCalibration;
    }
    const identity = try parseIdentity(out, window, &source.identity);

    @memset(out, 0xff);
    out[0..8].* = "HL2-512K".*;
    out[0x10..][0..6].* = identity.mac;
    @memcpy(out[0x20..][0..identity.serial.len], identity.serial);
    for ([_]u8{ 1, 2, 4, 5 }, 0..) |increment, i| {
        var derived = identity.mac;
        derived[5] +%= increment;
        out[0x30 + i * 0x10 ..][0..6].* = derived;
    }
    out[0x1000..][0..source.eeprom.len].* = source.eeprom;
    out[compact_bob_offset..][0..source.bob.len].* = source.bob;
    return identity;
}
