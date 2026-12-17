const std = @import("std");
const builtin = @import("builtin");

pub fn build(b: *std.Build) void {
    if (builtin.zig_version.major != 0 or builtin.zig_version.minor < 16 or builtin.zig_version.minor > 17) {
        @compileError("poop requires Zig 0.16.0 or 0.17.0");
    }
    const io = b.graph.io;
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const main = b.addModule("poop", .{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = b.option(bool, "strip", "strip the binary"),
        .link_libc = true,
    });

    const exe = b.addExecutable(.{
        .name = "poop",
        .root_module = main,
    });

    // Android binaries are dynamically linked against bionic; the compiler
    // then also knows the interpreter (/system/bin/linker64).
    if (target.result.abi.isAndroid()) exe.linkage = .dynamic;

    if ((comptime builtin.target.os.tag.isDarwin()) and target.result.os.tag.isDarwin()) {
        if (std.zig.system.darwin.getSdk(b.allocator, io, &target.result)) |sdk| {
            main.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "/System/Library/PrivateFrameworks/" }) });
        } else {
            @panic("no Apple SDK found");
        }
        main.linkFramework("kperf", .{});
        main.linkFramework("kperfdata", .{});
    }

    b.installArtifact(exe);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}
