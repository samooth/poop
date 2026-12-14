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

fn readPerfFd(fd: fd_t) usize {
    var result: usize = 0;
    const n = std.posix.read(fd, std.mem.asBytes(&result)) catch |err| {
        std.debug.panic("unable to read perf fd: {s}\n", .{@errorName(err)});
    };
    assert(n == @sizeOf(usize));
    return result;
}

pub const Perf = struct {
    io: std.Io,
    perf_fds: [perf_measurements.len]fd_t = undefined,
    sample: Sample = undefined,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Perf {
        _ = gpa;
        _ = environ_map;
        var perf_fds: [perf_measurements.len]fd_t = @splat(-1);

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
                std.debug.panic("unable to open perf event: {t}\n", .{err});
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
            std.process.exit(1);
        };
        const duration = start.untilNow(perf.io, .awake);

        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
            .cpu_cycles = readPerfFd(perf.perf_fds[0]),
            .instructions = readPerfFd(perf.perf_fds[1]),
            .cache_references = readPerfFd(perf.perf_fds[2]),
            .cache_misses = readPerfFd(perf.perf_fds[3]),
            .branch_misses = readPerfFd(perf.perf_fds[4]),
        };

        return term;
    }
};
