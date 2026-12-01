const std = @import("std");

pub const block_size = 512;

pub fn paddedSize(size: usize) usize {
    return std.mem.alignForward(usize, size, block_size);
}

fn octal(field: []u8, value: usize) void {
    @memset(field[0 .. field.len - 1], '0');
    field[field.len - 1] = 0;
    var number = value;
    var pos = field.len - 1;
    while (number != 0) : (number >>= 3) {
        pos -= 1;
        field[pos] = '0' + @as(u8, @intCast(number & 7));
    }
}

pub fn header(name: []const u8, size: usize) [block_size]u8 {
    std.debug.assert(name.len < 100);
    var h: [block_size]u8 = @splat(0);
    @memcpy(h[0..name.len], name);
    octal(h[100..108], 0o600);
    octal(h[108..116], 0);
    octal(h[116..124], 0);
    octal(h[124..136], size);
    octal(h[136..148], 0);
    @memset(h[148..156], ' ');
    h[156] = '0';
    h[257..265].* = "ustar\x0000".*;
    var sum: usize = 0;
    for (h) |b| sum += b;
    octal(h[148..155], sum);
    return h;
}
