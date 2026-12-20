//! Machine-readable export of benchmark results.
const std = @import("std");
const main = @import("main.zig");
const platform = @import("platform.zig");

const Command = main.Command;
const Measurement = main.Measurement;
const Sample = main.Sample;
const structFieldNames = main.structFieldNames;

/// Renders `commands` with `writeInto` and writes the result to `path`,
/// truncating any previous contents. Called after each benchmark so earlier
/// results survive a later failure.
fn writeFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    commands: []const Command,
    comptime writeInto: fn (*std.Io.Writer, []const Command) anyerror!void,
) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeInto(&aw.writer, commands);

    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, aw.written());
}

pub fn writeJsonFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    return writeFile(io, gpa, path, commands, writeJson);
}

pub fn writeCsvFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    return writeFile(io, gpa, path, commands, writeCsv);
}

pub fn writeMarkdownFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    return writeFile(io, gpa, path, commands, writeMarkdown);
}

pub fn writeAsciidocFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    return writeFile(io, gpa, path, commands, writeAsciidoc);
}

pub fn writeOrgmodeFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, commands: []const Command) !void {
    return writeFile(io, gpa, path, commands, writeOrgmode);
}

/// Writes `commands` as a single JSON document with a top-level `results`
/// array. Samples use base units: nanoseconds, bytes and event counts.
pub fn writeJson(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("{\"version\":1,\"results\":[");
    for (commands, 0..) |command, i| {
        if (i != 0) try w.writeByte(',');
        try writeCommand(w, command);
    }
    try w.writeAll("]}\n");
}

fn writeCommand(w: *std.Io.Writer, command: Command) !void {
    try w.writeAll("{\"command\":");
    try writeString(w, command.raw_cmd);

    if (command.name) |name| {
        try w.writeAll(",\"name\":");
        try writeString(w, name);
    }
    if (command.parameters.len != 0) {
        try w.writeAll(",\"parameters\":{");
        for (command.parameters, 0..) |value, i| {
            if (i != 0) try w.writeByte(',');
            try writeString(w, value.name);
            try w.writeByte(':');
            try writeString(w, value.value);
        }
        try w.writeByte('}');
    }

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
        if (command.availability.canReport(field_name)) {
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
        try writeSample(w, sample, command.availability);
    }
    try w.writeAll("]}");
}

/// Writes a long-format CSV: one row per command and metric, in base units.
/// The header is `command,metric,unit,mean,std_dev,min,q1,median,q3,max,
/// outliers,sample_count,available`. Metrics the platform or the kernel
/// cannot provide still get a row, with empty values and `available=false`,
/// so the shape of the file does not depend on the environment.
pub fn writeCsv(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("command,metric,unit,mean,std_dev,min,q1,median,q3,max,outliers,sample_count,available\n");
    for (commands) |command| {
        inline for (structFieldNames(Command.Measurements)) |field_name| {
            try writeCsvString(w, command.raw_cmd);
            try w.print(",{s},", .{field_name});

            if (command.availability.canReport(field_name)) {
                const m = @field(command.measurements, field_name);
                try w.print("{s},", .{@tagName(m.unit)});
                try writeFloat(w, m.mean);
                try w.writeByte(',');
                try writeFloat(w, m.std_dev);
                try w.print(",{d},{d},{d},{d},{d},{d},{d},true\n", .{
                    m.min, m.q1, m.median, m.q3, m.max, m.outlier_count, m.sample_count,
                });
            } else {
                try w.writeAll(",,,,,,,,,,false\n");
            }
        }
    }
}

fn writeCsvString(w: *std.Io.Writer, s: []const u8) !void {
    if (std.mem.indexOfAny(u8, s, ",\"\n\r") == null) return w.writeAll(s);
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\"\""),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}

/// Writes a Markdown table with the wall-clock statistics per command,
/// relative to the first command.
pub fn writeMarkdown(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("| Command | Mean | σ | Min | Max | Relative |\n");
    try w.writeAll("|:--|--:|--:|--:|--:|--:|\n");

    const reference = firstMean(commands);
    for (commands) |command| {
        const m = command.measurements.wall_time;

        try w.writeAll("| ");
        try writeMarkdownCell(w, command.name orelse command.raw_cmd);

        // One unit per row so the columns stay comparable.
        const unit = timeUnit(m.mean);
        try w.writeAll(" | ");
        try writeTime(w, m.mean, unit);
        try w.writeAll(" | ");
        try writeTime(w, m.std_dev, unit);
        try w.writeAll(" | ");
        try writeTime(w, @floatFromInt(m.min), unit);
        try w.writeAll(" | ");
        try writeTime(w, @floatFromInt(m.max), unit);

        try w.writeAll(" | ");
        try writeRelative(w, m.mean, reference);
        try w.writeAll(" |\n");
    }
}

