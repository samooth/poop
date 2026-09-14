const std = @import("std");
const assert = std.debug.assert;
const fd_t = std.posix.fd_t;
const PERF = std.os.linux.PERF;

const PerfMeasurement = struct {
    name: []const u8,
    config: PERF.COUNT.HW,
};

const perf_measurements = [_]PerfMeasurement{
    .{ .name = "cpu_cycles", .config = PERF.COUNT.HW.CPU_CYCLES },
    .{ .name = "instructions", .config = PERF.COUNT.HW.INSTRUCTIONS },
    .{ .name = "cache_references", .config = PERF.COUNT.HW.CACHE_REFERENCES },
    .{ .name = "cache_misses", .config = PERF.COUNT.HW.CACHE_MISSES },
    .{ .name = "branch_misses", .config = PERF.COUNT.HW.BRANCH_MISSES },
};

fn readPerfFd(fd: fd_t) usize {
    var result: usize = 0;
    const n = std.posix.read(fd, std.mem.asBytes(&result)) catch |err| {
        std.debug.panic("unable to read perf fd: {s}\n", .{@errorName(err)});
    };
    assert(n == @sizeOf(usize));
    return result;
}

pub const Measurements = struct {
    duration: std.Io.Duration,
    peak_rss: usize,
    measurements: [perf_measurements.len]u64,

    const empty = Measurements{
        .duration = undefined,
        .peak_rss = 0,
        .measurements = undefined,
    };
};

pub const Perf = struct {
    io: std.Io,
    perf_fds: [perf_measurements.len]fd_t = @splat(-1),
    measurements: ?Measurements = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Perf {
        _ = gpa;
        _ = environ_map;
        var perf_fds: [perf_measurements.len]fd_t = @splat(-1);

        for (perf_measurements, &perf_fds) |measurement, *perf_fd| {
            var attr: std.os.linux.perf_event_attr = .{
                .type = PERF.TYPE.HARDWARE,
                .config = @intFromEnum(measurement.config),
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
        const start = std.Io.Timestamp.now(perf.io, .awake);

        var child = try std.process.spawn(perf.io, .{
            .argv = argv,
            .stdin = .inherit,
            .stdout = .ignore,
            .stderr = .pipe,
            .request_resource_usage_statistics = true,
        });

        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.RESET, PERF.IOC_FLAG_GROUP);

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

        var measurements: Measurements = .empty;
        measurements.duration = duration;
        measurements.peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0;
        for (&perf.perf_fds, &measurements.measurements) |fd, *measurement| {
            measurement.* = readPerfFd(fd);
        }
        perf.measurements = measurements;

        return term;
    }
};
