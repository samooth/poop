//! Picks the performance-counter backend for the target OS.
const std = @import("std");
const builtin = @import("builtin");

pub const backend = switch (builtin.os.tag) {
    .linux => @import("linux.zig"),
    .macos => @import("darwin.zig"),
    else => @import("portable.zig"),
};

pub const Perf = backend.Perf;

/// Whether the current backend can measure `metric`, a `Sample` field name.
/// Metrics that are not supported are hidden from the report and the export.
pub fn supports(comptime metric: []const u8) bool {
    return backend.supports(metric);
}
