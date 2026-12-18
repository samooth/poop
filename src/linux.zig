const std = @import("std");
const assert = std.debug.assert;
const fd_t = std.posix.fd_t;
const PERF = std.os.linux.PERF;
const main = @import("main.zig");
const Sample = main.Sample;

const PerfMeasurement = struct {
    name: []const u8,
    /// `perf_event_attr.config` value. These are the stable kernel
    /// `PERF_COUNT_HW_*` values, matching `PERF.COUNT.HW` in std; spelled out
    /// because converting the enum with `@intFromEnum` is rewritten by the
    /// Zig 0.17 formatter to the 0.17-only `@backingInt`.
    config: u64,
};

/// This backend measures every metric.
pub fn supports(comptime metric: []const u8) bool {
    _ = metric;
    return true;
}

const perf_measurements = [_]PerfMeasurement{
    .{ .name = "cpu_cycles", .config = 0 }, // PERF_COUNT_HW_CPU_CYCLES
    .{ .name = "instructions", .config = 1 }, // PERF_COUNT_HW_INSTRUCTIONS
    .{ .name = "cache_references", .config = 2 }, // PERF_COUNT_HW_CACHE_REFERENCES
    .{ .name = "cache_misses", .config = 3 }, // PERF_COUNT_HW_CACHE_MISSES
    .{ .name = "branch_misses", .config = 5 }, // PERF_COUNT_HW_BRANCH_MISSES
};

/// `perf_event_attr.read_format` bits (PERF_FORMAT_* from the kernel ABI).
const PERF_FORMAT_TOTAL_TIME_ENABLED: u64 = 1 << 0;
const PERF_FORMAT_TOTAL_TIME_RUNNING: u64 = 1 << 1;

/// A counter read with the PERF_FORMAT_TOTAL_TIME_* bits set: the raw count
/// plus how long the event was enabled and how long it actually ran on the
/// PMU. When more events are open than the PMU can hold, the kernel
/// multiplexes them and `time_running < time_enabled`.
const CounterReading = extern struct {
    value: u64,
    time_enabled: u64,
    time_running: u64,
};

fn readPerfFd(fd: fd_t) !CounterReading {
    var result: CounterReading = undefined;
    const bytes = std.mem.asBytes(&result);
    const n = try std.posix.read(fd, bytes);
    assert(n == bytes.len);
    return result;
}

/// Scales a multiplexed counter to the time it was enabled:
/// `value * enabled / running`, rounded down. Returns 0 if the event never
/// ran and the raw value if it ran the whole time.
fn scaleCount(reading: CounterReading) u64 {
    if (reading.time_running == 0) return 0;
    if (reading.time_running >= reading.time_enabled) return reading.value;
    const scaled = @as(u128, reading.value) * reading.time_enabled / reading.time_running;
    return @intCast(@min(scaled, std.math.maxInt(u64)));
}

/// Closes every open descriptor in `perf_fds` and marks it as closed.
fn closePerfFds(perf_fds: *[perf_measurements.len]fd_t) void {
    for (perf_fds) |*fd| {
        if (fd.* >= 0) _ = std.os.linux.close(fd.*);
        fd.* = -1;
    }
}

/// Opens a fresh counter group attached to the calling thread.
///
/// The events start disabled, are enabled by the child's exec
/// (`enable_on_exec`), and `inherit` makes the child's counts land in these
/// descriptors. Opening a new group for every run keeps the readings
/// independent: the kernel accumulates inherited counts in the parent event
/// and `PERF_EVENT_IOC_RESET` does not reliably clear them.
fn openPerfFds(perf_fds: *[perf_measurements.len]fd_t) !void {
    errdefer closePerfFds(perf_fds);

    for (perf_measurements, 0..) |measurement, i| {
        const perf_fd = &perf_fds[i];
        var attr: std.os.linux.perf_event_attr = .{
            .type = PERF.TYPE.HARDWARE,
            .config = measurement.config,
            // Report how long each event was enabled and running so
            // multiplexed counts can be scaled.
            .read_format = PERF_FORMAT_TOTAL_TIME_ENABLED | PERF_FORMAT_TOTAL_TIME_RUNNING,
            .flags = .{
                .disabled = true,
                .exclude_kernel = true,
                .exclude_hv = true,
                .inherit = true,
                .enable_on_exec = true,
            },
        };
        perf_fd.* = try std.posix.perf_event_open(&attr, 0, -1, perf_fds[0], PERF.FLAG.FD_CLOEXEC);
    }
}

