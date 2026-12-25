const std = @import("std");
const assert = std.debug.assert;
const progress = @import("./progress.zig");
const json_export = @import("./export.zig");
const platform = @import("./platform.zig");
const portable = @import("./portable.zig");
const param = @import("./parameters.zig");
const MAX_SAMPLES = 10000;
const version = "0.1.0";
const builtin = @import("builtin");
const native_os = builtin.os.tag;

const usage_text = @import("./usage.zig").text;

const Perf = platform.Perf;

/// Deterministic stand-in for `Perf` used by `--debug-mode`, so the
/// integration tests can exercise the CLI without running commands or
/// touching hardware counters. `sleep <seconds>` takes that long and
/// `exit <code>` reports that exit code; everything else takes 1ms and
/// succeeds. The counters are fixed multiples of the wall time.
const MockPerf = struct {
    sample: Sample = undefined,

    fn measure(mock: *MockPerf, argv: []const []const u8, w: *std.Io.Writer, discarded: *?usize, options: RunOptions) !std.process.Child.Term {
        _ = w;
        _ = discarded;
        _ = options;

        var exit_code: u8 = 0;
        var wall_time: u64 = std.time.ns_per_ms;
        if (argv.len == 2) {
            if (std.mem.eql(u8, argv[0], "exit")) {
                exit_code = std.fmt.parseInt(u8, argv[1], 10) catch 1;
            } else if (std.mem.eql(u8, argv[0], "sleep")) {
                if (std.fmt.parseFloat(f64, argv[1])) |seconds| {
                    wall_time = @intFromFloat(seconds * @as(f64, std.time.ns_per_s));
                } else |_| {}
            }
        }

        mock.sample = .{
            .wall_time = wall_time,
            .user_time = wall_time * 6 / 10,
            .system_time = wall_time * 3 / 10,
            .cpu_time = wall_time * 9 / 10,
            .cpu_cycles = wall_time * 10,
            .instructions = wall_time * 8,
            .cache_references = wall_time / 2,
            .cache_misses = wall_time / 10,
            .branch_misses = wall_time / 20,
            .peak_rss = 1024 * 1024,
        };
        return .{ .exited = exit_code };
    }
};

/// The measurement backend: the platform's real counters, or the
/// deterministic mock behind `--debug-mode`.
const Backend = union(enum) {
    real: Perf,
    /// Generic backend, used on macOS when kperf is unavailable.
    portable: portable.Perf,
    mock: MockPerf,

    fn init(debug_mode: bool, gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Backend {
        if (debug_mode) return .{ .mock = .{} };
        if (comptime builtin.os.tag == .macos) {
            const real = Perf.init(gpa, io, environ_map) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    // Any other failure (permissions, SIP, a VM without PMU
                    // access, unsupported events) only loses the hardware
                    // counters; the rest can still be measured.
                    std.debug.print(
                        "warning: hardware counters unavailable on macOS ({s}); falling back to wall-clock time, CPU time and memory\n",
                        .{@errorName(err)},
                    );
                    return .{ .portable = try portable.Perf.init(gpa, io, environ_map) };
                },
            };
            return .{ .real = real };
        }
        return .{ .real = try .init(gpa, io, environ_map) };
    }

    fn deinit(backend: *Backend) void {
        switch (backend.*) {
            .real => |*real| real.deinit(),
            .portable => |*portable_backend| portable_backend.deinit(),
            .mock => {},
        }
    }

    fn measure(
        backend: *Backend,
        argv: []const []const u8,
        w: *std.Io.Writer,
        discarded: *?usize,
        options: RunOptions,
    ) !std.process.Child.Term {
        return switch (backend.*) {
            .real => |*real| real.measure(argv, w, discarded, options),
            .portable => |*portable_backend| portable_backend.measure(argv, w, discarded, options),
            .mock => |*mock| mock.measure(argv, w, discarded, options),
        };
    }

    fn sample(backend: *const Backend) Sample {
        return switch (backend.*) {
            .real => |real| real.sample,
            .portable => |portable_backend| portable_backend.sample,
            .mock => |mock| mock.sample,
        };
    }

    /// What this backend can actually report right now.
    fn availability(backend: *const Backend) platform.Availability {
        return switch (backend.*) {
            .real => |real| .{ .counters = real.countersAvailable() },
            .portable => .{ .counters = false },
            .mock => .{},
        };
    }
};

/// Per-command progress while runs are interleaved.
const CommandState = struct {
    sample_index: usize = 0,
    warmup_done: u64 = 0,
    /// Sum of this command's measured wall times, used for --duration.
    elapsed_ns: u64 = 0,
    finished: bool = false,
    availability: platform.Availability = .{},
};

pub const Command = struct {
    raw_cmd: []const u8,
    /// Optional label from --command-name, shown instead of the command line.
    name: ?[]const u8 = null,
    argv: []const []const u8,
    measurements: Measurements,
    sample_count: usize,
    /// Runs that exited non-zero but were ignored by -f/-i.
    failed_runs: usize = 0,
    /// Metric availability while this command ran (counters may be denied
    /// by the kernel at runtime).
    availability: platform.Availability = .{},
    /// Hooks for this command, with parameters substituted.
    hooks: Hooks = .{},
    /// Parameter values of this command (from -P/-L), if any.
    parameters: []const param.Value = &.{},
    /// Raw samples in run order, kept for the JSON export and warnings.
    samples: []const Sample = &.{},

    pub const Measurements = struct {
        wall_time: Measurement,
        user_time: Measurement,
        system_time: Measurement,
        cpu_time: Measurement,
        peak_rss: Measurement,
        cpu_cycles: Measurement,
        instructions: Measurement,
        cache_references: Measurement,
        cache_misses: Measurement,
        branch_misses: Measurement,
    };
};

pub const Sample = struct {
    wall_time: u64,
    user_time: u64,
    system_time: u64,
    cpu_time: u64,
    cpu_cycles: u64,
    instructions: u64,
    cache_references: u64,
    cache_misses: u64,
    branch_misses: u64,
    peak_rss: u64,

    pub fn lessThanContext(comptime field: []const u8) type {
        return struct {
            fn lessThan(
                _: void,
                lhs: Sample,
                rhs: Sample,
            ) bool {
                return @field(lhs, field) < @field(rhs, field);
            }
        };
    }
};

/// Names of the fields of struct `T`.
///
/// Zig 0.17 removed `@typeInfo(T).@"struct".fields` in favour of the parallel
/// `field_names`/`field_types` arrays, while 0.16 only exposes `fields`. This
/// helper keeps call sites identical on both versions.
pub inline fn structFieldNames(comptime T: type) []const [:0]const u8 {
    if (comptime builtin.zig_version.major > 0 or builtin.zig_version.minor >= 17) {
        return @typeInfo(T).@"struct".field_names;
    } else {
        return comptime blk: {
            var names: [@typeInfo(T).@"struct".fields.len][:0]const u8 = undefined;
            for (@typeInfo(T).@"struct".fields, 0..) |field, i| names[i] = field.name;
            break :blk names[0..];
        };
    }
}

/// Compares completion values against the members of enum `T`.
fn expectEnumValues(actual: []const []const u8, comptime T: type) !void {
    if (comptime builtin.zig_version.major > 0 or builtin.zig_version.minor >= 17) {
        const names = @typeInfo(T).@"enum".field_names;
        try std.testing.expectEqual(names.len, actual.len);
        inline for (names, 0..) |name, i| try std.testing.expectEqualStrings(name, actual[i]);
    } else {
        const fields = @typeInfo(T).@"enum".fields;
        try std.testing.expectEqual(fields.len, actual.len);
        inline for (fields, 0..) |field, i| try std.testing.expectEqualStrings(field.name, actual[i]);
    }
}

/// The unit of metric `field_name`.
fn unitFor(comptime field_name: []const u8) Measurement.Unit {
    if (comptime std.mem.eql(u8, field_name, "wall_time") or
        std.mem.eql(u8, field_name, "user_time") or
        std.mem.eql(u8, field_name, "system_time") or
        std.mem.eql(u8, field_name, "cpu_time"))
    {
        return .nanoseconds;
    }
    if (comptime std.mem.eql(u8, field_name, "peak_rss")) return .bytes;
    return .count;
}

pub const CpuTimes = struct {
    user: u64,
    system: u64,
    total: u64,
};

/// Extracts user, system and total CPU time from a wait4/rusage result.
/// Takes `anytype` because the rusage type differs per platform; only
/// POSIX backends call it.
pub fn cpuTimes(rusage: anytype) CpuTimes {
    const user = timevalToNanoseconds(rusage.utime);
    const system = timevalToNanoseconds(rusage.stime);
    return .{ .user = user, .system = system, .total = user + system };
}

fn timevalToNanoseconds(tv: anytype) u64 {
    const sec: u64 = @intCast(tv.sec);
    const usec: u64 = @intCast(tv.usec);
    return sec * std.time.ns_per_s + usec * std.time.ns_per_us;
}

const ColorMode = enum {
    auto,
    never,
    ansi,
};

const StyleMode = enum {
    auto,
    basic,
    full,
    nocolor,
    color,
    none,
};

/// How a style maps to colour, the progress bar and the report.
const StyleOptions = struct {
    color: ColorMode,
    /// null decides from the terminal (`--color` behaviour).
    interactive: ?bool = null,
    /// Suppress the report table (exports still work).
    quiet: bool = false,
};

fn styleOptions(style: StyleMode) StyleOptions {
    return switch (style) {
        .auto => .{ .color = .auto },
        .basic => .{ .color = .never, .interactive = false },
        .full => .{ .color = .ansi, .interactive = true },
        .nocolor => .{ .color = .never, .interactive = true },
        .color => .{ .color = .ansi, .interactive = false },
        .none => .{ .color = .never, .interactive = false, .quiet = true },
    };
}

test "HookOptions validate accepts one hook or one per command" {
    var options: HookOptions = .{};
    defer options.setup.deinit(std.testing.allocator);

    try options.validate(2);

    try options.setup.append(std.testing.allocator, "setup");
    try options.validate(1);
    try options.validate(5);

    try options.setup.append(std.testing.allocator, "setup2");
    try options.validate(2);
    try std.testing.expectError(error.HookCountMismatch, options.validate(3));
}

test "resolveHook picks per command and substitutes parameters" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const combination = [_]param.Value{
        .{ .name = "threads", .value = "4" },
        .{ .name = "branch", .value = "perf" },
    };
    try std.testing.expect((try resolveHook(arena, &.{}, 0, &combination)) == null);

    const single = [_][]const u8{"make -j {threads}"};
    try std.testing.expectEqualStrings("make -j 4", (try resolveHook(arena, &single, 1, &combination)).?);

    const per_command = [_][]const u8{ "make -j {threads}", "git checkout {branch}" };
    try std.testing.expectEqualStrings("make -j 4", (try resolveHook(arena, &per_command, 0, &combination)).?);
    try std.testing.expectEqualStrings("git checkout perf", (try resolveHook(arena, &per_command, 1, &combination)).?);
}

