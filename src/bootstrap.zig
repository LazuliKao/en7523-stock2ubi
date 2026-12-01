const std = @import("std");
const layout = @import("layout.zig");

pub const bl_size = 83794;
pub const fip_size = 450019;
pub const upload_size = bl_size + fip_size;
const fip_blocks = std.math.divCeil(usize, fip_size, layout.leb_size) catch unreachable;
pub const block_count = 2 + fip_blocks + 1;
pub const end = (1 + block_count) * layout.peb_size;

const layout_id = 0x7fffefff;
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

fn vidHeader(header: *[64]u8, lnum: u32, table: bool, seq: u64, data: []const u8) void {
    @memset(header, 0);
    put(u32, header, 0, 0x55424921);
    header[4] = 1;
    header[5] = if (table) 1 else 2;
    header[7] = if (table) 5 else 0; // UBI_COMPAT_REJECT
    put(u32, header, 8, if (table) layout_id else 0);
    put(u32, header, 12, lnum);
    if (!table) {
        put(u32, header, 20, @intCast(data.len));
        put(u32, header, 24, fip_blocks);
        put(u32, header, 32, crc(data));
    }
    put(u64, header, 40, seq);
    put(u32, header, 60, crc(header[0..60]));
}

fn volumeTable(bytes: *[vtbl_record_size * vtbl_records]u8) void {
    @memset(bytes, 0);
    const first = bytes[0..vtbl_record_size];
    put(u32, first, 0, @intCast(std.math.divCeil(usize, 0x100000, layout.leb_size) catch unreachable));
    put(u32, first, 4, 1);
    first[12] = 2; // static
    put(u16, first, 14, 3);
    first[16..19].* = "fip".*;
    for (0..vtbl_records) |i| {
        const record = bytes[i * vtbl_record_size ..][0..vtbl_record_size];
        put(u32, record, 168, crc(record[0..168]));
    }
}

/// Emit one PEB at a time so only a single eraseblock buffer is needed.
/// The EOF marker is specific to the matching Airoha BL2; it prevents that
/// scanner from interpreting the stock UBI volume table farther into NAND.
pub fn render(peb: *[layout.peb_size]u8, index: usize, fip: *const [fip_size]u8, image_seq: u32) void {
    std.debug.assert(index < block_count and image_seq != 0);
    @memset(peb, 0xff);
    const eof = index == block_count - 1;
    ecHeader(peb[0..64], image_seq, eof);
    if (eof) return;

    const vid = peb[layout.page_size..][0..64];
    const data = peb[layout.data_offset..];
    if (index < 2) {
        volumeTable(data[0 .. vtbl_record_size * vtbl_records]);
        vidHeader(vid, @intCast(index), true, index + 1, "");
    } else {
        const start = (index - 2) * layout.leb_size;
        const chunk = fip[start..@min(start + layout.leb_size, fip.len)];
        @memcpy(data[0..chunk.len], chunk);
        vidHeader(vid, @intCast(index - 2), false, index + 1, chunk);
    }
}
