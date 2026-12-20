//! Parameter sweeps: expands `{var}` placeholders in benchmark commands.
const std = @import("std");

pub const Parameter = union(enum) {
    scan: Scan,
    list: List,

    pub const Scan = struct {
        name: []const u8,
        min: f64,
        max: f64,
        /// Decimals to print, taken from the CLI text of min/max/step.
        decimals: u8 = 0,
    };

    pub const List = struct {
        name: []const u8,
        values: []const []const u8,
    };

    pub fn name(parameter: Parameter) []const u8 {
        return switch (parameter) {
            .scan => |scan| scan.name,
            .list => |list| list.name,
        };
    }
};

/// One parameter bound to a value.
pub const Value = struct {
    name: []const u8,
    value: []const u8,
};

/// Upper bound on the number of combinations, so an accidental huge sweep
/// fails before exhausting memory.
pub const max_combinations: u64 = 1_000_000;

/// Expands the cartesian product of `parameters`: one entry per combination,
/// in declaration order with the last parameter varying fastest. Without
/// parameters this is a single empty combination.
pub fn combinations(
    arena: std.mem.Allocator,
    parameters: []const Parameter,
    step: f64,
) ![]const []const Value {
    if (try combinationCount(parameters, step) > max_combinations) return error.TooManyCombinations;

    var result: []const []const Value = try arena.dupe([]const Value, &.{&.{}});
    for (parameters) |parameter| {
        var next: std.ArrayList([]const Value) = .empty;
        for (result) |combination| {
            switch (parameter) {
                .list => |list| for (list.values) |value| {
                    try next.append(arena, try extend(arena, combination, .{ .name = list.name, .value = value }));
                },
                .scan => |scan| {
                    // Multiply instead of accumulating to limit float drift,
                    // and tolerate it when deciding the last value.
                    var index: u64 = 0;
                    while (true) : (index += 1) {
                        const value = scan.min + step * @as(f64, @floatFromInt(index));
                        if (value > scan.max + step * 1e-9) break;
                        const text = try formatDecimal(arena, value, scan.decimals);
                        try next.append(arena, try extend(arena, combination, .{ .name = scan.name, .value = text }));
                    }
                },
            }
        }
        result = try next.toOwnedSlice(arena);
    }
    return result;
}

/// Number of combinations, computed in floating point; returns
/// `max_combinations + 1` as soon as it is over the limit (also for
/// non-finite spans, which would otherwise never end).
fn combinationCount(parameters: []const Parameter, step: f64) !u64 {
    var total: f64 = 1;
    for (parameters) |parameter| {
        const count: f64 = switch (parameter) {
            .list => |list| @floatFromInt(list.values.len),
            .scan => |scan| @floor((scan.max - scan.min) / step) + 1,
        };
        total *= count;
        if (!(total <= @as(f64, @floatFromInt(max_combinations)))) return max_combinations + 1;
    }
    return @intFromFloat(total);
}

fn extend(arena: std.mem.Allocator, combination: []const Value, value: Value) ![]const Value {
    const extended = try arena.alloc(Value, combination.len + 1);
    @memcpy(extended[0..combination.len], combination);
    extended[combination.len] = value;
    return extended;
}

/// Replaces `{name}` for every value in `combination`. Placeholders without a
/// matching parameter stay literal.
pub fn substitute(arena: std.mem.Allocator, template: []const u8, combination: []const Value) ![]const u8 {
    var result = template;
    for (combination) |value| {
        const placeholder = try std.fmt.allocPrint(arena, "{{{s}}}", .{value.name});
        result = try replaceAll(arena, result, placeholder, value.value);
    }
    return result;
}

fn replaceAll(arena: std.mem.Allocator, input: []const u8, needle: []const u8, replacement: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, input, needle) == null) return input;
    const output = try arena.alloc(u8, std.mem.replacementSize(u8, input, needle, replacement));
    _ = std.mem.replace(u8, input, needle, replacement, output);
    return output;
}