test "styleOptions maps styles to colour, interactivity and quiet" {
    try std.testing.expectEqual(ColorMode.auto, styleOptions(.auto).color);
    try std.testing.expectEqual(@as(?bool, null), styleOptions(.auto).interactive);

    try std.testing.expectEqual(ColorMode.never, styleOptions(.basic).color);
    try std.testing.expectEqual(@as(?bool, false), styleOptions(.basic).interactive);

    try std.testing.expectEqual(ColorMode.ansi, styleOptions(.full).color);
    try std.testing.expectEqual(@as(?bool, true), styleOptions(.full).interactive);

    try std.testing.expectEqual(ColorMode.never, styleOptions(.nocolor).color);
    try std.testing.expectEqual(@as(?bool, true), styleOptions(.nocolor).interactive);

    try std.testing.expectEqual(ColorMode.ansi, styleOptions(.color).color);
    try std.testing.expectEqual(@as(?bool, false), styleOptions(.color).interactive);

    try std.testing.expect(styleOptions(.none).quiet);
}

/// Which non-zero exit codes may be ignored while benchmarking.
const FailurePolicy = struct {
    ignore_all: bool = false,
    codes: std.bit_set.IntegerBitSet(256) = .empty,

    fn shouldIgnore(policy: FailurePolicy, code: u8) bool {
        return policy.ignore_all or policy.codes.isSet(code);
    }

    /// Adds the comma-separated exit codes in `text`.
    fn addCodes(policy: *FailurePolicy, text: []const u8) !void {
        var it = std.mem.splitScalar(u8, text, ',');
        while (it.next()) |item| {
            const trimmed = std.mem.trim(u8, item, " ");
            if (trimmed.len == 0) continue;
            policy.codes.set(try std.fmt.parseInt(u8, trimmed, 10));
        }
    }
};

/// A command as given on the CLI, before parameter expansion.
const CommandTemplate = struct {
    raw: []const u8,
    name: ?[]const u8 = null,
};

/// Applies `names` to `templates`: a single name labels every command,
/// otherwise there must be exactly one name per command.
fn applyCommandNames(templates: []CommandTemplate, names: []const []const u8) !void {
    switch (names.len) {
        0 => return,
        1 => {
            for (templates) |*template| template.name = names[0];
        },
        else => {
            if (names.len != templates.len) return error.CommandNameCountMismatch;
            for (templates, names) |*template, name| template.name = name;
        },
    }
}

/// Modified Z-score above which the first run is reported as an outlier
/// (Iglewicz and Hoaglin recommend 3.5).
const outlier_z_threshold: f64 = 3.5;

/// Below this, process startup dominates the measurement.
const fast_command_ns: u64 = 5 * std.time.ns_per_ms;

/// Modified Z-score of `values[0]` within `values`: |x0 - median| / MAD.
/// Returns 0 for fewer than 3 values or when x0 equals the median, and
/// infinity when the MAD is 0 but x0 differs from the median.
fn firstValueModifiedZScore(arena: std.mem.Allocator, values: []const f64) !f64 {
    if (values.len < 3) return 0;

    const sorted = try arena.dupe(f64, values);
    std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
    const median = sorted[sorted.len / 2];

    const deviations = try arena.alloc(f64, values.len);
    for (values, deviations) |value, *deviation| deviation.* = @abs(value - median);
    std.mem.sort(f64, deviations, {}, std.sort.asc(f64));
    const mad = deviations[deviations.len / 2];

    if (mad == 0) return if (values[0] == median) 0 else std.math.inf(f64);
    return @abs(values[0] - median) / mad;
}

/// Prints hints about suspicious measurements to stderr.
fn printWarnings(arena: std.mem.Allocator, command: Command) !void {
    var warnings: std.ArrayList([]const u8) = .empty;
    defer warnings.deinit(arena);

    if (command.samples.len >= 3) {
        const wall_times = try arena.alloc(f64, command.samples.len);
        for (command.samples, wall_times) |sample, *value| value.* = @floatFromInt(sample.wall_time);
        if (try firstValueModifiedZScore(arena, wall_times) > outlier_z_threshold) {
            try warnings.append(arena, "the first run looks like an outlier (cold start?); consider --warmup");
        }
    }
    if (command.measurements.wall_time.mean < @as(f64, @floatFromInt(fast_command_ns))) {
        try warnings.append(arena, "the command takes under 5 ms; process startup dominates the measurement");
    }
    if (command.failed_runs != 0) {
        try warnings.append(arena, try std.fmt.allocPrint(arena, "{d} run(s) exited non-zero and were ignored", .{command.failed_runs}));
    }

    for (warnings.items, 0..) |warning, i| {
        if (i == 0) std.debug.print("\n", .{});
        std.debug.print("  Warning: {s}\n", .{warning});
    }
}

/// Where the measured command's stdout goes.
const OutputPolicy = union(enum) {
    /// Discard it (/dev/null).
    ignore,
    /// Show it on the terminal.
    inherit,
    /// Write it to this file (recreated for every run).
    file: []const u8,
};

/// Where the measured command's stdin comes from.
const InputPolicy = union(enum) {
    inherit,
    ignore,
    file: []const u8,
};

/// Per-run options for the measured command.
pub const RunOptions = struct {
    output: OutputPolicy = .ignore,
    input: InputPolicy = .inherit,
    /// Inherit stderr too, instead of capturing it for error messages.
    inherit_stderr: bool = false,
    /// Replaces the child environment when set.
    environ_map: ?*const std.process.Environ.Map = null,
};

fn outputPolicy(value: []const u8) OutputPolicy {
    if (std.mem.eql(u8, value, "null")) return .ignore;
    if (std.mem.eql(u8, value, "inherit")) return .inherit;
    return .{ .file = value };
}

fn inputPolicy(value: []const u8) InputPolicy {
    if (std.mem.eql(u8, value, "inherit")) return .inherit;
    if (std.mem.eql(u8, value, "null")) return .ignore;
    return .{ .file = value };
}

/// The stdio configuration for the measured command's stdin, opening
/// `opened` when it reads from a file.
pub fn stdioInput(io: std.Io, input: InputPolicy, opened: *?std.Io.File) !std.process.SpawnOptions.StdIo {
    return switch (input) {
        .inherit => .inherit,
        .ignore => .ignore,
        .file => |path| blk: {
            const file = try std.Io.Dir.cwd().openFile(io, path, .{});
            opened.* = file;
            break :blk .{ .file = file };
        },
    };
}

/// The stdio configuration for the measured command's stdout, opening
/// `opened` when it writes to a file.
pub fn stdioOutput(io: std.Io, output: OutputPolicy, opened: *?std.Io.File) !std.process.SpawnOptions.StdIo {
    return switch (output) {
        .ignore => .ignore,
        .inherit => .inherit,
        .file => |path| blk: {
            const file = try std.Io.Dir.cwd().createFile(io, path, .{});
            opened.* = file;
            break :blk .{ .file = file };
        },
    };
}

/// Copies `base` and applies the `NAME=VALUE` `assignments` on top.
fn environWithOverrides(
    arena: std.mem.Allocator,
    base: std.process.Environ.Map,
    assignments: []const []const u8,
) !std.process.Environ.Map {
    var map = try base.clone(arena);
    for (assignments) |assignment| {
        const equals = std.mem.indexOfScalar(u8, assignment, '=') orelse return error.InvalidAssignment;
        try map.put(assignment[0..equals], assignment[equals + 1 ..]);
    }
    return map;
}

/// Commands run around the benchmarked command, through a shell.
const Hooks = struct {
    /// Once before the runs of each command.
    setup: ?[]const u8 = null,
    /// Before every (warmup and measured) execution.
    prepare: ?[]const u8 = null,
    /// After every (warmup and measured) execution.
    conclude: ?[]const u8 = null,
    /// Once after the runs of each command, also on failure.
    cleanup: ?[]const u8 = null,
};

/// Hooks as given on the CLI; each may be repeated once per command.
const HookOptions = struct {
    setup: std.ArrayList([]const u8) = .empty,
    prepare: std.ArrayList([]const u8) = .empty,
    conclude: std.ArrayList([]const u8) = .empty,
    cleanup: std.ArrayList([]const u8) = .empty,

    /// Each hook must be given once (for every command) or once per command.
    fn validate(options: HookOptions, command_count: usize) !void {
        const lists = [_][]const []const u8{
            options.setup.items,
            options.prepare.items,
            options.conclude.items,
            options.cleanup.items,
        };
        for (lists) |list| {
            if (list.len > 1 and list.len != command_count) return error.HookCountMismatch;
        }
    }
};

/// Picks the hook for command `index` (a single hook applies to every
/// command) and substitutes the parameter values.
fn resolveHook(
    arena: std.mem.Allocator,
    hook_list: []const []const u8,
    index: usize,
    combination: []const param.Value,
) !?[]const u8 {
    if (hook_list.len == 0) return null;
    const hook = if (hook_list.len == 1) hook_list[0] else hook_list[index];
    return try param.substitute(arena, hook, combination);
}

/// True when `name` has no path separator and is not an executable on `$PATH`.
fn isBareUnresolved(
    io: std.Io,
    arena: std.mem.Allocator,
    name: []const u8,
    environ_map: *const std.process.Environ.Map,
) bool {
    if (std.mem.indexOfScalar(u8, name, '/') != null or std.mem.indexOfScalar(u8, name, '\\') != null) return false;
    const path = environ_map.get("PATH") orelse return true;
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = std.fs.path.join(arena, &.{ dir, name }) catch return false;
        if (pathExists(io, candidate)) return false;
        // Windows executables usually carry an extension.
        if (builtin.os.tag == .windows) {
            var exe_buffer: [std.fs.max_path_bytes]u8 = undefined;
            const with_exe = std.fmt.bufPrint(&exe_buffer, "{s}.exe", .{candidate}) catch return false;
            if (pathExists(io, with_exe)) return false;
        }
    }
    return true;
}

/// True when `path` exists. A relative path is treated as nonexistent (PATH
/// entries are absolute in practice), and the check opens and closes the file
/// rather than calling `accessAbsolute`, which panics on some Windows syscall
/// statuses instead of returning an error.
fn pathExists(io: std.Io, path: []const u8) bool {
    if (!std.fs.path.isAbsolute(path)) return false;
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    file.close(io);
    return true;
}