test "scaleCount compensates for multiplexing" {
    // Ran the whole time: raw value.
    try std.testing.expectEqual(@as(u64, 100), scaleCount(.{ .value = 100, .time_enabled = 50, .time_running = 50 }));
    // Only ran half the time: double the count.
    try std.testing.expectEqual(@as(u64, 200), scaleCount(.{ .value = 100, .time_enabled = 50, .time_running = 25 }));
    // Never ran: no data.
    try std.testing.expectEqual(@as(u64, 0), scaleCount(.{ .value = 0, .time_enabled = 50, .time_running = 0 }));
    // Saturates instead of overflowing.
    try std.testing.expectEqual(std.math.maxInt(u64), scaleCount(.{
        .value = std.math.maxInt(u64),
        .time_enabled = std.math.maxInt(u64),
        .time_running = 1,
    }));
}

pub const Perf = struct {
    io: std.Io,
    sample: Sample = undefined,
    /// Cleared once the kernel refuses to open the counters; the run then
    /// continues with the remaining metrics.
    counters_available: bool = true,

    pub fn countersAvailable(perf: Perf) bool {
        return perf.counters_available;
    }

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Perf {
        _ = gpa;
        _ = environ_map;
        return .{ .io = io };
    }

    pub fn deinit(perf: *Perf) void {
        // Counters are opened and closed per run in `measure`; nothing is
        // held here. Kept for the cross-platform Perf interface.
        _ = perf;
    }

    pub fn measure(
        perf: *Perf,
        argv: []const []const u8,
        w: *std.Io.Writer,
        discarded: *?usize,
        options: main.RunOptions,
    ) !std.process.Child.Term {
        var perf_fds: [perf_measurements.len]fd_t = @splat(-1);
        if (perf.counters_available) {
            openPerfFds(&perf_fds) catch |err| {
                std.debug.print(
                    "warning: hardware counters unavailable ({t}); reporting the other metrics only\n",
                    .{err},
                );
                perf.counters_available = false;
            };
        }
        defer closePerfFds(&perf_fds);

        const start = std.Io.Timestamp.now(perf.io, .awake);

        var stdin_file: ?std.Io.File = null;
        defer if (stdin_file) |file| file.close(perf.io);
        var stdout_file: ?std.Io.File = null;
        defer if (stdout_file) |file| file.close(perf.io);

        var child = try std.process.spawn(perf.io, .{
            .argv = argv,
            .stdin = try main.stdioInput(perf.io, options.input, &stdin_file),
            .stdout = try main.stdioOutput(perf.io, options.output, &stdout_file),
            .stderr = if (options.inherit_stderr) .inherit else .pipe,
            .environ_map = options.environ_map,
            .request_resource_usage_statistics = true,
        });

        if (child.stderr) |stderr| {
            var buffer: [4096]u8 = undefined;
            var child_stderr = stderr.readerStreaming(perf.io, &buffer);

            while (true) {
                _ = child_stderr.interface.stream(w, .unlimited) catch |err| switch (err) {
                    error.ReadFailed => return child_stderr.err.?,
                    error.WriteFailed => {
                        discarded.* = try child_stderr.interface.discardRemaining();
                        break;
                    },
                    error.EndOfStream => break,
                };
            }
        }

        const term = child.wait(perf.io) catch |err| {
            std.debug.print("\nerror: Couldn't execute {s}: {t}\n", .{ argv[0], err });
            return err;
        };
        const duration = start.untilNow(perf.io, .awake);

        const cpu: main.CpuTimes = if (child.resource_usage_statistics.rusage) |ru|
            main.cpuTimes(ru)
        else
            .{ .user = 0, .system = 0, .total = 0 };

        const counters: [perf_measurements.len]u64 = if (perf.counters_available) blk: {
            var values: [perf_measurements.len]u64 = undefined;
            for (&values, 0..) |*value, i| value.* = scaleCount(try readPerfFd(perf_fds[i]));
            break :blk values;
        } else @splat(0);

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .user_time = cpu.user,
            .system_time = cpu.system,
            .cpu_time = cpu.total,
            .peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
            .cpu_cycles = counters[0],
            .instructions = counters[1],
            .cache_references = counters[2],
            .cache_misses = counters[3],
            .branch_misses = counters[4],
        };

        return term;
    }
};
