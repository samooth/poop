const std = @import("std");
const builtin = @import("builtin");
const completions = @import("src/completions.zig");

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
    b.installFile("doc/poop.1", "share/man/man1/poop.1");

    // Shell completions, generated from the CLI usage text.
    const generated = b.addWriteFiles();
    const bash_completion = generated.add("poop.bash", completions.bash(b.allocator) catch @panic("out of memory"));
    const zsh_completion = generated.add("_poop", completions.zsh(b.allocator) catch @panic("out of memory"));
    const fish_completion = generated.add("poop.fish", completions.fish(b.allocator) catch @panic("out of memory"));
    const install_bash = b.addInstallFileWithDir(bash_completion, .{ .custom = "share/bash-completion/completions" }, "poop");
    b.getInstallStep().dependOn(&install_bash.step);
    const install_zsh = b.addInstallFileWithDir(zsh_completion, .{ .custom = "share/zsh/site-functions" }, "_poop");
    b.getInstallStep().dependOn(&install_zsh.step);
    const install_fish = b.addInstallFileWithDir(fish_completion, .{ .custom = "share/fish/vendor_completions.d" }, "poop.fish");
    b.getInstallStep().dependOn(&install_fish.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit and integration tests");
    test_step.dependOn(&run_tests.step);

    // Integration tests spawn the installed binary, so they run from the
    // project root after the install step.
    const integration_mod = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const integration_tests = b.addTest(.{ .root_module = integration_mod });
    const run_integration = b.addRunArtifact(integration_tests);
    run_integration.setCwd(b.path("."));
    run_integration.step.dependOn(b.getInstallStep());
    test_step.dependOn(&run_integration.step);
}