/// Runs one measurement and turns a spawn failure into a clean, actionable
/// message instead of a Zig error trace. A command that cannot be executed is
/// almost always a wrong path or a command that was split into several
/// arguments (each argument is a separate command), so the message names the
/// offending command and explains the quoting rule.
fn measureOrExit(
    io: std.Io,
    arena: std.mem.Allocator,
    backend: *Backend,
    command: *const Command,
    w: *std.Io.Writer,
    discarded: *?usize,
    run_options: RunOptions,
    environ_map: *const std.process.Environ.Map,
) anyerror!std.process.Child.Term {
    return backend.measure(command.argv, w, discarded, run_options) catch |err| switch (err) {
        error.FileNotFound, error.AccessDenied => {
            const name = command.argv[0];
            std.debug.print("error: cannot execute '{s}': {s}\n", .{ command.raw_cmd, @errorName(err) });
            if (isBareUnresolved(io, arena, name, environ_map)) {
                std.debug.print("hint: '{s}' is not an executable on $PATH. If it was meant as an argument, the command was split: quote the whole command (e.g. 'poop -- \"/usr/bin/echo hi\"') or wrap it in a shell (e.g. 'poop -- \"sh -c \\\"/usr/bin/echo hi\\\"\"')\n", .{name});
            } else {
                std.debug.print("hint: check the path, or quote the command if it contains arguments (e.g. 'poop -- \"/usr/bin/echo hi\"')\n", .{});
            }
            std.process.exit(1);
        },
        else => return err,
    };
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var arena_instance = std.heap.ArenaAllocator.init(gpa);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var threaded: std.Io.Threaded = .init(gpa, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    defer threaded.deinit();
    const io = threaded.io();

    const args = try init.args.toSlice(arena);
    const environ_map = try init.environ.createMap(arena);

    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout_w = &stdout.interface;

    var commands: std.ArrayList(Command) = .empty;
    var max_nano_seconds: u64 = std.time.ns_per_s * 5;
    var color: ColorMode = .auto;
    var failure_policy: FailurePolicy = .{};
    var export_json_path: ?[]const u8 = null;
    var export_csv_path: ?[]const u8 = null;
    var export_markdown_path: ?[]const u8 = null;
    var export_asciidoc_path: ?[]const u8 = null;
    var export_orgmode_path: ?[]const u8 = null;
    var runs: ?u64 = null;
    var min_runs: ?u64 = null;
    var max_runs: ?u64 = null;
    var warmup_runs: u64 = 0;
    var hook_options: HookOptions = .{};
    var debug_mode = false;
    var duration_set = false;
    var parameters: std.ArrayList(param.Parameter) = .empty;
    var parameter_step: f64 = 1;
    var parameter_step_text: ?[]const u8 = null;
    var command_templates: std.ArrayList(CommandTemplate) = .empty;
    var command_names: std.ArrayList([]const u8) = .empty;
    var style: ?StyleMode = null;
    var color_set = false;
    var output_value: ?[]const u8 = null;
    var input_value: ?[]const u8 = null;
    var show_output = false;
    var env_assignments: std.ArrayList([]const u8) = .empty;

    var arg_i: usize = 1;
    while (arg_i < args.len) : (arg_i += 1) {
        const arg = args[arg_i];
        const option = splitOption(arg);
        if (!std.mem.startsWith(u8, option.name, "-")) {
            try command_templates.append(arena, .{ .raw = arg });
        } else if (std.mem.eql(u8, option.name, "-h") or std.mem.eql(u8, option.name, "--help")) {
            try stdout_w.writeAll(usage_text);
            try stdout_w.flush();
            return std.process.cleanExit(io);
        } else if (std.mem.eql(u8, option.name, "-V") or std.mem.eql(u8, option.name, "--version")) {
            try stdout_w.print("poop {s}\n", .{version});
            try stdout_w.flush();
            return std.process.cleanExit(io);
        } else if (std.mem.eql(u8, arg, "--")) {
            // Everything after `--` is a command, even if it starts with '-'.
            for (args[arg_i + 1 ..]) |rest| try command_templates.append(arena, .{ .raw = rest });
            arg_i = args.len;
        } else if (std.mem.eql(u8, option.name, "-d") or std.mem.eql(u8, option.name, "--duration")) {
            const next = optionValue(args, &arg_i, option.name, option.inline_value, "a duration in milliseconds");
            const max_ms = parseCount(option.name, next);
            max_nano_seconds = std.math.mul(u64, std.time.ns_per_ms, max_ms) catch {
                std.debug.print("duration '{s}' ms is too large\n", .{next});
                std.process.exit(1);
            };
            duration_set = true;
        } else if (std.mem.eql(u8, option.name, "-r") or std.mem.eql(u8, option.name, "--runs")) {
            runs = parseCount(option.name, optionValue(args, &arg_i, option.name, option.inline_value, "a run count"));
        } else if (std.mem.eql(u8, option.name, "--min-runs")) {
            min_runs = parseCount(option.name, optionValue(args, &arg_i, option.name, option.inline_value, "a run count"));
        } else if (std.mem.eql(u8, option.name, "--max-runs")) {
            max_runs = parseCount(option.name, optionValue(args, &arg_i, option.name, option.inline_value, "a run count"));
        } else if (std.mem.eql(u8, option.name, "-w") or std.mem.eql(u8, option.name, "--warmup")) {
            warmup_runs = parseCount(option.name, optionValue(args, &arg_i, option.name, option.inline_value, "a run count"));
        } else if (std.mem.eql(u8, option.name, "-P") or std.mem.eql(u8, option.name, "--parameter-scan")) {
            const name = optionValue(args, &arg_i, option.name, option.inline_value, "a name, minimum and maximum");
            const min_text = optionValue(args, &arg_i, option.name, null, "a minimum");
            const max_text = optionValue(args, &arg_i, option.name, null, "a maximum");
            const min = parseFloat(option.name, min_text);
            const max = parseFloat(option.name, max_text);
            if (!std.math.isFinite(min) or !std.math.isFinite(max)) {
                std.debug.print("--parameter-scan bounds must be finite numbers\n", .{});
                std.process.exit(1);
            }
            if (min > max) {
                std.debug.print("--parameter-scan minimum {s} is greater than maximum {s}\n", .{ min_text, max_text });
                std.process.exit(1);
            }
            try parameters.append(arena, .{ .scan = .{
                .name = name,
                .min = min,
                .max = max,
                .decimals = @max(param.decimalPlaces(min_text), param.decimalPlaces(max_text)),
            } });
        } else if (std.mem.eql(u8, option.name, "-D") or std.mem.eql(u8, option.name, "--parameter-step-size")) {
            parameter_step_text = optionValue(args, &arg_i, option.name, option.inline_value, "a step size");
            parameter_step = parseFloat(option.name, parameter_step_text.?);
        } else if (std.mem.eql(u8, option.name, "-L") or std.mem.eql(u8, option.name, "--parameter-list")) {
            const name = optionValue(args, &arg_i, option.name, option.inline_value, "a name and a value list");
            const values_text = optionValue(args, &arg_i, option.name, null, "a value list");
            var values: std.ArrayList([]const u8) = .empty;
            var it = std.mem.splitScalar(u8, values_text, ',');
            while (it.next()) |value| {
                if (value.len != 0) try values.append(arena, value);
            }
            if (values.items.len == 0) {
                std.debug.print("empty value list for parameter '{s}'\n", .{name});
                std.process.exit(1);
            }
            try parameters.append(arena, .{ .list = .{ .name = name, .values = try values.toOwnedSlice(arena) } });
        } else if (std.mem.eql(u8, option.name, "--color")) {
            const next = optionValue(args, &arg_i, option.name, option.inline_value, "a mode ('auto', 'never' or 'ansi')");
            if (std.meta.stringToEnum(ColorMode, next)) |when| {
                color = when;
                color_set = true;
            } else {
                std.debug.print(
                    \\unable to parse --color argument '{s}'
                    \\
                    \\available options are 'auto', 'never' and 'ansi'
                    \\
                , .{next});
                std.process.exit(1);
            }
        } else if (std.mem.eql(u8, option.name, "--style")) {
            const next = optionValue(args, &arg_i, option.name, option.inline_value, "a style");
            style = std.meta.stringToEnum(StyleMode, next) orelse {
                std.debug.print(
                    \\unable to parse --style argument '{s}'
                    \\
                    \\available options are 'auto', 'basic', 'full', 'nocolor', 'color' and 'none'
                    \\
                , .{next});
                std.process.exit(1);
            };
        } else if (std.mem.eql(u8, option.name, "-f") or std.mem.eql(u8, option.name, "--allow-failures")) {
            failure_policy.ignore_all = true;
        } else if (std.mem.eql(u8, option.name, "-i") or std.mem.eql(u8, option.name, "--ignore-failure")) {
            if (option.inline_value) |codes| {
                failure_policy.addCodes(codes) catch {
                    std.debug.print("invalid exit code list for --ignore-failure: '{s}'\n", .{codes});
                    std.process.exit(1);
                };
            } else {
                failure_policy.ignore_all = true;
            }
        } else if (std.mem.eql(u8, option.name, "-n") or std.mem.eql(u8, option.name, "--command-name")) {
            try command_names.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a name"));
        } else if (std.mem.eql(u8, option.name, "--output")) {
            output_value = optionValue(args, &arg_i, option.name, option.inline_value, "an output target");
        } else if (std.mem.eql(u8, option.name, "--input")) {
            input_value = optionValue(args, &arg_i, option.name, option.inline_value, "an input source");
        } else if (std.mem.eql(u8, option.name, "--show-output")) {
            show_output = true;
        } else if (std.mem.eql(u8, option.name, "--env")) {
            try env_assignments.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a NAME=VALUE assignment"));
        } else if (std.mem.eql(u8, option.name, "--export-json")) {
            export_json_path = optionValue(args, &arg_i, option.name, option.inline_value, "a file path");
        } else if (std.mem.eql(u8, option.name, "--export-csv")) {
            export_csv_path = optionValue(args, &arg_i, option.name, option.inline_value, "a file path");
        } else if (std.mem.eql(u8, option.name, "--export-markdown")) {
            export_markdown_path = optionValue(args, &arg_i, option.name, option.inline_value, "a file path");
        } else if (std.mem.eql(u8, option.name, "--export-asciidoc")) {
            export_asciidoc_path = optionValue(args, &arg_i, option.name, option.inline_value, "a file path");
        } else if (std.mem.eql(u8, option.name, "--export-orgmode")) {
            export_orgmode_path = optionValue(args, &arg_i, option.name, option.inline_value, "a file path");
        } else if (std.mem.eql(u8, option.name, "--setup")) {
            try hook_options.setup.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a command"));
        } else if (std.mem.eql(u8, option.name, "--prepare")) {
            try hook_options.prepare.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a command"));
        } else if (std.mem.eql(u8, option.name, "--conclude")) {
            try hook_options.conclude.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a command"));
        } else if (std.mem.eql(u8, option.name, "--cleanup")) {
            try hook_options.cleanup.append(arena, optionValue(args, &arg_i, option.name, option.inline_value, "a command"));
        } else if (std.mem.eql(u8, option.name, "--debug-mode")) {
            // Hidden: deterministic mock backend used by the integration tests.
            debug_mode = true;
        } else if (std.mem.eql(u8, option.name, "--list-darwin-events")) {
            switch (native_os) {
                .macos => {
                    @import("darwin.zig").listAvailableEvents(arena);
                    return std.process.cleanExit(io);
                },
                else => {
                    std.debug.print("unavailable option: this option requires macOS host", .{});
                    std.process.exit(1);
                },
            }
        } else {
            std.debug.print("unrecognized argument: '{s}'\n{s}", .{ arg, usage_text });
            std.process.exit(1);
        }
    }

    // Resolve the run-count options.
    if (runs) |count| {
        if (min_runs != null or max_runs != null) {
            std.debug.print("--runs cannot be combined with --min-runs or --max-runs\n", .{});
            std.process.exit(1);
        }
        if (count == 0) {
            std.debug.print("--runs must be at least 1\n", .{});
            std.process.exit(1);
        }
    }
    if (runs != null and duration_set) {
        std.debug.print("--runs cannot be combined with --duration\n", .{});
        std.process.exit(1);
    }
    const min_samples: u64 = min_runs orelse 3;
    const run_capacity: u64 = runs orelse max_runs orelse MAX_SAMPLES;
    if (runs == null and (min_samples == 0 or run_capacity == 0 or min_samples > run_capacity)) {
        std.debug.print("invalid run bounds: --min-runs {d}, --max-runs {d}\n", .{ min_samples, run_capacity });
        std.process.exit(1);
    }

    // Resolve parameter sweeps: expand {name} placeholders into one command
    // per parameter combination (combination outer, command inner).
    if (parameter_step_text) |text| {
        var has_scan = false;
        for (parameters.items) |parameter| {
            switch (parameter) {
                .scan => has_scan = true,
                .list => {},
            }
        }
        if (!has_scan) {
            std.debug.print("-D/--parameter-step-size requires -P/--parameter-scan\n", .{});
            std.process.exit(1);
        }
        if (!(parameter_step > 0) or !std.math.isFinite(parameter_step)) {
            std.debug.print("invalid parameter step size '{s}'\n", .{text});
            std.process.exit(1);
        }
        for (parameters.items) |*parameter| switch (parameter.*) {
            .scan => |*scan| scan.decimals = @max(scan.decimals, param.decimalPlaces(text)),
            .list => {},
        };
    }
    for (parameters.items, 0..) |parameter, i| {
        for (parameters.items[i + 1 ..]) |other| {
            if (std.mem.eql(u8, parameter.name(), other.name())) {
                std.debug.print("duplicate parameter name: '{s}'\n", .{parameter.name()});
                std.process.exit(1);
            }
        }
    }

    hook_options.validate(command_templates.items.len) catch {
        std.debug.print("each hook must be given once or once per command\n", .{});
        std.process.exit(1);
    };

    applyCommandNames(command_templates.items, command_names.items) catch {
        std.debug.print("--command-name must be given once or once per command ({d} names for {d} commands)\n", .{
            command_names.items.len,
            command_templates.items.len,
        });
        std.process.exit(1);
    };

    const combination_list = param.combinations(arena, parameters.items, parameter_step) catch |err| switch (err) {
        error.TooManyCombinations => {
            std.debug.print("too many parameter combinations (limit {d})\n", .{param.max_combinations});
            std.process.exit(1);
        },
        else => return err,
    };
    for (combination_list) |combination| {
        for (command_templates.items, 0..) |template, template_index| {
            const raw_cmd = try param.substitute(arena, template.raw, combination);
            var cmd_argv: std.ArrayList([]const u8) = .empty;
            parseCmd(arena, &cmd_argv, raw_cmd) catch |err| {
                std.debug.print("invalid command '{s}': {s}\n", .{ raw_cmd, @errorName(err) });
                std.process.exit(1);
            };
            if (cmd_argv.items.len == 0) {
                std.debug.print("empty command: '{s}'\n", .{raw_cmd});
                std.process.exit(1);
            }
            try commands.append(arena, .{
                .raw_cmd = raw_cmd,
                .name = if (template.name) |base| try param.label(arena, base, combination) else null,
                .parameters = combination,
                .hooks = .{
                    .setup = try resolveHook(arena, hook_options.setup.items, template_index, combination),
                    .prepare = try resolveHook(arena, hook_options.prepare.items, template_index, combination),
                    .conclude = try resolveHook(arena, hook_options.conclude.items, template_index, combination),
                    .cleanup = try resolveHook(arena, hook_options.cleanup.items, template_index, combination),
                },
                .argv = try cmd_argv.toOwnedSlice(arena),
                .measurements = undefined,
                .sample_count = undefined,
            });
        }
    }

    // Resolve the output/input policies and the environment overrides.
    if (show_output and output_value != null) {
        std.debug.print("--show-output cannot be combined with --output\n", .{});
        std.process.exit(1);
    }
    var child_environ: ?std.process.Environ.Map = null;
    if (env_assignments.items.len != 0) {
        child_environ = environWithOverrides(arena, environ_map, env_assignments.items) catch |err| switch (err) {
            error.InvalidAssignment => {
                std.debug.print("--env expects NAME=VALUE\n", .{});
                std.process.exit(1);
            },
            else => return err,
        };
    }
    const run_options = RunOptions{
        .output = if (show_output)
            .inherit
        else if (output_value) |value|
            outputPolicy(value)
        else
            .ignore,
        .input = if (input_value) |value| inputPolicy(value) else .inherit,
        .inherit_stderr = show_output,
        .environ_map = if (child_environ) |*map| map else null,
    };

    // Validate the redirection targets up front for a clear message instead
    // of an error trace from the first run.
    switch (run_options.output) {
        .file => |path| {
            const file = std.Io.Dir.cwd().createFile(io, path, .{}) catch |err| {
                std.debug.print("unable to write output file '{s}': {t}\n", .{ path, err });
                std.process.exit(1);
            };
            file.close(io);
        },
        else => {},
    }
    switch (run_options.input) {
        .file => |path| {
            const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| {
                std.debug.print("unable to read input file '{s}': {t}\n", .{ path, err });
                std.process.exit(1);
            };
            file.close(io);
        },
        else => {},
    }

    if (commands.items.len == 0) {
        try stdout_w.writeAll(usage_text);
        try stdout_w.flush();
        std.process.exit(1);
    }

    if (style != null and color_set) {
        std.debug.print("--style cannot be combined with --color\n", .{});
        std.process.exit(1);
    }
    const style_options = if (style) |mode| styleOptions(mode) else StyleOptions{ .color = color };

    var bar = try progress.ProgressBar.init(arena, io, .stdout());

    const terminal: std.Io.Terminal = .{
        .writer = stdout_w,
        .mode = switch (style_options.color) {
            .auto => try .detect(
                io,
                .stdout(),
                if (environ_map.get("NO_COLOR")) |value| value.len != 0 else false,
                if (environ_map.get("CLICOLOR_FORCE")) |value| value.len != 0 else false,
            ),
            .never => .no_color,
            .ansi => .escape_codes,
        },
    };
    // Whether the progress bar is drawn; --style can decouple it from colour.
    const interactive = style_options.interactive orelse (terminal.mode != .no_color);
    // The full table is ~146 columns wide; use the compact layout on narrow
    // terminals (piped output keeps the full one).
    const compact = (try std.Io.File.stdout().isTty(io)) and progress.getScreenWidth(io, .stdout()) < 146;

    var backend: Backend = try .init(debug_mode, gpa, io, environ_map);
    defer backend.deinit();

    const capacity = std.math.cast(usize, run_capacity) orelse {
        std.debug.print("too many runs: {d}\n", .{run_capacity});
        std.process.exit(1);
    };
    // One sample buffer and progress state per command, so runs of different
    // commands can be interleaved.
    const raw_samples = try arena.alloc([]Sample, commands.items.len);
    for (raw_samples) |*buffer| buffer.* = try arena.alloc(Sample, capacity);
    const states = try arena.alloc(CommandState, commands.items.len);
    for (states) |*state| state.* = .{};

    var setup_done: usize = 0;
    for (commands.items) |*command| {
        try runHook(io, command.hooks.setup, "setup");
        setup_done += 1;
    }
    // The deferred cleanup is the best-effort path for errors; the explicit
    // one below (or in abortRun) covers the rest.
    var cleanup_pending = true;
    defer {
        if (cleanup_pending) {
            for (commands.items[0..setup_done]) |command| runHook(io, command.hooks.cleanup, "cleanup") catch {};
        }
    }

    // Warmup runs are measured but discarded; they only warm caches.
    if (warmup_runs > 0) {
        while (true) {
            var ran_any = false;
            for (commands.items, states) |*command, *state| {
                if (state.warmup_done >= warmup_runs) continue;
                ran_any = true;

                if (interactive) {
                    bar.estimate = warmup_runs;
                    bar.current = state.warmup_done;
                    try bar.render(io);
                }

                try runHook(io, command.hooks.prepare, "prepare");
                var stderr_buffer: [4096]u8 = undefined;
                var w = std.Io.Writer.fixed(&stderr_buffer);
                var discarded: ?usize = null;
                const term = try measureOrExit(io, arena, &backend, command, &w, &discarded, run_options, &environ_map);
                try runHook(io, command.hooks.conclude, "conclude");

                switch (term) {
                    .exited => |code| {
                        if (code != 0 and !failure_policy.shouldIgnore(code)) {
                            if (interactive) bar.clear(io) catch {};
                            std.debug.print("\nerror: Warmup command '{s}' failed with exit code {d}:\n{s}", .{
                                command.raw_cmd,
                                code,
                                w.buffered(),
                            });
                            abortRun(io, commands.items[0..setup_done], &backend);
                        }
                    },
                    else => {
                        std.debug.print("error: Warmup command '{s}' terminated unexpectedly\n", .{command.raw_cmd});
                        abortRun(io, commands.items[0..setup_done], &backend);
                    },
                }

                state.warmup_done += 1;
            }
            if (!ran_any) break;
        }
        if (interactive) {
            try bar.clear(io);
            bar.current = 0;
            bar.estimate = 1;
        }
    }

    // Alternate one run per unfinished command so drift (thermal, load)
    // affects all of them equally. Each command stops on its own criterion,
    // using the wall time it actually spent.
    var remaining: usize = commands.items.len;
    while (remaining > 0) {
        for (commands.items, states, 0..) |*command, *state, index| {
            if (state.finished) continue;
            if (!needsMoreSamples(runs, state.sample_index, min_samples, capacity, state.elapsed_ns, max_nano_seconds)) {
                state.finished = true;
                remaining -= 1;
                continue;
            }

            if (interactive) try renderProgress(io, &bar, states, runs, min_samples, run_capacity, max_nano_seconds);

            try runHook(io, command.hooks.prepare, "prepare");
            var stderr_buffer: [4096]u8 = undefined;
            var w = std.Io.Writer.fixed(&stderr_buffer);
            var discarded: ?usize = null;
            const term = try measureOrExit(io, arena, &backend, command, &w, &discarded, run_options, &environ_map);
            try runHook(io, command.hooks.conclude, "conclude");

            switch (term) {
                .exited => |code| {
                    if (code != 0 and failure_policy.shouldIgnore(code)) command.failed_runs += 1;
                    if (code != 0 and !failure_policy.shouldIgnore(code)) {
                        if (interactive) bar.clear(io) catch {};
                        std.debug.print("\nerror: Benchmark {d} command '{s}' failed with exit code {d}:\n", .{
                            index + 1,
                            command.raw_cmd,
                            code,
                        });
                        if (discarded) |_| {
                            std.debug.print(
                                \\────────────── truncated stderr ──────────────
                                \\{s}
                                \\──────────────────────────────────────────────
                                \\
                            ,
                                .{w.buffered()},
                            );
                        } else {
                            std.debug.print(
                                \\─────────────────── stderr ───────────────────
                                \\{s}
                                \\──────────────────────────────────────────────
                                \\
                            ,
                                .{w.buffered()},
                            );
                        }
                        abortRun(io, commands.items[0..setup_done], &backend);
                    }
                },
                else => {
                    std.debug.print("error: terminated unexpectedly\n", .{});
                    abortRun(io, commands.items[0..setup_done], &backend);
                },
            }

            const sample = backend.sample();
            raw_samples[index][state.sample_index] = sample;
            state.sample_index += 1;
            state.elapsed_ns += sample.wall_time;
            state.availability = backend.availability();
        }
    }

    if (interactive) {
        try bar.clear(io);
        bar.current = 0;
        bar.estimate = 1;
    }

    cleanup_pending = false;
    for (commands.items[0..setup_done]) |command| try runHook(io, command.hooks.cleanup, "cleanup");

    // Report every command in order; the first one is the delta reference.
    for (commands.items, states, 1..) |*command, state, command_n| {
        const all_samples = raw_samples[command_n - 1][0..state.sample_index];

        command.availability = state.availability;

        // Keep the raw samples in run order for the export and warnings:
        // compute() sorts the sample buffer in place.
        command.samples = try arena.dupe(Sample, all_samples);

        inline for (structFieldNames(Sample)) |field_name| {
            @field(command.measurements, field_name) = Measurement.compute(all_samples, field_name, unitFor(field_name));
        }
        command.sample_count = all_samples.len;

        if (!style_options.quiet) {
            try terminal.setColor(.bold);
            try stdout_w.print("Benchmark {d}", .{command_n});
            try terminal.setColor(.dim);
            try stdout_w.print(" ({d} runs)", .{command.sample_count});
            try terminal.setColor(.reset);
            try stdout_w.writeAll(":");
            if (command.name) |name| {
                try stdout_w.print(" {s}", .{name});
            } else {
                for (command.argv) |arg| try stdout_w.print(" {s}", .{arg});
            }
            try stdout_w.writeAll("\n");

            try terminal.setColor(.bold);
            try stdout_w.writeAll("  measurement");
            var header_position: usize = "  measurement".len;
            try padTo(stdout_w, report_layout.name, header_position);
            header_position = report_layout.name;
            try terminal.setColor(.bright_green);
            try stdout_w.writeAll("mean");
            try terminal.setColor(.bold);
            try stdout_w.writeAll(" ± ");
            try terminal.setColor(.green);
            try stdout_w.writeAll("σ");
            header_position += "mean ± σ".len - 2; // ± and σ are 2 bytes but one column
            try terminal.setColor(.reset);

            if (!compact) {
                try terminal.setColor(.bold);
                try padTo(stdout_w, report_layout.min, header_position);
                header_position = report_layout.min;
                try terminal.setColor(.cyan);
                try stdout_w.writeAll("min");
                try terminal.setColor(.bold);
                try stdout_w.writeAll(" … ");
                try terminal.setColor(.magenta);
                try stdout_w.writeAll("max");
                header_position += "min … max".len - 2; // … is 3 bytes but one column
                try terminal.setColor(.reset);

                try terminal.setColor(.bold);
                try padTo(stdout_w, report_layout.outliers, header_position);
                header_position = report_layout.outliers;
                try terminal.setColor(.bright_yellow);
                try stdout_w.writeAll("outliers");
                header_position += "outliers".len;
                try terminal.setColor(.reset);
            }

            if (commands.items.len >= 2) {
                try terminal.setColor(.bold);
                try padTo(stdout_w, if (compact) report_layout.compact_delta else report_layout.delta, header_position);
                try stdout_w.writeAll("delta");
                try terminal.setColor(.reset);
            }

            try stdout_w.writeAll("\n");

            inline for (structFieldNames(Command.Measurements)) |field_name| {
                if (command.availability.canReport(field_name)) {
                    const measurement = @field(command.measurements, field_name);
                    const first_measurement = if (command_n == 1)
                        null
                    else
                        @field(commands.items[0].measurements, field_name);
                    try printMeasurement(terminal, measurement, field_name, first_measurement, commands.items.len, compact);
                }
            }

            try stdout_w.flush(); // 💩
        }

        try printWarnings(arena, command.*);

        if (export_json_path) |path| {
            json_export.writeJsonFile(io, arena, path, commands.items[0..command_n]) catch |err|
                exportFailed(&backend, path, err);
        }
        if (export_csv_path) |path| {
            json_export.writeCsvFile(io, arena, path, commands.items[0..command_n]) catch |err|
                exportFailed(&backend, path, err);
        }
        if (export_markdown_path) |path| {
            json_export.writeMarkdownFile(io, arena, path, commands.items[0..command_n]) catch |err|
                exportFailed(&backend, path, err);
        }
        if (export_asciidoc_path) |path| {
            json_export.writeAsciidocFile(io, arena, path, commands.items[0..command_n]) catch |err|
                exportFailed(&backend, path, err);
        }
        if (export_orgmode_path) |path| {
            json_export.writeOrgmodeFile(io, arena, path, commands.items[0..command_n]) catch |err|
                exportFailed(&backend, path, err);
        }
    }

    try stdout_w.flush(); // 💩
}

/// Splits `cmd` into arguments on whitespace, honouring single and double
/// quotes (removed from the result) and backslash escapes outside single
/// quotes. Adjacent segments concatenate, like a shell without expansions.
fn parseCmd(arena: std.mem.Allocator, list: *std.ArrayList([]const u8), cmd: []const u8) !void {
    const Quote = enum { none, single, double };

    var token: std.ArrayList(u8) = .empty;
    defer token.deinit(arena);
    var quote: Quote = .none;
    var token_started = false;

    var i: usize = 0;
    while (i < cmd.len) : (i += 1) {
        const c = cmd[i];
        switch (quote) {
            .single => {
                if (c == '\'') quote = .none else try token.append(arena, c);
            },
            .double => {
                if (c == '"') {
                    quote = .none;
                } else if (c == '\\' and i + 1 < cmd.len and (cmd[i + 1] == '"' or cmd[i + 1] == '\\')) {
                    i += 1;
                    try token.append(arena, cmd[i]);
                } else {
                    try token.append(arena, c);
                }
            },
            .none => switch (c) {
                ' ', '\t' => if (token_started) {
                    try list.append(arena, try token.toOwnedSlice(arena));
                    token_started = false;
                },
                '\'' => {
                    quote = .single;
                    token_started = true;
                },
                '"' => {
                    quote = .double;
                    token_started = true;
                },
                '\\' => {
                    if (i + 1 < cmd.len) i += 1;
                    try token.append(arena, cmd[i]);
                    token_started = true;
                },
                else => {
                    try token.append(arena, c);
                    token_started = true;
                },
            },
        }
    }
    if (quote != .none) return error.UnterminatedQuote;
    if (token_started) try list.append(arena, try token.toOwnedSlice(arena));
}

const Option = struct {
    name: []const u8,
    inline_value: ?[]const u8,
};

/// Splits `arg` into an option name and an optional inline `=value`.
fn splitOption(arg: []const u8) Option {
    if (std.mem.indexOfScalar(u8, arg, '=')) |equals| {
        return .{ .name = arg[0..equals], .inline_value = arg[equals + 1 ..] };
    }
    return .{ .name = arg, .inline_value = null };
}

/// Returns the value of option `arg`: the inline `=value` if present,
/// otherwise the next CLI argument. Exits with a usage error if missing.
fn optionValue(
    args: []const []const u8,
    arg_i: *usize,
    arg: []const u8,
    inline_value: ?[]const u8,
    what: []const u8,
) []const u8 {
    if (inline_value) |value| return value;
    arg_i.* += 1;
    if (arg_i.* >= args.len) {
        std.debug.print("'{s}' requires {s}.\n{s}", .{ arg, what, usage_text });
        std.process.exit(1);
    }
    return args[arg_i.*];
}

test "firstValueModifiedZScore flags a deviating first run" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    // Too few samples to judge.
    try std.testing.expectEqual(@as(f64, 0), try firstValueModifiedZScore(arena, &.{ 100, 1 }));
    // Close to the median: not an outlier.
    try std.testing.expectEqual(@as(f64, 2), try firstValueModifiedZScore(arena, &.{ 1, 2, 3, 4, 5 }));
    // Cold start against a tight distribution (MAD 0): flagged.
    try std.testing.expect(std.math.isInf(try firstValueModifiedZScore(arena, &.{ 100, 1, 1, 1, 1 })));
    // Uniform first run with MAD 0: nothing to flag.
    try std.testing.expectEqual(@as(f64, 0), try firstValueModifiedZScore(arena, &.{ 1, 1, 1, 1 }));
    // Clearly far away with a non-zero MAD.
    try std.testing.expect(try firstValueModifiedZScore(arena, &.{ 5.0, 1.0, 1.01, 0.99, 1.0 }) > outlier_z_threshold);
}

