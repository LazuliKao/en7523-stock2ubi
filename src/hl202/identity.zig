const std = @import("std");
const eql = std.mem.eql;

fn field(config: []const u8, name: []const u8) ?[]const u8 {
    var result: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, config, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!eql(u8, std.mem.trim(u8, line[0..at], " \t"), name)) continue;
        if (result != null) return null;
        result = std.mem.trim(u8, line[at + 1 ..], " \t\r");
    }
    return result;
}

pub fn matches(config: []const u8, release: []const u8, compatible: []const u8) bool {
    if (!eql(u8, release, "5.4.55")) return false;
    var platforms = std.mem.splitScalar(u8, compatible, 0);
    while (platforms.next()) |item| {
        if (eql(u8, item, "econet,en7523")) break;
    } else return false;

    if (!eql(u8, field(config, "Manufacturer") orelse return false, "H3CT")) return false;
    const model = field(config, "ModelName") orelse return false;
    if (eql(u8, model, "HL202-DU-C")) return true;
    // The audited -C stock V1.0.29 image uses the shorter family name.
    return eql(u8, model, "HL202-DU") and
        eql(u8, field(config, "InternalVersion") orelse return false, "V100R001B07D006SP1202");
}
