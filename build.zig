const std = @import("std");

pub fn build(b: *std.Build) void {
    const optimize = std.lang.Optimize.small; //b.option(std.lang.Optimize, "optimize", "Optimize mode") orelse .safe;
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_arch = .arm,
        .os_tag = .linux,
        .abi = .musleabi,
        .cpu_model = .{ .explicit = &std.Target.arm.cpu.generic },
        .cpu_features_add = std.Target.arm.featureSet(&.{ .v7a, .soft_float }),
    } });
    const exe = b.addExecutable(.{
        .name = "en7523-stock2ubi",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = optimize != .debug,
        }),
        .linkage = .static,
    });
    b.installArtifact(exe);

    const test_step = b.step("test", "Run host-side format and validation tests");
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = b.graph.host,
        .optimize = .debug,
    }) });
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