fn firstMean(commands: []const Command) f64 {
    return if (commands.len == 0) 0 else commands[0].measurements.wall_time.mean;
}

fn writeRelative(w: *std.Io.Writer, mean: f64, reference: f64) !void {
    if (reference > 0) {
        const change = (mean - reference) * 100 / reference;
        try w.print("{s}{d:.1}%", .{ if (change < 0) "-" else "+", @abs(change) });
    } else {
        try w.writeAll("N/A");
    }
}

/// Writes an AsciiDoc table with the wall-clock statistics per command,
/// relative to the first command.
pub fn writeAsciidoc(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("|===\n| Command | Mean | σ | Min | Max | Relative\n\n");
    const reference = firstMean(commands);
    for (commands) |command| {
        const m = command.measurements.wall_time;
        const unit = timeUnit(m.mean);

        try w.writeAll("| ");
        try writeMarkdownCell(w, command.name orelse command.raw_cmd);
        try w.writeAll("\n| ");
        try writeTime(w, m.mean, unit);
        try w.writeAll("\n| ");
        try writeTime(w, m.std_dev, unit);
        try w.writeAll("\n| ");
        try writeTime(w, @floatFromInt(m.min), unit);
        try w.writeAll("\n| ");
        try writeTime(w, @floatFromInt(m.max), unit);
        try w.writeAll("\n| ");
        try writeRelative(w, m.mean, reference);
        try w.writeAll("\n\n");
    }
    try w.writeAll("|===\n");
}

/// Writes an org-mode table with the wall-clock statistics per command,
/// relative to the first command.
pub fn writeOrgmode(w: *std.Io.Writer, commands: []const Command) !void {
    try w.writeAll("| Command | Mean | σ | Min | Max | Relative |\n");
    try w.writeAll("|---------+------+---+-----+-----+----------|\n");
    const reference = firstMean(commands);
    for (commands) |command| {
        const m = command.measurements.wall_time;
        const unit = timeUnit(m.mean);

        try w.writeAll("| ");
        try writeOrgCell(w, command.name orelse command.raw_cmd);
        try w.writeAll(" | ");
        try writeTime(w, m.mean, unit);
        try w.writeAll(" | ");
        try writeTime(w, m.std_dev, unit);
        try w.writeAll(" | ");
        try writeTime(w, @floatFromInt(m.min), unit);
        try w.writeAll(" | ");
        try writeTime(w, @floatFromInt(m.max), unit);
        try w.writeAll(" | ");
        try writeRelative(w, m.mean, reference);
        try w.writeAll(" |\n");
    }
}

/// Org tables cannot hold a literal pipe: use the `\vert` entity.
fn writeOrgCell(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '|' => try w.writeAll("\\vert{}"),
        '\n', '\r' => try w.writeByte(' '),
        else => try w.writeByte(c),
    };
}

fn writeMarkdownCell(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '|' => try w.writeAll("\\|"),
        '\n', '\r' => try w.writeByte(' '),
        else => try w.writeByte(c),
    };
}

const TimeUnit = struct {
    scale: f64,
    symbol: []const u8,
};

/// The largest time unit not exceeding `value` nanoseconds.
fn timeUnit(value: f64) TimeUnit {
    const units = [_]TimeUnit{
        .{ .scale = 1e9, .symbol = "s" },
        .{ .scale = 1e6, .symbol = "ms" },
        .{ .scale = 1e3, .symbol = "us" },
        .{ .scale = 1, .symbol = "ns" },
    };
    for (units) |unit| {
        if (value >= unit.scale) return unit;
    }
    return units[units.len - 1];
}

fn writeTime(w: *std.Io.Writer, ns: f64, unit: TimeUnit) !void {
    try w.print("{d:.3} {s}", .{ ns / unit.scale, unit.symbol });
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

fn writeSample(w: *std.Io.Writer, sample: Sample, availability: platform.Availability) !void {
    try w.writeByte('{');
    var first = true;
    inline for (structFieldNames(Sample)) |field_name| {
        if (availability.canReport(field_name)) {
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

/// Writes `s` as a JSON string. Quotes, backslashes and control characters
/// are escaped, valid UTF-8 passes through and invalid bytes become U+FFFD,
/// since JSON must be valid Unicode.
fn writeString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '"' => {
                try w.writeAll("\\\"");
                i += 1;
            },
            '\\' => {
                try w.writeAll("\\\\");
                i += 1;
            },
            0x08 => {
                try w.writeAll("\\b");
                i += 1;
            },
            0x0c => {
                try w.writeAll("\\f");
                i += 1;
            },
            '\n' => {
                try w.writeAll("\\n");
                i += 1;
            },
            '\r' => {
                try w.writeAll("\\r");
                i += 1;
            },
            '\t' => {
                try w.writeAll("\\t");
                i += 1;
            },
            else => if (c < 0x20) {
                try w.print("\\u{x:0>4}", .{c});
                i += 1;
            } else if (c < 0x80) {
                try w.writeByte(c);
                i += 1;
            } else {
                const len = std.unicode.utf8ByteSequenceLength(c) catch 0;
                if (len != 0 and i + len <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + len])) {
                    try w.writeAll(s[i .. i + len]);
                    i += len;
                } else {
                    try w.writeAll("\\ufffd");
                    i += 1;
                }
            },
        }
    }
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

    try std.testing.expect(std.mem.startsWith(u8, json, "{\"version\":1,\"results\":["));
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