test "applyCommandNames accepts one name for all or one per command" {
    var templates = [_]CommandTemplate{ .{ .raw = "a" }, .{ .raw = "b" } };
    try applyCommandNames(&templates, &.{});
    try std.testing.expectEqual(@as(?[]const u8, null), templates[0].name);

    try applyCommandNames(&templates, &.{"all"});
    try std.testing.expectEqualStrings("all", templates[0].name.?);
    try std.testing.expectEqualStrings("all", templates[1].name.?);

    try applyCommandNames(&templates, &.{ "first", "second" });
    try std.testing.expectEqualStrings("first", templates[0].name.?);
    try std.testing.expectEqualStrings("second", templates[1].name.?);

    try std.testing.expectError(error.CommandNameCountMismatch, applyCommandNames(&templates, &.{ "one", "two", "three" }));
}

test "FailurePolicy ignores all or selected exit codes" {
    const none: FailurePolicy = .{};
    try std.testing.expect(!none.shouldIgnore(1));

    const all: FailurePolicy = .{ .ignore_all = true };
    try std.testing.expect(all.shouldIgnore(1));
    try std.testing.expect(all.shouldIgnore(255));

    var selected: FailurePolicy = .{};
    try selected.addCodes("1, 3,255");
    try std.testing.expect(selected.shouldIgnore(1));
    try std.testing.expect(!selected.shouldIgnore(2));
    try std.testing.expect(selected.shouldIgnore(3));
    try std.testing.expect(selected.shouldIgnore(255));
    try std.testing.expectError(error.InvalidCharacter, selected.addCodes("x"));
}

