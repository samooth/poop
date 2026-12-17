//! Fallback backend for platforms without hardware-counter support
//! (Windows, BSDs, ...). It reports wall-clock time and peak memory through
//! the portable process APIs; hardware counters need a kernel driver or ETW,
//! so they are declared unsupported and hidden from the report.
const std = @import("std");
const Sample = @import("main.zig").Sample;

/// Hardware counters are only available on Linux and macOS.
pub fn supports(comptime metric: []const u8) bool {
    const supported = [_][]const u8{ "wall_time", "peak_rss" };
    inline for (supported) |name| {
        if (comptime std.mem.eql(u8, name, metric)) return true;
    }
    return false;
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
        _ = perf;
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

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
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

test "supports only wall time and peak memory" {
    try std.testing.expect(supports("wall_time"));
    try std.testing.expect(supports("peak_rss"));
    try std.testing.expect(!supports("cpu_cycles"));
    try std.testing.expect(!supports("instructions"));
    try std.testing.expect(!supports("cache_references"));
    try std.testing.expect(!supports("cache_misses"));
    try std.testing.expect(!supports("branch_misses"));
}
