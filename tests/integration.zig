//! End-to-end tests that run the installed `poop` binary.
//!
//! The build wires them up with the project root as working directory, after
//! the install step placed `zig-out/bin/poop` (`poop.exe` on Windows).
const std = @import("std");
const builtin = @import("builtin");

const exe_path = if (builtin.os.tag == .windows) "zig-out/bin/poop.exe" else "zig-out/bin/poop";

const Result = struct {
    term: std.process.Child.Term,
    stdout: []const u8,
    stderr: []const u8,

    fn expectExit(result: Result, code: u8) !void {
        switch (result.term) {
            .exited => |actual| {
                if (actual != code) {
                    std.debug.print(
                        "\nunexpected exit {d} (wanted {d})\nstdout: {s}\nstderr: {s}\n",
                        .{ actual, code, result.stdout, result.stderr },
                    );
                }
                try std.testing.expectEqual(code, actual);
            },
            else => return error.UnexpectedTermination,
        }
    }

    fn expectStdoutContains(result: Result, needle: []const u8) !void {
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, needle) != null);
    }
};

/// Runs the poop binary with `args`, capturing its output. The caller owns
/// `arena`, which holds the captured output.
fn run(arena: std.mem.Allocator, args: []const []const u8) !Result {
    const io = std.testing.io;

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, exe_path);
    try argv.appendSlice(arena, args);

    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_reader = child.stdout.?.readerStreaming(io, &stdout_buffer);
    const stdout = try stdout_reader.interface.allocRemaining(arena, .limited(1 << 20));

    var stderr_buffer: [4096]u8 = undefined;
    var stderr_reader = child.stderr.?.readerStreaming(io, &stderr_buffer);
    const stderr = try stderr_reader.interface.allocRemaining(arena, .limited(1 << 20));

    return .{ .term = try child.wait(io), .stdout = stdout, .stderr = stderr };
}

/// Asserts that `log` contains exactly `expected` lines (order included),
/// ignoring line endings and the trailing space cmd.exe may add.
fn expectLogOrder(log: []const u8, expected: []const []const u8) !void {
    var lines = std.mem.tokenizeAny(u8, log, "\r\n");
    for (expected) |want| {
        const line = lines.next() orelse return error.MissingLine;
        try std.testing.expectEqualStrings(want, std.mem.trim(u8, line, " "));
    }
    try std.testing.expect(lines.next() == null);
}

test "hooks run in order around each run" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const log_path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/hooks.log", .{tmp.sub_path[0..]});

    const result = try run(arena, &.{
        "--debug-mode",                                                     "--runs",                                                        "1",                                                               "--color",                                                         "never",
        "--setup",                                                          try std.fmt.allocPrint(arena, "echo setup >> {s}", .{log_path}), "--prepare",                                                       try std.fmt.allocPrint(arena, "echo prepare >> {s}", .{log_path}), "--conclude",
        try std.fmt.allocPrint(arena, "echo conclude >> {s}", .{log_path}), "--cleanup",                                                     try std.fmt.allocPrint(arena, "echo cleanup >> {s}", .{log_path}), "sleep 0.001",
    });
    try result.expectExit(0);

    const log = try tmp.dir.readFileAlloc(std.testing.io, "hooks.log", arena, .limited(1 << 20));
    try expectLogOrder(log, &.{ "setup", "prepare", "conclude", "cleanup" });
}

test "--style none suppresses the report but keeps the export" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/out.json", .{tmp.sub_path[0..]});

    const result = try run(arena, &.{
        "--debug-mode", "--runs", "1", "--style", "none", "--export-json", path, "sleep 0.001",
    });
    try result.expectExit(0);
    try std.testing.expectEqual(@as(usize, 0), result.stdout.len);

    const json = try tmp.dir.readFileAlloc(std.testing.io, "out.json", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"command\":\"sleep 0.001\"") != null);
}

test "csv and markdown exports are written" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const csv_path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/out.csv", .{tmp.sub_path[0..]});
    const markdown_path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/out.md", .{tmp.sub_path[0..]});

    const result = try run(arena, &.{
        "--debug-mode", "--runs", "1",                 "--color",     "never",
        "--export-csv", csv_path, "--export-markdown", markdown_path, "sleep 0.001",
    });
    try result.expectExit(0);

    const csv = try tmp.dir.readFileAlloc(std.testing.io, "out.csv", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.startsWith(
        u8,
        csv,
        "command,metric,unit,mean,std_dev,min,q1,median,q3,max,outliers,sample_count,available\n",
    ));
    try std.testing.expect(std.mem.indexOf(u8, csv, "sleep 0.001,wall_time,nanoseconds,") != null);

    const markdown = try tmp.dir.readFileAlloc(std.testing.io, "out.md", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.indexOf(u8, markdown, "| Command | Mean | σ | Min | Max | Relative |") != null);
    try std.testing.expect(std.mem.indexOf(u8, markdown, "| sleep 0.001 |") != null);
}