test "splitOption separates an inline value" {
    const duration = splitOption("-d=200");
    try std.testing.expectEqualStrings("-d", duration.name);
    try std.testing.expectEqualStrings("200", duration.inline_value.?);

    const bare = splitOption("--color");
    try std.testing.expectEqualStrings("--color", bare.name);
    try std.testing.expectEqual(@as(?[]const u8, null), bare.inline_value);

    const with_equals_in_value = splitOption("--export-json=a=b.json");
    try std.testing.expectEqualStrings("--export-json", with_equals_in_value.name);
    try std.testing.expectEqualStrings("a=b.json", with_equals_in_value.inline_value.?);
}

/// Hooks run through the platform shell (unlike benchmarked commands) so they
/// can use redirections and chaining, e.g.
/// 'sync; echo 3 > /proc/sys/vm/drop_caches'.
fn hookArgv(hook: []const u8) [3][]const u8 {
    return if (builtin.os.tag == .windows)
        .{ "cmd.exe", "/C", hook }
    else
        .{ "sh", "-c", hook };
}

/// Runs `hook` (if any) through the shell. A failure is reported as
/// `error.HookFailed` after printing which hook failed.
fn runHook(io: std.Io, hook: ?[]const u8, kind: []const u8) !void {
    const hook_command = hook orelse return;
    const argv = hookArgv(hook_command);
    var child = try std.process.spawn(io, .{
        .argv = &argv,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
    switch (try child.wait(io)) {
        .exited => |code| if (code != 0) {
            std.debug.print("error: {s} command failed with exit code {d}: {s}\n", .{ kind, code, hook_command });
            return error.HookFailed;
        },
        else => {
            std.debug.print("error: {s} command terminated unexpectedly: {s}\n", .{ kind, hook_command });
            return error.HookFailed;
        },
    }
}

/// Runs the cleanup hook (best effort) and exits. `std.process.exit` skips
/// defers, so cleanup must happen here on failure paths.
/// Reports a failed export and exits. The cleanup hooks already ran.
fn exportFailed(backend: *Backend, path: []const u8, err: anyerror) noreturn {
    std.debug.print("error: unable to write export to '{s}': {t}\n", .{ path, err });
    backend.deinit();
    std.process.exit(1);
}

/// Runs every command's cleanup hook (best effort) and exits.
/// `std.process.exit` skips defers, so it must happen here on failure paths.
fn abortRun(io: std.Io, commands: []const Command, backend: *Backend) noreturn {
    for (commands) |command| {
        runHook(io, command.hooks.cleanup, "cleanup") catch {};
    }
    backend.deinit();
    std.process.exit(1);
}

/// Parses a decimal number for option `arg`, exiting with a message on failure.
fn parseFloat(arg: []const u8, value: []const u8) f64 {
    return std.fmt.parseFloat(f64, value) catch |err| {
        std.debug.print("unable to parse {s} argument '{s}': {s}\n", .{ arg, value, @errorName(err) });
        std.process.exit(1);
    };
}

/// Parses a decimal count for option `arg`, exiting with a message on failure.
fn parseCount(arg: []const u8, value: []const u8) u64 {
    return std.fmt.parseInt(u64, value, 10) catch |err| {
        std.debug.print("unable to parse {s} argument '{s}': {s}\n", .{ arg, value, @errorName(err) });
        std.process.exit(1);
    };
}

/// Whether another sample is needed. In `--runs` mode exactly that many
/// samples are taken; otherwise sampling stops after `min_runs` once `max_ns`
/// has elapsed, and never exceeds `capacity`.
fn needsMoreSamples(runs: ?u64, done: usize, min_runs: u64, capacity: usize, elapsed_ns: u64, max_ns: u64) bool {
    if (done >= capacity) return false;
    if (runs != null) return true;
    return done < min_runs or elapsed_ns < max_ns;
}

/// Estimated total runs of `state`, mirroring the per-command logic.
fn estimateRuns(state: CommandState, runs: ?u64, min_samples: u64, run_capacity: u64, max_nano_seconds: u64) u64 {
    if (state.finished) return @intCast(state.sample_index);
    if (runs) |count| return count;
    const current: u64 = @intCast(state.sample_index);
    if (current == 0) return min_samples;
    const ns_per_sample = state.elapsed_ns / current;
    if (ns_per_sample == 0) return run_capacity;
    const estimate = std.math.divCeil(u64, max_nano_seconds, ns_per_sample) catch run_capacity;
    return @min(run_capacity, @max(current, estimate, min_samples));
}

/// Updates the bar with the overall progress of all commands.
fn renderProgress(
    io: std.Io,
    bar: *progress.ProgressBar,
    states: []const CommandState,
    runs: ?u64,
    min_samples: u64,
    run_capacity: u64,
    max_nano_seconds: u64,
) !void {
    var current: u64 = 0;
    var estimate: u64 = 0;
    for (states) |state| {
        current += state.sample_index;
        estimate += estimateRuns(state, runs, min_samples, run_capacity, max_nano_seconds);
    }
    bar.current = current;
    bar.estimate = @max(estimate, current, 1);
    try bar.render(io);
}

test "estimateRuns follows runs, duration and capacity" {
    var state: CommandState = .{};
    // Exact runs win.
    try std.testing.expectEqual(@as(u64, 10), estimateRuns(state, 10, 3, 100, 1000));
    // No samples yet: the minimum.
    try std.testing.expectEqual(@as(u64, 3), estimateRuns(state, null, 3, 100, 1000));
    // 200 ns per sample: 5 samples for 1000 ns.
    state.sample_index = 2;
    state.elapsed_ns = 400;
    try std.testing.expectEqual(@as(u64, 5), estimateRuns(state, null, 3, 100, 1000));
    // A finished command estimates exactly what it ran.
    state.finished = true;
    try std.testing.expectEqual(@as(u64, 2), estimateRuns(state, null, 3, 100, 1000));
}

test "needsMoreSamples honours runs, duration and bounds" {
    // Exact run count.
    try std.testing.expect(needsMoreSamples(5, 0, 3, 5, 0, 1000));
    try std.testing.expect(needsMoreSamples(5, 4, 3, 5, 0, 1000));
    try std.testing.expect(!needsMoreSamples(5, 5, 3, 5, 0, 1000));
    // Duration mode takes at least min_runs.
    try std.testing.expect(needsMoreSamples(null, 2, 3, 100, 0, 1000));
    try std.testing.expect(needsMoreSamples(null, 3, 3, 100, 999, 1000));
    try std.testing.expect(!needsMoreSamples(null, 3, 3, 100, 1000, 1000));
    // Duration mode is capped by capacity.
    try std.testing.expect(!needsMoreSamples(null, 99, 3, 100, 1000, 1000));
    try std.testing.expect(!needsMoreSamples(null, 100, 3, 100, 0, 1000));
}

pub const Measurement = struct {
    q1: u64,
    median: u64,
    q3: u64,
    min: u64,
    max: u64,
    mean: f64,
    std_dev: f64,
    outlier_count: u64,
    sample_count: u64,
    unit: Unit,

    pub const Unit = enum {
        nanoseconds,
        bytes,
        count,
    };

    fn compute(samples: []Sample, comptime field: []const u8, unit: Unit) Measurement {
        std.mem.sort(Sample, samples, {}, Sample.lessThanContext(field).lessThan);
        // Compute stats
        var total: u64 = 0;
        var min: u64 = std.math.maxInt(u64);
        var max: u64 = 0;
        for (samples) |s| {
            const v = @field(s, field);
            total += v;
            if (v < min) min = v;
            if (v > max) max = v;
        }
        const mean = @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(samples.len));
        var std_dev: f64 = 0;
        for (samples) |s| {
            const v = @field(s, field);
            const delta: f64 = @as(f64, @floatFromInt(v)) - mean;
            std_dev += delta * delta;
        }
        if (samples.len > 1) {
            std_dev /= @floatFromInt(samples.len - 1);
            std_dev = @sqrt(std_dev);
        }

        // Outliers by modified Z-score (Iglewicz-Hoaglin): a value is an
        // outlier when 0.6745 * |x - median| / MAD > 3.5. A zero MAD flags
        // every value that differs from the median.
        const pivot = samples.len / 2;
        const center = @field(samples[pivot], field);
        const mad: f64 = @floatFromInt(kthDeviation(samples, field, pivot, samples.len / 2));
        const threshold = 3.5 / 0.6745 * mad;
        var outlier_count: u64 = 0;
        for (samples) |s| {
            const v = @field(s, field);
            const deviation: f64 = @floatFromInt(if (v > center) v - center else center - v);
            if (deviation > threshold) outlier_count += 1;
        }

        return .{
            .q1 = rounded(percentile(samples, field, 0.25)),
            .median = rounded(percentile(samples, field, 0.5)),
            .q3 = rounded(percentile(samples, field, 0.75)),
            .mean = mean,
            .min = min,
            .max = max,
            .std_dev = std_dev,
            .outlier_count = outlier_count,
            .sample_count = samples.len,
            .unit = unit,
        };
    }

    /// Linear-interpolated percentile of the sorted samples (p in [0, 1]).
    fn percentile(sorted: []const Sample, comptime field: []const u8, p: f64) f64 {
        const rank = p * @as(f64, @floatFromInt(sorted.len - 1));
        const lower: usize = @intFromFloat(@floor(rank));
        const upper = @min(lower + 1, sorted.len - 1);
        const fraction = rank - @as(f64, @floatFromInt(lower));
        const low: f64 = @floatFromInt(@field(sorted[lower], field));
        const high: f64 = @floatFromInt(@field(sorted[upper], field));
        return low + (high - low) * fraction;
    }

    fn rounded(value: f64) u64 {
        return @intFromFloat(@round(value));
    }

    /// k-th smallest (0-based) absolute deviation from `sorted[pivot]`, found
    /// by merging the two sorted runs around the pivot without extra memory.
    fn kthDeviation(sorted: []const Sample, comptime field: []const u8, pivot: usize, k: usize) u64 {
        const center = @field(sorted[pivot], field);
        var left: ?usize = pivot;
        var right: usize = pivot + 1;
        var count: usize = 0;
        while (true) {
            const a: u64 = if (left) |l| center - @field(sorted[l], field) else std.math.maxInt(u64);
            const b: u64 = if (right < sorted.len) @field(sorted[right], field) - center else std.math.maxInt(u64);
            if (count == k) return @min(a, b);
            count += 1;
            if (a <= b) {
                if (left) |l| left = if (l == 0) null else l - 1;
            } else {
                right += 1;
            }
        }
    }
};

/// Columns of the report table. The header and the rows align to them.
const report_layout = struct {
    const name = 21;
    const min = 64;
    const outliers = 112;
    const delta = 130;
    /// Delta column in compact mode (min/max and outliers are omitted).
    const compact_delta = 52;
};

/// Pads the line with spaces up to `column`, assuming `position` bytes were
/// already written.
fn padTo(w: *std.Io.Writer, column: usize, position: usize) !void {
    if (column > position) try w.splatByteAll(' ', column - position);
}

fn printMeasurement(
    terminal: std.Io.Terminal,
    m: Measurement,
    name: []const u8,
    first_m: ?Measurement,
    command_count: usize,
    compact: bool,
) !void {
    const w = terminal.writer;
    try w.print("  {s}", .{name});
    var position: usize = 2 + name.len;

    var buf: [200]u8 = undefined;
    var fbs = std.Io.Writer.fixed(&buf);

    const color_enabled = terminal.mode != .no_color;

    try padTo(w, report_layout.name, position);
    position = report_layout.name;

    try terminal.setColor(.bright_green);
    position += try printUnit(w, m.mean, m.unit, m.std_dev, color_enabled);
    try terminal.setColor(.reset);
    try w.writeAll(" ± ");
    position += " ± ".len;
    try terminal.setColor(.green);
    position += try printUnit(w, m.std_dev, m.unit, 0, color_enabled);
    try terminal.setColor(.reset);

    if (!compact) {
        try padTo(w, report_layout.min, position);
        position = report_layout.min;

        try terminal.setColor(.cyan);
        position += try printUnit(w, @floatFromInt(m.min), m.unit, m.std_dev, color_enabled);
        try terminal.setColor(.reset);
        try w.writeAll(" … ");
        position += 3; // ' … ' is 5 bytes but 3 columns
        try terminal.setColor(.magenta);
        position += try printUnit(w, @floatFromInt(m.max), m.unit, m.std_dev, color_enabled);
        try terminal.setColor(.reset);

        try padTo(w, report_layout.outliers, position);
        position = report_layout.outliers;

        const outlier_percent = @as(f64, @floatFromInt(m.outlier_count)) / @as(f64, @floatFromInt(m.sample_count)) * 100;
        if (outlier_percent >= 10)
            try terminal.setColor(.yellow)
        else
            try terminal.setColor(.dim);
        try fbs.print("{d: >4.0} ({d: >2.0}%)", .{ m.outlier_count, outlier_percent });
        try w.writeAll(fbs.buffered());
        position += fbs.end;
        fbs.end = 0;
        try terminal.setColor(.reset);
    }

    // ratio
    if (command_count > 1) {
        try padTo(w, if (compact) report_layout.compact_delta else report_layout.delta, position);
        if (first_m) |f| {
            if (f.mean == 0) {
                try terminal.setColor(.dim);
                try w.writeAll("N/A");
            } else {
                const half = blk: {
                    const z = getStatScore95(m.sample_count + f.sample_count - 2);
                    const n1: f64 = @floatFromInt(m.sample_count);
                    const n2: f64 = @floatFromInt(f.sample_count);
                    const normer = std.math.sqrt(1.0 / n1 + 1.0 / n2);
                    const numer1 = (n1 - 1) * (m.std_dev * m.std_dev);
                    const numer2 = (n2 - 1) * (f.std_dev * f.std_dev);
                    const df = n1 + n2 - 2;
                    const sp = std.math.sqrt((numer1 + numer2) / df);
                    break :blk (z * sp * normer) * 100 / f.mean;
                };
                const diff_mean_percent = (m.mean - f.mean) * 100 / f.mean;
                // significant only if full interval is beyond abs 1% with the same sign
                const is_sig = blk: {
                    if (diff_mean_percent >= 1 and (diff_mean_percent - half) >= 1) {
                        break :blk true;
                    } else if (diff_mean_percent <= -1 and (diff_mean_percent + half) <= -1) {
                        break :blk true;
                    } else {
                        break :blk false;
                    }
                };
                if (m.mean > f.mean) {
                    if (is_sig) {
                        try w.writeAll("💩");
                        try terminal.setColor(.bright_red);
                    } else {
                        try terminal.setColor(.dim);
                        try w.writeAll("  ");
                    }
                    try w.writeAll("+");
                } else {
                    if (is_sig) {
                        try terminal.setColor(.bright_yellow);
                        try w.writeAll("⚡");
                        try terminal.setColor(.bright_green);
                    } else {
                        try terminal.setColor(.dim);
                        try w.writeAll("  ");
                    }
                    try w.writeAll("-");
                }
                try fbs.print("{d: >5.1}% ± {d: >4.1}%", .{ @abs(diff_mean_percent), half });
                try w.writeAll(fbs.buffered());
                fbs.end = 0;
            }
        } else {
            try terminal.setColor(.dim);
            try w.writeAll("0%");
        }
    }

    try terminal.setColor(.reset);
    try w.writeAll("\n");
}

fn printNum3SigFigs(w: anytype, num: f64) !void {
    if (num >= 1000 or @round(num) == num) {
        try w.print("{d: >4.0}", .{num});
        // TODO Do we need special handling here since it overruns 3 sig figs?
    } else if (num >= 100) {
        try w.print("{d: >4.0}", .{num});
    } else if (num >= 10) {
        try w.print("{d: >3.1}", .{num});
    } else {
        try w.print("{d: >3.2}", .{num});
    }
}

/// Writes `x` with its unit and returns the number of visible bytes written
/// (colour escapes are not counted).
fn printUnit(w: anytype, x: f64, unit: Measurement.Unit, std_dev: f64, color_enabled: bool) !usize {
    _ = std_dev; // TODO something useful with this
    const num = x;
    var val: f64 = 0;
    const color: []const u8 = progress.EscapeCodes.dim ++ progress.EscapeCodes.white;
    var ustr: []const u8 = "  ";
    if (num >= 1000_000_000_000) {
        val = num / 1000_000_000_000;
        ustr = switch (unit) {
            .count => "T ",
            .nanoseconds => "ks",
            .bytes => "TB",
        };
    } else if (num >= 1000_000_000) {
        val = num / 1000_000_000;
        ustr = switch (unit) {
            .count => "G ",
            .nanoseconds => "s ",
            .bytes => "GB",
        };
    } else if (num >= 1000_000) {
        val = num / 1000_000;
        ustr = switch (unit) {
            .count => "M ",
            .nanoseconds => "ms",
            .bytes => "MB",
        };
    } else if (num >= 1000) {
        val = num / 1000;
        ustr = switch (unit) {
            .count => "K ",
            .nanoseconds => "us",
            .bytes => "KB",
        };
    } else {
        val = num;
        ustr = switch (unit) {
            .count => "  ",
            .nanoseconds => "ns",
            .bytes => "  ",
        };
    }
    var num_buf: [64]u8 = undefined;
    var num_writer = std.Io.Writer.fixed(&num_buf);
    try printNum3SigFigs(&num_writer, val);
    try w.writeAll(num_writer.buffered());

    if (color_enabled) {
        try w.print("{s}{s}{s}", .{ color, ustr, progress.EscapeCodes.reset });
    } else {
        try w.writeAll(ustr);
    }
    return num_writer.end + ustr.len;
}

// Gets either the T or Z score for 95% confidence.
// If no `df` variable is provided, Z score is provided.
pub fn getStatScore95(df: ?u64) f64 {
    if (df) |dff| {
        const dfv: usize = @intCast(dff);
        // A single sample per command leaves no variance estimate.
        if (dfv == 0) return 1.96;
        if (dfv <= 30) return tAt(dfv);
        if (dfv <= 120) {
            // The table is tabulated every 10 degrees of freedom from here:
            // interpolate linearly between the neighbouring entries.
            const lower = @divFloor(dfv, 10) * 10;
            const upper = @min(lower + 10, 120);
            const fraction = @as(f64, @floatFromInt(dfv - lower)) / 10;
            return tAt(lower) + (tAt(upper) - tAt(lower)) * fraction;
        }
    }
    return 1.96;
}

fn tAt(df: usize) f64 {
    if (df <= 30) return t_table95_1to30[df - 1];
    return t_table95_10s_10to120[df / 10 - 1];
}

const t_table95_1to30 = [_]f64{
    12.706,
    4.303,
    3.182,
    2.776,
    2.571,
    2.447,
    2.365,
    2.306,
    2.262,
    2.228,
    2.201,
    2.179,
    2.16,
    2.145,
    2.131,
    2.12,
    2.11,
    2.101,
    2.093,
    2.086,
    2.08,
    2.074,
    2.069,
    2.064,
    2.06,
    2.056,
    2.052,
    2.048,
    2.045,
    2.042,
};

const t_table95_10s_10to120 = [_]f64{
    2.228,
    2.086,
    2.042,
    2.021,
    2.009,
    2,
    1.994,
    1.99,
    1.987,
    1.984,
    1.982,
    1.98,
};

test {
    // Pull in the tests of the imported platform, UI and export modules; Zig
    // only discovers tests from files analyzed by the test root.
    _ = @import("progress.zig");
    _ = @import("export.zig");
    _ = @import("platform.zig");
    _ = @import("portable.zig");
    _ = @import("parameters.zig");
    _ = @import("completions.zig");
    if (comptime native_os == .linux) _ = @import("linux.zig");
    if (comptime native_os == .macos) {
        _ = @import("darwin.zig");
        _ = @import("darwin/kperf.zig");
    }
}

fn testSample(wall_time: u64) Sample {
    return .{
        .wall_time = wall_time,
        .user_time = 0,
        .system_time = 0,
        .cpu_time = 0,
        .cpu_cycles = 0,
        .instructions = 0,
        .cache_references = 0,
        .cache_misses = 0,
        .branch_misses = 0,
        .peak_rss = 0,
    };
}

test "output and input policies parse from the CLI text" {
    try std.testing.expectEqualStrings("ignore", @tagName(outputPolicy("null")));
    try std.testing.expectEqualStrings("inherit", @tagName(outputPolicy("inherit")));
    switch (outputPolicy("/tmp/out.txt")) {
        .file => |path| try std.testing.expectEqualStrings("/tmp/out.txt", path),
        else => return error.TestUnexpectedResult,
    }

    try std.testing.expectEqualStrings("inherit", @tagName(inputPolicy("inherit")));
    try std.testing.expectEqualStrings("ignore", @tagName(inputPolicy("null")));
    switch (inputPolicy("/tmp/in.txt")) {
        .file => |path| try std.testing.expectEqualStrings("/tmp/in.txt", path),
        else => return error.TestUnexpectedResult,
    }
}

test "environWithOverrides merges assignments" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var base = std.process.Environ.Map.init(arena);
    defer base.deinit();
    try base.put("A", "1");
    try base.put("B", "2");

    var merged = try environWithOverrides(arena, base, &.{ "B=3", "C=4" });
    defer merged.deinit();
    try std.testing.expectEqualStrings("1", merged.get("A").?);
    try std.testing.expectEqualStrings("3", merged.get("B").?);
    try std.testing.expectEqualStrings("4", merged.get("C").?);

    try std.testing.expectError(error.InvalidAssignment, environWithOverrides(arena, base, &.{"NOEQUALS"}));
}

