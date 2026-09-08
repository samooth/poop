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

pub const Perf = struct {
    perf_fds: [perf_measurements.len]fd_t = @splat(-1),

    pub fn init(gpa: std.mem.Allocator) !Perf {
        _ = gpa;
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

        return Perf{ .perf_fds = perf_fds };
    }

    pub fn deinit(perf: *Perf) void {
        for (&perf.perf_fds) |*perf_fd| {
            _ = std.os.linux.close(perf_fd.*);
            perf_fd.* = -1;
        }
    }

    pub fn start(perf: *Perf, io: std.Io, pid: std.process.Child.Id) !void {
        _ = io;
        _ = pid;
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.RESET, PERF.IOC_FLAG_GROUP);
    }

    pub fn stop(perf: *Perf) !void {
        _ = std.os.linux.ioctl(perf.perf_fds[0], PERF.EVENT_IOC.DISABLE, PERF.IOC_FLAG_GROUP);
    }

    pub fn cpuCycles(perf: *const Perf) u64 {
        return readPerfFd(perf.perf_fds[0]);
    }

    pub fn instructions(perf: *const Perf) u64 {
        return readPerfFd(perf.perf_fds[1]);
    }

    pub fn cacheReferences(perf: *const Perf) u64 {
        return readPerfFd(perf.perf_fds[2]);
    }

    pub fn cacheMisses(perf: *const Perf) u64 {
        return readPerfFd(perf.perf_fds[3]);
    }

    pub fn branchMisses(perf: *const Perf) u64 {
        return readPerfFd(perf.perf_fds[4]);
    }
};
