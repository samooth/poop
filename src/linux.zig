const std = @import("std");
const assert = std.debug.assert;
const fd_t = std.posix.fd_t;
const PERF = std.os.linux.PERF;
const Sample = @import("main.zig").Sample;

const PerfMeasurement = struct {
    name: []const u8,
    /// `perf_event_attr.config` value. These are the stable kernel
    /// `PERF_COUNT_HW_*` values, matching `PERF.COUNT.HW` in std; spelled out
    /// because converting the enum with `@intFromEnum` is rewritten by the
    /// Zig 0.17 formatter to the 0.17-only `@backingInt`.
    config: u64,
};

const perf_measurements = [_]PerfMeasurement{
    .{ .name = "cpu_cycles", .config = 0 }, // PERF_COUNT_HW_CPU_CYCLES
    .{ .name = "instructions", .config = 1 }, // PERF_COUNT_HW_INSTRUCTIONS
    .{ .name = "cache_references", .config = 2 }, // PERF_COUNT_HW_CACHE_REFERENCES
    .{ .name = "cache_misses", .config = 3 }, // PERF_COUNT_HW_CACHE_MISSES
    .{ .name = "branch_misses", .config = 5 }, // PERF_COUNT_HW_BRANCH_MISSES
};

fn readPerfFd(fd: fd_t) !usize {
    var result: usize = 0;
    const n = try std.posix.read(fd, std.mem.asBytes(&result));
    assert(n == @sizeOf(usize));
    return result;
}

/// Splits a cumulative counter reading into the counts since `last`.
/// If the counter was reset behind our back, `raw` already is the delta.
fn countsSince(last: usize, raw: usize) struct { delta: usize, last: usize } {
    return .{ .delta = if (raw >= last) raw - last else raw, .last = raw };
}

pub const Perf = struct {
    io: std.Io,
    perf_fds: [perf_measurements.len]fd_t = undefined,
    /// Last raw reading of each counter. With `inherit`, the kernel folds the
    /// counts of every finished child into the parent event, so readings are
    /// cumulative across runs and `PERF_EVENT_IOC_RESET` does not reliably
    /// clear them. Samples are therefore reported as deltas.
    last_counters: [perf_measurements.len]usize = @splat(0),
    sample: Sample = undefined,

    /// Reads counter `index` and returns the counts since the previous read.
    fn counterDelta(perf: *Perf, index: usize) !usize {
        const raw = try readPerfFd(perf.perf_fds[index]);
        const next = countsSince(perf.last_counters[index], raw);
        perf.last_counters[index] = next.last;
        return next.delta;
    }

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Perf {
        _ = gpa;
        _ = environ_map;
        var perf_fds: [perf_measurements.len]fd_t = @splat(-1);
        errdefer for (perf_fds) |fd| {
            if (fd >= 0) _ = std.os.linux.close(fd);
        };

        for (perf_measurements, &perf_fds) |measurement, *perf_fd| {
            var attr: std.os.linux.perf_event_attr = .{
                .type = PERF.TYPE.HARDWARE,
                .config = measurement.config,
                .flags = .{
                    .disabled = true,
                    .exclude_kernel = true,
                    .exclude_hv = true,
                    .inherit = true,
                    .enable_on_exec = true,
                },
            };
            perf_fd.* = std.posix.perf_event_open(&attr, 0, -1, perf_fds[0], PERF.FLAG.FD_CLOEXEC) catch |err| {
                std.debug.print("unable to open perf event: {t}\n", .{err});
                return err;
            };
        }

        return Perf{ .io = io, .perf_fds = perf_fds };
    }

    pub fn deinit(perf: *Perf) void {
        for (&perf.perf_fds) |*perf_fd| {
            _ = std.os.linux.close(perf_fd.*);
            perf_fd.* = -1;
        }
    }

    pub fn measure(perf: *Perf, argv: []const []const u8, w: *std.Io.Writer, discarded: *?usize) !std.process.Child.Term {
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.RESET, PERF.IOC_FLAG_GROUP);

        const start = std.Io.Timestamp.now(perf.io, .awake);

        var child = try std.process.spawn(perf.io, .{
            .argv = argv,
            .stdin = .inherit,
            .stdout = .ignore,
            .stderr = .pipe,
            .request_resource_usage_statistics = true,
        });

        var buffer: [4096]u8 = undefined;
        var child_stderr = child.stderr.?.readerStreaming(perf.io, &buffer);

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

        const term = child.wait(perf.io) catch |err| {
            std.debug.print("\nerror: Couldn't execute {s}: {t}\n", .{ argv[0], err });
            return err;
        };
        const duration = start.untilNow(perf.io, .awake);

        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);

        const cpu_cycles = try perf.counterDelta(0);
        const instructions = try perf.counterDelta(1);
        const cache_references = try perf.counterDelta(2);
        const cache_misses = try perf.counterDelta(3);
        const branch_misses = try perf.counterDelta(4);

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
            .cpu_cycles = cpu_cycles,
            .instructions = instructions,
            .cache_references = cache_references,
            .cache_misses = cache_misses,
            .branch_misses = branch_misses,
        };

        return term;
    }
};

test "countsSince returns per-run deltas from cumulative readings" {
    var last: usize = 0;
    var deltas: [3]usize = undefined;
    for ([_]usize{ 100, 250, 400 }, &deltas) |raw, *delta| {
        const next = countsSince(last, raw);
        delta.* = next.delta;
        last = next.last;
    }
    try std.testing.expectEqualSlices(usize, &.{ 100, 150, 150 }, &deltas);
}

test "countsSince treats a lowered reading as a reset" {
    const next = countsSince(400, 30);
    try std.testing.expectEqual(@as(usize, 30), next.delta);
    try std.testing.expectEqual(@as(usize, 30), next.last);
}