/// `base` suffixed with the parameter values, e.g. "name (x = 1, y = 2)";
/// just `base` without parameters.
pub fn label(arena: std.mem.Allocator, base: []const u8, combination: []const Value) ![]const u8 {
    if (combination.len == 0) return base;

    var suffix: std.ArrayList(u8) = .empty;
    for (combination, 0..) |value, i| {
        if (i != 0) try suffix.appendSlice(arena, ", ");
        try suffix.appendSlice(arena, value.name);
        try suffix.appendSlice(arena, " = ");
        try suffix.appendSlice(arena, value.value);
    }
    return std.fmt.allocPrint(arena, "{s} ({s})", .{ base, suffix.items });
}

/// Number of digits after the decimal point of a CLI number like "0.25".
pub fn decimalPlaces(text: []const u8) u8 {
    const dot = std.mem.indexOfScalar(u8, text, '.') orelse return 0;
    return @intCast(text.len - dot - 1);
}

/// Rounds `value` to `decimals` and formats it without trailing zeros.
fn formatDecimal(arena: std.mem.Allocator, value: f64, decimals: u8) ![]const u8 {
    var scale: f64 = 1;
    for (0..decimals) |_| scale *= 10;
    var rounded = @round(value * scale) / scale;
    if (rounded == 0) rounded = 0; // no "-0"

    var buffer: [64]u8 = undefined;
    return arena.dupe(u8, try std.fmt.bufPrint(&buffer, "{d}", .{rounded}));
}

test "combinations of a single list" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const parameters = [_]Parameter{.{ .list = .{ .name = "c", .values = &.{ "gcc", "clang" } } }};
    const result = try combinations(arena, &parameters, 1);
    try std.testing.expectEqual(@as(usize, 2), result.len);
    try std.testing.expectEqualStrings("gcc", result[0][0].value);
    try std.testing.expectEqualStrings("clang", result[1][0].value);
}

test "combinations of a scan with a decimal step" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const parameters = [_]Parameter{.{ .scan = .{ .name = "delay", .min = 0.3, .max = 0.7, .decimals = 1 } }};
    const result = try combinations(arena, &parameters, 0.2);
    try std.testing.expectEqual(@as(usize, 3), result.len);
    try std.testing.expectEqualStrings("0.3", result[0][0].value);
    try std.testing.expectEqualStrings("0.5", result[1][0].value);
    try std.testing.expectEqualStrings("0.7", result[2][0].value);
}

test "combinations is a cartesian product with the last parameter fastest" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const parameters = [_]Parameter{
        .{ .list = .{ .name = "a", .values = &.{ "0", "1" } } },
        .{ .list = .{ .name = "b", .values = &.{ "x", "y" } } },
    };
    const result = try combinations(arena, &parameters, 1);
    try std.testing.expectEqual(@as(usize, 4), result.len);
    try std.testing.expectEqualStrings("x", result[0][1].value);
    try std.testing.expectEqualStrings("y", result[1][1].value);
    try std.testing.expectEqualStrings("0", result[1][0].value);
    try std.testing.expectEqualStrings("1", result[2][0].value);
}

test "substitute replaces every occurrence and keeps unknown placeholders" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const combination = [_]Value{.{ .name = "threads", .value = "4" }};
    try std.testing.expectEqualStrings(
        "make -j 4 && echo 4",
        try substitute(arena, "make -j {threads} && echo {threads}", &combination),
    );
    try std.testing.expectEqualStrings(
        "make -j 4 {unknown}",
        try substitute(arena, "make -j {threads} {unknown}", &combination),
    );
}

test "label appends the parameter values" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    try std.testing.expectEqualStrings("build", try label(arena, "build", &.{}));

    const combination = [_]Value{
        .{ .name = "x", .value = "1" },
        .{ .name = "mode", .value = "fast" },
    };
    try std.testing.expectEqualStrings("build (x = 1, mode = fast)", try label(arena, "build", &combination));
}

test "combinations rejects an excessive parameter space" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const parameters = [_]Parameter{.{ .scan = .{ .name = "x", .min = 0, .max = 1e9 } }};
    try std.testing.expectError(error.TooManyCombinations, combinations(arena, &parameters, 1));
}

test "decimalPlaces counts digits after the point" {
    try std.testing.expectEqual(@as(u8, 0), decimalPlaces("1"));
    try std.testing.expectEqual(@as(u8, 1), decimalPlaces("0.3"));
    try std.testing.expectEqual(@as(u8, 2), decimalPlaces("0.25"));
}