test "MockPerf derives deterministic samples and exit codes" {
    var buffer: [16]u8 = undefined;
    var w = std.Io.Writer.fixed(&buffer);
    var discarded: ?usize = null;

    var mock: MockPerf = .{};
    const term = try mock.measure(&.{ "sleep", "0.01" }, &w, &discarded, .{});
    try std.testing.expectEqual(@as(u8, 0), term.exited);
    try std.testing.expectEqual(@as(u64, 10 * std.time.ns_per_ms), mock.sample.wall_time);
    try std.testing.expectEqual(@as(u64, 9 * std.time.ns_per_ms), mock.sample.cpu_time);
    try std.testing.expectEqual(mock.sample.user_time + mock.sample.system_time, mock.sample.cpu_time);

    try std.testing.expectEqual(@as(u8, 3), (try mock.measure(&.{ "exit", "3" }, &w, &discarded, .{})).exited);
}

test "hookArgv keeps the hook as a single shell argument" {
    const hook = "sync; echo 3 > /proc/sys/vm/drop_caches";
    const argv = hookArgv(hook);
    try std.testing.expectEqualStrings(hook, argv[2]);
    if (builtin.os.tag == .windows) {
        try std.testing.expectEqualStrings("cmd.exe", argv[0]);
        try std.testing.expectEqualStrings("/C", argv[1]);
    } else {
        try std.testing.expectEqualStrings("sh", argv[0]);
        try std.testing.expectEqualStrings("-c", argv[1]);
    }
}

