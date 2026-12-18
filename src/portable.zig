//! Fallback backend for platforms without hardware-counter support
//! (Windows, BSDs, ...). It reports wall-clock time, CPU time and peak memory
//! through the portable process APIs; hardware counters need a kernel driver
//! or ETW, so they are declared unsupported and hidden from the report.
const std = @import("std");
const builtin = @import("builtin");
const main = @import("main.zig");
const Sample = main.Sample;
const windows = std.os.windows;

// Not declared by std.os.windows.kernel32.
extern "kernel32" fn GetProcessTimes(
    hProcess: windows.HANDLE,
    lpCreationTime: *windows.FILETIME,
    lpExitTime: *windows.FILETIME,
    lpKernelTime: *windows.FILETIME,
    lpUserTime: *windows.FILETIME,
) callconv(.winapi) windows.BOOL;

extern "kernel32" fn DuplicateHandle(
    hSourceProcessHandle: windows.HANDLE,
    hSourceHandle: windows.HANDLE,
    hTargetProcessHandle: windows.HANDLE,
    lpTargetHandle: *windows.HANDLE,
    dwDesiredAccess: windows.DWORD,
    bInheritHandle: windows.BOOL,
    dwOptions: windows.DWORD,
) callconv(.winapi) windows.BOOL;

/// Hardware counters are only available on Linux and macOS; everything else
/// is measured here.
pub fn supports(comptime metric: []const u8) bool {
    const supported = [_][]const u8{ "wall_time", "user_time", "system_time", "cpu_time", "peak_rss" };
    inline for (supported) |name| {
        if (comptime std.mem.eql(u8, name, metric)) return true;
    }
    return false;
}

/// CPU times of `process` (a process handle), or zero when unavailable.
fn windowsCpuTimes(process: ?windows.HANDLE) main.CpuTimes {
    const zero: main.CpuTimes = .{ .user = 0, .system = 0, .total = 0 };
    const handle = process orelse return zero;

    var creation: windows.FILETIME = undefined;
    var exit: windows.FILETIME = undefined;
    var kernel: windows.FILETIME = undefined;
    var user: windows.FILETIME = undefined;
    if (!GetProcessTimes(handle, &creation, &exit, &kernel, &user).toBool()) return zero;

    const user_ns = fileTimeToNanoseconds(user);
    const system_ns = fileTimeToNanoseconds(kernel);
    return .{ .user = user_ns, .system = system_ns, .total = user_ns + system_ns };
}

/// FILETIME counts 100 ns intervals.
fn fileTimeToNanoseconds(file_time: windows.FILETIME) u64 {
    const ticks = (@as(u64, file_time.dwHighDateTime) << 32) | file_time.dwLowDateTime;
    return ticks * 100;
}

pub const Perf = struct {
    io: std.Io,
    sample: Sample = undefined,

    pub fn countersAvailable(perf: Perf) bool {
        _ = perf;
        return true;
    }

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) !Perf {
        _ = gpa;
        _ = environ_map;
        return .{ .io = io };
    }

    pub fn deinit(perf: *Perf) void {
        _ = perf;
    }

    pub fn measure(
        perf: *Perf,
        argv: []const []const u8,
        w: *std.Io.Writer,
        discarded: *?usize,
        options: main.RunOptions,
    ) !std.process.Child.Term {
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

        // On Windows `wait` closes the process handle, but CPU times are only
        // final once the child has been reaped, so duplicate the handle first.
        var cpu_handle: ?windows.HANDLE = null;
        if (comptime builtin.os.tag == .windows) {
            if (child.id) |process| {
                const current = windows.GetCurrentProcess();
                var duplicate: windows.HANDLE = undefined;
                if (DuplicateHandle(current, process, current, &duplicate, 0, .FALSE, windows.DUPLICATE_SAME_ACCESS).toBool()) {
                    cpu_handle = duplicate;
                }
            }
        }
        defer {
            if (comptime builtin.os.tag == .windows) {
                if (cpu_handle) |handle| windows.CloseHandle(handle);
            }
        }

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

        const cpu: main.CpuTimes = if (comptime builtin.os.tag == .windows)
            windowsCpuTimes(cpu_handle)
        else if (child.resource_usage_statistics.rusage) |ru|
            main.cpuTimes(ru)
        else
            .{ .user = 0, .system = 0, .total = 0 };

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .user_time = cpu.user,
            .system_time = cpu.system,
            .cpu_time = cpu.total,
            .peak_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
            .cpu_cycles = 0,
            .instructions = 0,
            .cache_references = 0,
            .cache_misses = 0,
            .branch_misses = 0,
        };

        return term;
    }
};

test "supports everything but hardware counters" {
    try std.testing.expect(supports("wall_time"));
    try std.testing.expect(supports("user_time"));
    try std.testing.expect(supports("system_time"));
    try std.testing.expect(supports("cpu_time"));
    try std.testing.expect(supports("peak_rss"));
    try std.testing.expect(!supports("cpu_cycles"));
    try std.testing.expect(!supports("instructions"));
    try std.testing.expect(!supports("cache_references"));
    try std.testing.expect(!supports("cache_misses"));
    try std.testing.expect(!supports("branch_misses"));
}

test "fileTimeToNanoseconds converts 100ns ticks" {
    try std.testing.expectEqual(
        @as(u64, 1_000_000_000),
        fileTimeToNanoseconds(.{ .dwLowDateTime = 10_000_000, .dwHighDateTime = 0 }),
    );
    try std.testing.expectEqual(
        @as(u64, (@as(u64, 1) << 32) * 100),
        fileTimeToNanoseconds(.{ .dwLowDateTime = 0, .dwHighDateTime = 1 }),
    );
}
