//! Machine-readable export of benchmark results.
const std = @import("std");
const main = @import("main.zig");
const platform = @import("platform.zig");

const Command = main.Command;
const Measurement = main.Measurement;
const Sample = main.Sample;
const structFieldNames = main.structFieldNames;

/// Writes `commands` as JSON to `path`, truncating any previous contents.
/// Called after each benchmark so earlier results survive a later failure.
pub fn writeJsonFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeJson(&aw.writer, commands);

    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, aw.written());
}

/// Writes `commands` as a single JSON document with a top-level `results`
/// array. Samples use base units: nanoseconds, bytes and event counts.
pub fn writeJson(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("{\"results\":[");
    for (commands, 0..) |command, i| {
        if (i != 0) try w.writeByte(',');
        try writeCommand(w, command);
    }
    try w.writeAll("]}\n");
}

fn writeCommand(w: *std.Io.Writer, command: Command) !void {
    try w.writeAll("{\"command\":");
    try writeString(w, command.raw_cmd);

    try w.writeAll(",\"argv\":[");
    for (command.argv, 0..) |arg, i| {
        if (i != 0) try w.writeByte(',');
        try writeString(w, arg);
    }

    try w.writeAll("],\"sample_count\":");
    try w.print("{d}", .{command.sample_count});

    try w.writeAll(",\"measurements\":{");
    var first = true;
    inline for (structFieldNames(Command.Measurements)) |field_name| {
        if (comptime platform.supports(field_name)) {
            if (!first) try w.writeByte(',');
            first = false;
            try writeString(w, field_name);
            try w.writeByte(':');
            try writeMeasurement(w, @field(command.measurements, field_name));
        }
    }

    try w.writeAll("},\"samples\":[");
    for (command.samples, 0..) |sample, i| {
        if (i != 0) try w.writeByte(',');
        try writeSample(w, sample);
    }
    try w.writeAll("]}");
}

fn writeMeasurement(w: *std.Io.Writer, m: Measurement) !void {
    try w.writeAll("{\"unit\":");
    try writeString(w, @tagName(m.unit));
    try w.writeAll(",\"mean\":");
    try writeFloat(w, m.mean);
    try w.writeAll(",\"std_dev\":");
    try writeFloat(w, m.std_dev);
    try w.print(
        ",\"min\":{d},\"q1\":{d},\"median\":{d},\"q3\":{d},\"max\":{d},\"outliers\":{d},\"sample_count\":{d}}}",
        .{ m.min, m.q1, m.median, m.q3, m.max, m.outlier_count, m.sample_count },
    );
}

fn writeSample(w: *std.Io.Writer, sample: Sample) !void {
    try w.writeByte('{');
    var first = true;
    inline for (structFieldNames(Sample)) |field_name| {
        if (comptime platform.supports(field_name)) {
            if (!first) try w.writeByte(',');
            first = false;
            try writeString(w, field_name);
            try w.print(":{d}", .{@field(sample, field_name)});
        }
    }
    try w.writeByte('}');
}

/// Writes a JSON number, or `null` for non-finite floats since JSON has no
/// NaN or infinity.
fn writeFloat(w: *std.Io.Writer, x: f64) !void {
    if (!std.math.isFinite(x)) return w.writeAll("null");
    try w.print("{d}", .{x});
}

/// Writes `s` as a JSON string, escaping quotes, backslashes and control
/// characters. Valid UTF-8 passes through unchanged.
fn writeString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        else => if (c < 0x20) {
            try w.print("\\u{x:0>4}", .{c});
        } else {
            try w.writeByte(c);
        },
    };
    try w.writeByte('"');
}

fn testMeasurement(unit: Measurement.Unit) Measurement {
    return .{
        .q1 = 1,
        .median = 2,
        .q3 = 3,
        .min = 1,
        .max = 4,
        .mean = 1.5,
        .std_dev = 0.5,
        .outlier_count = 1,
        .sample_count = 2,
        .unit = unit,
    };
}

fn testSample(wall_time: u64) Sample {
    return .{
        .wall_time = wall_time,
        .user_time = 8,
        .system_time = 9,
        .cpu_time = 17,
        .cpu_cycles = 2,
        .instructions = 3,
        .cache_references = 4,
        .cache_misses = 5,
        .branch_misses = 6,
        .peak_rss = 7,
    };
}

const test_argv = [_][]const u8{"true"};
const test_samples = [_]Sample{ testSample(10), testSample(20) };

fn testCommand() Command {
    return .{
        .raw_cmd = "true",
        .argv = &test_argv,
        .measurements = .{
            .wall_time = testMeasurement(.nanoseconds),
            .user_time = testMeasurement(.nanoseconds),
            .system_time = testMeasurement(.nanoseconds),
            .cpu_time = testMeasurement(.nanoseconds),
            .peak_rss = testMeasurement(.bytes),
            .cpu_cycles = testMeasurement(.count),
            .instructions = testMeasurement(.count),
            .cache_references = testMeasurement(.count),
            .cache_misses = testMeasurement(.count),
            .branch_misses = testMeasurement(.count),
        },
        .sample_count = 2,
        .samples = &test_samples,
    };
}

test "writeJson documents commands, measurements and samples" {
    const command = testCommand();

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeJson(&aw.writer, &.{ command, command });
    const json = aw.written();

    try std.testing.expect(std.mem.startsWith(u8, json, "{\"results\":["));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, json, "\"command\":\"true\""));

    const wall_time =
        "\"wall_time\":{\"unit\":\"nanoseconds\",\"mean\":1.5,\"std_dev\":0.5," ++
        "\"min\":1,\"q1\":1,\"median\":2,\"q3\":3,\"max\":4,\"outliers\":1,\"sample_count\":2}";
    try std.testing.expect(std.mem.indexOf(u8, json, wall_time) != null);

    // Platform-independent: counters may be unsupported (and then omitted),
    // but wall_time comes first and peak_rss last in the Sample declaration.
    try std.testing.expect(std.mem.indexOf(u8, json, "\"samples\":[{\"wall_time\":10,") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"peak_rss\":7},{\"wall_time\":20,") != null);
}

test "writeString escapes JSON special characters" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeString(&aw.writer, "a\"b\\c\nd\te\x01");
    try std.testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\te\\u0001\"", aw.written());
}

test "writeFloat emits null for non-finite values" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeFloat(&aw.writer, std.math.inf(f64));
    try aw.writer.writeByte(',');
    try writeFloat(&aw.writer, -std.math.inf(f64));
    try aw.writer.writeByte(',');
    try writeFloat(&aw.writer, 1.25);
    try std.testing.expectEqualStrings("null,null,1.25", aw.written());
}