test "cpuTimes converts rusage timevals to nanoseconds" {
    const times = cpuTimes(.{
        .utime = .{ .sec = 1, .usec = 500_000 },
        .stime = .{ .sec = 0, .usec = 250_000 },
    });
    try std.testing.expectEqual(@as(u64, 1_500_000_000), times.user);
    try std.testing.expectEqual(@as(u64, 250_000_000), times.system);
    try std.testing.expectEqual(@as(u64, 1_750_000_000), times.total);
}

fn expectArgv(expected: []const []const u8, actual: []const []const u8) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try std.testing.expectEqualStrings(e, a);
}

test "parseCmd splits a command line on spaces" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(arena);

    try parseCmd(arena, &argv, "zig build-exe hello.zig");
    try expectArgv(&.{ "zig", "build-exe", "hello.zig" }, argv.items);

    try parseCmd(arena, &argv, "  a   b  ");
    try expectArgv(&.{ "zig", "build-exe", "hello.zig", "a", "b" }, argv.items);
}

test "parseCmd honours quotes and escapes" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(arena);

    try parseCmd(arena, &argv, "echo \"hello world\" 'a b' c\\ d");
    try expectArgv(&.{ "echo", "hello world", "a b", "c d" }, argv.items);

    argv.clearRetainingCapacity();
    try parseCmd(arena, &argv, "\"\" x\"y\"z");
    try expectArgv(&.{ "", "xyz" }, argv.items);
}

