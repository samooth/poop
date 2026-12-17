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

fn readPerfFd(fd: fd_t) !usize {
    var result: usize = 0;
    const n = try std.posix.read(fd, std.mem.asBytes(&result));
    assert(n == @sizeOf(usize));
    return result;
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
fn openPerfFds() ![perf_measurements.len]fd_t {
    var perf_fds: [perf_measurements.len]fd_t = @splat(-1);
    errdefer closePerfFds(&perf_fds);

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
    return perf_fds;
}

pub const Perf = struct {
    io: std.Io,
    sample: Sample = undefined,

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

    pub fn measure(perf: *Perf, argv: []const []const u8, w: *std.Io.Writer, discarded: *?usize) !std.process.Child.Term {
        var perf_fds = try openPerfFds();
        defer closePerfFds(&perf_fds);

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

        const cpu: main.CpuTimes = if (child.resource_usage_statistics.rusage) |ru|
            main.cpuTimes(ru)
        else
            .{ .user = 0, .system = 0, .total = 0 };

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .user_time = cpu.user,
            .system_time = cpu.system,
            .cpu_time = cpu.total,
            .peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
            .cpu_cycles = try readPerfFd(perf_fds[0]),
            .instructions = try readPerfFd(perf_fds[1]),
            .cache_references = try readPerfFd(perf_fds[2]),
            .cache_misses = try readPerfFd(perf_fds[3]),
            .branch_misses = try readPerfFd(perf_fds[4]),
        };

        return term;
    }
};
