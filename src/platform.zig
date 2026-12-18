//! Picks the performance-counter backend for the target OS.
const std = @import("std");
const builtin = @import("builtin");

pub const backend = switch (builtin.os.tag) {
    // Android is Linux, but its sandbox (seccomp/SELinux, perf_event_paranoid)
    // blocks perf_event_open for apps, so only wall-clock time and peak memory
    // are reported there.
    .linux => if (builtin.abi.isAndroid()) @import("portable.zig") else @import("linux.zig"),
    .macos => @import("darwin.zig"),
    else => @import("portable.zig"),
};

pub const Perf = backend.Perf;

/// Whether the backend can measure `metric` at compile time (platform
/// capability). Metrics that are not supported are hidden from the report and
/// the export.
pub fn supports(comptime metric: []const u8) bool {
    return backend.supports(metric);
}

/// Whether `metric` (a `Sample` field name) is a hardware performance counter.
pub fn isHardwareCounter(comptime metric: []const u8) bool {
    return comptime std.mem.eql(u8, metric, "cpu_cycles") or
        std.mem.eql(u8, metric, "instructions") or
        std.mem.eql(u8, metric, "cache_references") or
        std.mem.eql(u8, metric, "cache_misses") or
        std.mem.eql(u8, metric, "branch_misses");
}

/// What a run can actually report: the platform's compile-time capabilities
/// plus availability discovered at runtime.
pub const Availability = struct {
    /// False when the kernel refused to open the hardware counters (no
    /// permissions, unsupported events, ...).
    counters: bool = true,

    pub fn canReport(availability: Availability, comptime metric: []const u8) bool {
        if (comptime !supports(metric)) return false;
        if (comptime isHardwareCounter(metric)) return availability.counters;
        return true;
    }
};

test "Availability combines platform support with runtime counters" {
    const all: Availability = .{};
    const no_counters: Availability = .{ .counters = false };

    try std.testing.expect(all.canReport("wall_time"));
    try std.testing.expect(all.canReport("cpu_time"));
    try std.testing.expect(all.canReport("peak_rss"));

    if (comptime supports("cpu_cycles")) {
        try std.testing.expect(all.canReport("cpu_cycles"));
        try std.testing.expect(!no_counters.canReport("cpu_cycles"));
    } else {
        try std.testing.expect(!all.canReport("cpu_cycles"));
        try std.testing.expect(!no_counters.canReport("cpu_cycles"));
    }
}