test "parseCmd rejects an unterminated quote" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(arena);

    try std.testing.expectError(error.UnterminatedQuote, parseCmd(arena, &argv, "echo \"oops"));
    try std.testing.expectError(error.UnterminatedQuote, parseCmd(arena, &argv, "echo 'oops"));
}

test "parseCmd is total and consistent on arbitrary input" {
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();
    const alphabet = "ab \t'\"\\{}=-";

    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var buffer: [32]u8 = undefined;
    for (0..500) |_| {
        const len = random.uintLessThan(usize, buffer.len + 1);
        for (buffer[0..len]) |*c| c.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        const input = buffer[0..len];

        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(arena);

        parseCmd(arena, &argv, input) catch |err| {
            // An unterminated quote is the only error it can report.
            try std.testing.expectEqual(error.UnterminatedQuote, err);
            continue;
        };

        // The tokens never gain bytes: quotes and escapes only remove them.
        var total_len: usize = 0;
        for (argv.items) |token| total_len += token.len;
        try std.testing.expect(total_len <= input.len);

        // Without quoting or escapes it is exactly the whitespace split.
        if (std.mem.indexOfAny(u8, input, "'\"\\") == null) {
            var expected = std.mem.tokenizeAny(u8, input, " \t");
            var count: usize = 0;
            while (expected.next()) |token| : (count += 1) {
                try std.testing.expectEqualStrings(token, argv.items[count]);
            }
            try std.testing.expectEqual(count, argv.items.len);
        }
    }
}

test "splitOption round-trips the argument" {
    var prng = std.Random.DefaultPrng.init(0xc0ffee);
    const random = prng.random();
    const alphabet = "ab=- \t";

    var buffer: [24]u8 = undefined;
    for (0..500) |_| {
        const len = random.uintLessThan(usize, buffer.len + 1);
        for (buffer[0..len]) |*c| c.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        const arg = buffer[0..len];

        const option = splitOption(arg);
        try std.testing.expect(std.mem.indexOfScalar(u8, option.name, '=') == null);
        if (option.inline_value) |value| {
            const rebuilt = try std.fmt.allocPrint(std.testing.allocator, "{s}={s}", .{ option.name, value });
            defer std.testing.allocator.free(rebuilt);
            try std.testing.expectEqualStrings(arg, rebuilt);
        } else {
            try std.testing.expectEqualStrings(arg, option.name);
        }
    }
}

test "parseCmd yields nothing for an empty command" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(arena);

    try parseCmd(arena, &argv, "  \t ");
    try std.testing.expectEqual(@as(usize, 0), argv.items.len);
}

test "isBareUnresolved resolves absolute paths and PATH entries" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();
    var threaded: std.Io.Threaded = .init(std.testing.allocator, .{});
    const io = threaded.io();

    // A temp directory holding one executable, used as the only PATH entry so
    // the test does not depend on POSIX paths existing on Windows. The path
    // must be absolute: accessAbsolute requires it.
    var cwd_buffer: [4096]u8 = undefined;
    const cwd = std.c.getcwd(&cwd_buffer, cwd_buffer.len) orelse return error.TestUnexpectedResult;
    const bin_dir = try std.fs.path.join(arena, &.{ std.mem.sliceTo(cwd, 0), ".zig-cache-test-bin" });
    try std.Io.Dir.cwd().createDirPath(io, bin_dir);
    const executable = try std.fs.path.join(arena, &.{ bin_dir, "tool" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = executable, .data = "x" });
    if (builtin.os.tag == .windows) {
        const exe = try std.fs.path.join(arena, &.{ bin_dir, "tool.exe" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = exe, .data = "x" });
    }
    defer std.Io.Dir.cwd().deleteTree(io, bin_dir) catch {};

    var environ_map: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ_map.deinit();
    try environ_map.put("PATH", bin_dir);

    // An absolute path that exists is resolved, and so is a bare name found
    // on PATH; an unknown bare name is not.
    try std.testing.expect(!isBareUnresolved(io, arena, executable, &environ_map));
    try std.testing.expect(!isBareUnresolved(io, arena, "tool", &environ_map));
    try std.testing.expect(isBareUnresolved(io, arena, "definitely-not-a-real-binary-xyz", &environ_map));
    // A name with a separator is never "bare": the caller decides what to do.
    try std.testing.expect(!isBareUnresolved(io, arena, "/no/such/binary", &environ_map));
}

test "structFieldNames lists every struct field" {
    const names = structFieldNames(Sample);
    try std.testing.expectEqual(@as(usize, 10), names.len);
    try std.testing.expectEqualStrings("wall_time", names[0]);
    inline for (names) |name| try std.testing.expect(@hasField(Sample, name));
}

test "Measurement.compute summarises samples" {
    var samples = [_]Sample{ testSample(5), testSample(1), testSample(3), testSample(2), testSample(4) };
    const m = Measurement.compute(&samples, "wall_time", .nanoseconds);

    try std.testing.expectEqual(@as(u64, 1), m.min);
    try std.testing.expectEqual(@as(u64, 5), m.max);
    try std.testing.expectEqual(@as(u64, 3), m.median);
    try std.testing.expectEqual(@as(f64, 3.0), m.mean);
    try std.testing.expect(@abs(m.std_dev - 1.5811) < 0.001);
    try std.testing.expectEqual(@as(u64, 5), m.sample_count);
    try std.testing.expectEqual(@as(u64, 0), m.outlier_count);
    try std.testing.expect(m.q1 <= m.median and m.median <= m.q3);
}

test "Measurement.compute flags outliers" {
    var samples = [_]Sample{
        testSample(1), testSample(2), testSample(3), testSample(4),   testSample(5),
        testSample(6), testSample(7), testSample(8), testSample(100),
    };
    const m = Measurement.compute(&samples, "wall_time", .nanoseconds);
    try std.testing.expectEqual(@as(u64, 1), m.outlier_count);
}

test "Measurement.compute handles a single sample" {
    var samples = [_]Sample{testSample(42)};
    const m = Measurement.compute(&samples, "wall_time", .nanoseconds);
    try std.testing.expectEqual(@as(u64, 42), m.median);
    try std.testing.expectEqual(@as(f64, 0.0), m.std_dev);
}

test "Measurement.compute interpolates percentiles" {
    var samples = [_]Sample{ testSample(4), testSample(1), testSample(3), testSample(2) };
    const m = Measurement.compute(&samples, "wall_time", .nanoseconds);

    // Ranks 0.75, 1.5 and 2.25 over [1, 2, 3, 4], rounded.
    try std.testing.expectEqual(@as(u64, 2), m.q1);
    try std.testing.expectEqual(@as(u64, 3), m.median);
    try std.testing.expectEqual(@as(u64, 3), m.q3);
}

test "Measurement.compute flags outliers by the MAD" {
    // MAD is 0 here: everything away from the median is an outlier.
    var flat = [_]Sample{ testSample(10), testSample(10), testSample(10), testSample(10), testSample(100) };
    try std.testing.expectEqual(@as(u64, 1), Measurement.compute(&flat, "wall_time", .nanoseconds).outlier_count);

    // A tight spread has no outliers.
    var tight = [_]Sample{ testSample(1), testSample(2), testSample(3), testSample(4), testSample(5) };
    try std.testing.expectEqual(@as(u64, 0), Measurement.compute(&tight, "wall_time", .nanoseconds).outlier_count);
}

test "getStatScore95 uses the t table for small df and Z beyond it" {
    try std.testing.expectEqual(@as(f64, 1.96), getStatScore95(0));
    try std.testing.expectEqual(@as(f64, 12.706), getStatScore95(1));
    try std.testing.expectEqual(@as(f64, 2.048), getStatScore95(28));
    try std.testing.expectEqual(@as(f64, 2.045), getStatScore95(29));
    try std.testing.expectEqual(@as(f64, 2.042), getStatScore95(30));
    // df=35 lies halfway between the tabulated 30 and 40.
    try std.testing.expectEqual((tAt(30) + tAt(40)) / 2, getStatScore95(35));
    try std.testing.expectEqual(@as(f64, 1.98), getStatScore95(120));
    try std.testing.expectEqual(@as(f64, 1.96), getStatScore95(121));
    try std.testing.expectEqual(@as(f64, 1.96), getStatScore95(null));
}

test "t tables are strictly decreasing" {
    var prev = t_table95_1to30[0];
    for (t_table95_1to30[1..]) |v| {
        try std.testing.expect(v < prev);
        prev = v;
    }
    prev = t_table95_10s_10to120[0];
    for (t_table95_10s_10to120[1..]) |v| {
        try std.testing.expect(v < prev);
        prev = v;
    }
}