test "writeCsv writes one row per metric" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeCsv(&aw.writer, &.{testCommand()});
    const csv = aw.written();

    try std.testing.expect(std.mem.startsWith(
        u8,
        csv,
        "command,metric,unit,mean,std_dev,min,q1,median,q3,max,outliers,sample_count,available\n",
    ));
    try std.testing.expect(std.mem.indexOf(u8, csv, "true,wall_time,nanoseconds,1.5,0.5,1,1,2,3,4,1,2,true\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, csv, "true,peak_rss,bytes,1.5,0.5,1,1,2,3,4,1,2,true\n") != null);
}

test "writeCsv marks metrics that are unavailable" {
    var command = testCommand();
    command.availability = .{ .counters = false };

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeCsv(&aw.writer, &.{command});
    const csv = aw.written();

    // Every metric still gets a row, so the file shape is stable.
    try std.testing.expect(std.mem.indexOf(u8, csv, "true,cpu_cycles,,,,,,,,,,,false\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, csv, "true,wall_time,nanoseconds,1.5,0.5,1,1,2,3,4,1,2,true\n") != null);
}

test "writeCsvString quotes separators and quotes" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeCsvString(&aw.writer, "plain");
    try aw.writer.writeByte(',');
    try writeCsvString(&aw.writer, "a,b\"c");
    try std.testing.expectEqualStrings("plain,\"a,b\"\"c\"", aw.written());
}

test "writeMarkdown writes a table" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeMarkdown(&aw.writer, &.{testCommand()});

    try std.testing.expect(std.mem.indexOf(
        u8,
        aw.written(),
        "| true | 1.500 ns | 0.500 ns | 1.000 ns | 4.000 ns | +0.0% |",
    ) != null);
}

test "writeAsciidoc writes a table" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeAsciidoc(&aw.writer, &.{testCommand()});
    try std.testing.expect(std.mem.indexOf(
        u8,
        aw.written(),
        "| true\n| 1.500 ns\n| 0.500 ns\n| 1.000 ns\n| 4.000 ns\n| +0.0%\n",
    ) != null);
}

test "writeOrgmode writes a table" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeOrgmode(&aw.writer, &.{testCommand()});
    try std.testing.expect(std.mem.indexOf(
        u8,
        aw.written(),
        "| true | 1.500 ns | 0.500 ns | 1.000 ns | 4.000 ns | +0.0% |",
    ) != null);
}

test "writeMarkdownCell escapes pipes and newlines" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeMarkdownCell(&aw.writer, "a|b\nc");
    try std.testing.expectEqualStrings("a\\|b c", aw.written());
}

test "writeJson omits counters that are unavailable at runtime" {
    var command = testCommand();
    command.availability = .{ .counters = false };

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeJson(&aw.writer, &.{command});
    const json = aw.written();

    try std.testing.expect(std.mem.indexOf(u8, json, "cpu_cycles") == null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"wall_time\":{\"unit\":\"nanoseconds\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"peak_rss\":{\"unit\":\"bytes\"") != null);
}

test "writeJson includes the schema version, name and parameters" {
    var command = testCommand();
    command.name = "sweep (n = 1)";
    command.parameters = &.{.{ .name = "n", .value = "1" }};

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeJson(&aw.writer, &.{command});
    const json = aw.written();

    try std.testing.expect(std.mem.startsWith(u8, json, "{\"version\":1,\"results\":["));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"sweep (n = 1)\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"parameters\":{\"n\":\"1\"}") != null);
}

test "writeString escapes JSON special characters" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeString(&aw.writer, "a\"b\\c\nd\te\x01");
    try std.testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\te\\u0001\"", aw.written());
}

test "writeString keeps valid UTF-8 and replaces invalid bytes" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeString(&aw.writer, "ñé a\xffb");
    try std.testing.expectEqualStrings("\"ñé a\\ufffdb\"", aw.written());
    try std.testing.expect(std.unicode.utf8ValidateSlice(aw.written()));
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