test "--env sets variables for the measured command" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    // The command succeeds only if it sees the variable.
    const args: []const []const u8 = if (builtin.os.tag == .windows)
        &.{ "--env", "POOP_TEST=hola", "--show-output", "cmd /C echo %POOP_TEST%" }
    else
        &.{ "--env", "POOP_TEST=hola", "sh -c \"[ \\\"$POOP_TEST\\\" = hola ]\"" };

    const result = try run(arena, args);
    try result.expectExit(0);
}

test "--show-output inherits the command output" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const args: []const []const u8 = if (builtin.os.tag == .windows)
        &.{ "--show-output", "cmd /C echo hola" }
    else
        &.{ "--show-output", "/bin/echo hola" };

    const result = try run(arena, args);
    try result.expectExit(0);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "hola") != null);
}

test "--help lists the options and exits successfully" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{"--help"});
    try result.expectExit(0);
    try result.expectStdoutContains("Usage: poop");
    try result.expectStdoutContains("--runs");
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

test "an unknown option fails with a usage error" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{"--nope"});
    try result.expectExit(1);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "unrecognized argument") != null);
}

test "--runs fixes the number of samples" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{ "--debug-mode", "--runs", "3", "--color", "never", "sleep 0.01" });
    try result.expectExit(0);
    try result.expectStdoutContains("Benchmark 1 (3 runs)");
    try result.expectStdoutContains("wall_time");
}

test "the delta between commands is reported" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{ "--debug-mode", "--runs", "2", "--color", "never", "sleep 0.01", "sleep 0.02" });
    try result.expectExit(0);
    try result.expectStdoutContains("+100.0%");
}

test "--export-json writes the results of every command" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/out.json", .{tmp.sub_path[0..]});
    const result = try run(arena, &.{
        "--debug-mode", "--runs", "2", "--color", "never", "--export-json", path, "sleep 0.01",
    });
    try result.expectExit(0);

    const json = try tmp.dir.readFileAlloc(std.testing.io, "out.json", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"command\":\"sleep 0.01\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"sample_count\":2") != null);
}

test "parameter sweeps expand the command" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{
        "--debug-mode", "--runs", "1", "--color", "never", "-P", "n", "1", "3", "sleep 0.0{n}",
    });
    try result.expectExit(0);
    try result.expectStdoutContains("Benchmark 3");
    try result.expectStdoutContains("sleep 0.03");
}

test "json export includes the schema version, name and parameters" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/out.json", .{tmp.sub_path[0..]});

    const result = try run(arena, &.{
        "--debug-mode", "--runs",        "1",  "--color",      "never",
        "-n",           "sweep",         "-P", "n",            "1",
        "1",            "--export-json", path, "sleep 0.0{n}",
    });
    try result.expectExit(0);

    const json = try tmp.dir.readFileAlloc(std.testing.io, "out.json", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.startsWith(u8, json, "{\"version\":1,"));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"sweep (n = 1)\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"parameters\":{\"n\":\"1\"}") != null);
}

test "--output writes the command output to a file" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/stdout.txt", .{tmp.sub_path[0..]});

    const args: []const []const u8 = if (builtin.os.tag == .windows)
        &.{ "--runs", "1", "--color", "never", "--output", path, "cmd /C echo hola" }
    else
        &.{ "--runs", "1", "--color", "never", "--output", path, "/bin/echo hola" };

    const result = try run(arena, args);
    try result.expectExit(0);

    const content = try tmp.dir.readFileAlloc(std.testing.io, "stdout.txt", arena, .limited(1 << 20));
    try std.testing.expect(std.mem.indexOf(u8, content, "hola") != null);
}

test "-i ignores only the listed exit codes" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const ignored = try run(arena, &.{ "--debug-mode", "-i=3", "--runs", "2", "--color", "never", "exit 3" });
    try ignored.expectExit(0);

    const not_ignored = try run(arena, &.{ "--debug-mode", "-i=3", "--runs", "2", "--color", "never", "exit 2" });
    try not_ignored.expectExit(1);
}

test "each command can have its own hook" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const log_path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/hooks.log", .{tmp.sub_path[0..]});

    const result = try run(arena, &.{
        "--debug-mode", "--runs",                                                      "1",       "--color",                                                     "never",
        "--setup",      try std.fmt.allocPrint(arena, "echo one >> {s}", .{log_path}), "--setup", try std.fmt.allocPrint(arena, "echo two >> {s}", .{log_path}), "sleep 0.001",
        "sleep 0.002",
    });
    try result.expectExit(0);

    const log = try tmp.dir.readFileAlloc(std.testing.io, "hooks.log", arena, .limited(1 << 20));
    try expectLogOrder(log, &.{ "one", "two" });
}

test "a failing command aborts the run" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{ "--debug-mode", "--runs", "2", "--color", "never", "exit 3" });
    try result.expectExit(1);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "failed with exit code 3") != null);
}

test "--allow-failures keeps benchmarking failing commands" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const result = try run(arena, &.{ "--debug-mode", "-f", "--runs", "2", "--color", "never", "exit 3" });
    try result.expectExit(0);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "exited non-zero and were ignored") != null);
}
