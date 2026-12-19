const std = @import("std");
const layout = @import("layout.zig");
const factory = @import("factory.zig");

pub const max_bl_size = layout.peb_size;
pub const max_fip_size = 0x100000; // Size requested for the static fip volume.

pub fn validUploadSize(bl_size: usize, total_size: usize) bool {
    return bl_size > 0 and bl_size <= max_bl_size and total_size > bl_size and total_size - bl_size <= max_fip_size;
}

fn lebs(size: usize) usize {
    return std.math.divCeil(usize, size, layout.leb_size) catch unreachable;
}

pub fn blockCount(fip_size: usize, with_factory: bool) usize {
    return 2 + lebs(fip_size) + (if (with_factory) lebs(factory.payload_size) else 0) + 1;
}

pub fn end(fip_size: usize, with_factory: bool) u32 {
    return @intCast((1 + blockCount(fip_size, with_factory)) * layout.peb_size);
}

const layout_id = 0x7fffefff;
const fip_id = 0;
const factory_id = 1;
const VolumeType = enum(u8) { dynamic = 1, static = 2 };
const vtbl_record_size = 172;
const vtbl_records = 128;

fn put(comptime T: type, buf: []u8, offset: usize, value: T) void {
    std.mem.writeInt(T, buf[offset..][0..@sizeOf(T)], value, .big);
}

fn crc(data: []const u8) u32 {
    // UBI uses the reflected ISO polynomial with seed ~0 and no final XOR.
    return ~std.hash.Crc32.hash(data);
}

fn ecHeader(header: *[64]u8, seq: u32, eof: bool) void {
    @memset(header, 0);
    put(u32, header, 0, 0x55424923);
    header[4] = 1;
    if (eof) header[5..8].* = "EOF".*;
    put(u32, header, 16, layout.page_size);
    put(u32, header, 20, layout.data_offset);
    put(u32, header, 24, seq);
    put(u32, header, 60, crc(header[0..60]));
}

/// Extend BL2's EOF PEB with the U-Boot cleanup handoff. The CRC covers all
/// preceding UBI PEBs in physical order, including erased padding, but not BL2.
/// Keep the on-flash format in sync with U-Boot cmd/hl202-stock.c.
pub fn armCleanup(peb: *[layout.peb_size]u8, index: usize, prefix_crc: u32) void {
    std.debug.assert(std.mem.eql(u8, peb[5..8], "EOF"));
    peb[28..36].* = "HL2CLEAN".*;
    put(u32, peb, 36, @intCast(index));
    put(u32, peb, 40, prefix_crc);
    put(u32, peb, 60, crc(peb[0..60]));
}

fn vidHeader(header: *[64]u8, id: u32, kind: VolumeType, lnum: u32, seq: u64, data: []const u8, used_ebs: u32) void {
    @memset(header, 0);
    put(u32, header, 0, 0x55424921);
    header[4] = 1;
    header[5] = @backingInt(kind);
    header[7] = if (id == layout_id) 5 else 0; // UBI_COMPAT_REJECT for the internal table.
    put(u32, header, 8, id);
    put(u32, header, 12, lnum);
    if (kind == .static) {
        put(u32, header, 20, @intCast(data.len));
        put(u32, header, 24, used_ebs);
        put(u32, header, 32, crc(data));
    }
    put(u64, header, 40, seq);
    put(u32, header, 60, crc(header[0..60]));
}

fn volumeRecord(bytes: []u8, id: usize, kind: VolumeType, capacity: usize, name: []const u8) void {
    const record = bytes[id * vtbl_record_size ..][0..vtbl_record_size];
    put(u32, record, 0, @intCast(lebs(capacity)));
    put(u32, record, 4, 1);
    record[12] = @backingInt(kind);
    put(u16, record, 14, @intCast(name.len));
    @memcpy(record[16..][0..name.len], name);
}

fn volumeTable(bytes: *[vtbl_record_size * vtbl_records]u8, with_factory: bool) void {
    @memset(bytes, 0);
    volumeRecord(bytes, fip_id, .static, max_fip_size, "fip");
    if (with_factory) volumeRecord(bytes, factory_id, .dynamic, factory.size, "factory");
    for (0..vtbl_records) |i| {
        const record = bytes[i * vtbl_record_size ..][0..vtbl_record_size];
        put(u32, record, 168, crc(record[0..168]));
    }
}

/// Emit one PEB at a time so only a single eraseblock buffer is needed.
/// The EOF marker is specific to the matching Airoha BL2; it prevents that
/// scanner from interpreting the stock UBI volume table farther into NAND.
pub fn render(peb: *[layout.peb_size]u8, index: usize, fip: []const u8, calibration: ?*const [factory.payload_size]u8, image_seq: u32) void {
    const count = blockCount(fip.len, calibration != null);
    std.debug.assert(fip.len > 0 and fip.len <= max_fip_size and index < count and image_seq != 0);
    @memset(peb, 0xff);
    const eof = index == count - 1;
    ecHeader(peb[0..64], image_seq, eof);
    if (eof) return;

    const vid = peb[layout.page_size..][0..64];
    const data = peb[layout.data_offset..];
    const fip_lebs = lebs(fip.len);
    if (index < 2) {
        volumeTable(data[0 .. vtbl_record_size * vtbl_records], calibration != null);
        vidHeader(vid, layout_id, .dynamic, @intCast(index), index + 1, "", 0);
    } else if (index < 2 + fip_lebs) {
        const lnum = index - 2;
        const start = lnum * layout.leb_size;
        const chunk = fip[start..@min(start + layout.leb_size, fip.len)];
        @memcpy(data[0..chunk.len], chunk);
        vidHeader(vid, fip_id, .static, @intCast(lnum), index + 1, chunk, @intCast(fip_lebs));
    } else {
        // The rest of HL2-512K is erased padding. Unmapped dynamic LEBs read as 0xff.
        const payload = calibration.?;
        const lnum = index - 2 - fip_lebs;
        const start = lnum * layout.leb_size;
        const chunk = payload[start..@min(start + layout.leb_size, payload.len)];
        @memcpy(data[0..chunk.len], chunk);
        vidHeader(vid, factory_id, .dynamic, @intCast(lnum), index + 1, "", 0);
    }
}
