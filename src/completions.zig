//! Shell completions (bash, zsh, fish) generated from the CLI usage text, so
//! they cannot drift from the options `poop --help` documents.
const std = @import("std");
const usage = @import("usage.zig");

pub const Option = struct {
    /// Every spelling, e.g. `-d` and `--duration`.
    names: []const []const u8,
    takes_value: bool,
    /// Suggested values for the option's value.
    values: []const []const u8 = &.{},
    /// The option's value is a file path.
    file_values: bool = false,
    description: []const u8,
};

/// A line of the usage text starts an option entry when it begins with
/// exactly one space and a dash (` -d, --duration ...`).
fn isOptionLine(line: []const u8) bool {
    return line.len >= 2 and line[0] == ' ' and line[1] == '-' and (line.len == 2 or line[2] != ' ');
}

/// Parses the option entries out of the CLI usage text.
pub fn parseOptions(arena: std.mem.Allocator, text: []const u8) ![]const Option {
    var options: std.ArrayList(Option) = .empty;

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!isOptionLine(line)) continue;

        var rest = std.mem.trimStart(u8, line, " ");
        var names: std.ArrayList([]const u8) = .empty;
        var takes_value = false;
        while (rest.len > 0) {
            if (rest[0] == '-') {
                const end = std.mem.indexOfAny(u8, rest, " ,") orelse rest.len;
                var name = rest[0..end];
                rest = std.mem.trimStart(u8, rest[end..], " ,");
                // `--ignore-failure[=codes]`: the bracketed part is optional.
                if (std.mem.indexOfScalar(u8, name, '[')) |bracket| name = name[0..bracket];
                try names.append(arena, name);
            } else if (rest[0] == '<') {
                const close = std.mem.indexOfScalar(u8, rest, '>') orelse break;
                takes_value = true;
                rest = std.mem.trimStart(u8, rest[close + 1 ..], " ");
            } else break;
        }

        var option: Option = .{
            .names = try names.toOwnedSlice(arena),
            .takes_value = takes_value,
            .description = rest,
        };
        classify(&option);
        try options.append(arena, option);
    }
    return options.toOwnedSlice(arena);
}

/// Adds the value hints: enumerated values and file paths.
fn classify(option: *Option) void {
    for (option.names) |name| {
        if (std.mem.eql(u8, name, "--color")) {
            option.values = &.{ "auto", "never", "ansi" };
        } else if (std.mem.eql(u8, name, "--style")) {
            option.values = &.{ "auto", "basic", "full", "nocolor", "color", "none" };
        } else if (std.mem.eql(u8, name, "--output") or std.mem.eql(u8, name, "--input")) {
            option.values = &.{ "null", "inherit" };
            option.file_values = true;
        } else if (std.mem.startsWith(u8, name, "--export-")) {
            option.file_values = true;
        }
    }
}

pub fn bash(arena: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    try writeBash(&aw.writer, try parseOptions(arena, usage.text));
    return aw.written();
}

pub fn writeBash(w: *std.Io.Writer, options: []const Option) !void {
    try w.writeAll(
        \\# bash completion for poop
        \\# generated from the CLI usage text by src/completions.zig
        \\_poop() {
        \\    local cur prev
        \\    cur="${COMP_WORDS[COMP_CWORD]}"
        \\    prev="${COMP_WORDS[COMP_CWORD-1]}"
        \\
        \\    case "$prev" in
        \\
    );
    for (options) |option| {
        if (!option.takes_value) continue;
        try w.writeAll("        ");
        for (option.names, 0..) |name, i| {
            if (i != 0) try w.writeByte('|');
            try w.writeAll(name);
        }
        try w.writeAll(")\n            COMPREPLY=(");
        if (option.values.len != 0) {
            try w.writeAll("$(compgen -W \"");
            for (option.values, 0..) |value, i| {
                if (i != 0) try w.writeByte(' ');
                try w.writeAll(value);
            }
            try w.writeAll("\" -- \"$cur\")");
        }
        if (option.file_values) try w.writeAll(" $(compgen -f -- \"$cur\")");
        try w.writeAll(")\n            return ;;\n");
    }
    try w.writeAll(
        \\    esac
        \\
        \\    if [[ "$cur" == -* ]]; then
        \\        COMPREPLY=($(compgen -W "
    );
    for (options) |option| {
        for (option.names) |name| {
            try w.writeAll(name);
            try w.writeByte(' ');
        }
    }
    try w.writeAll(
        \\" -- "$cur"))
        \\        return
        \\    fi
        \\
        \\    if [[ $COMP_CWORD -eq 1 ]]; then
        \\        COMPREPLY=($(compgen -c -- "$cur"))
        \\    else
        \\        COMPREPLY=($(compgen -f -- "$cur"))
        \\    fi
        \\}
        \\complete -F _poop poop
        \\
    );
}

pub fn zsh(arena: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    try writeZsh(&aw.writer, try parseOptions(arena, usage.text));
    return aw.written();
}

pub fn writeZsh(w: *std.Io.Writer, options: []const Option) !void {
    try w.writeAll(
        \\#compdef poop
        \\# generated from the CLI usage text by src/completions.zig
        \\_poop() {
        \\    _arguments -s \
        \\
    );
    for (options) |option| {
        try w.writeAll("        ");
        if (option.names.len > 1) {
            try w.writeAll("'(");
            for (option.names, 0..) |name, i| {
                if (i != 0) try w.writeByte(' ');
                try w.writeAll(name);
            }
            try w.writeAll(")'");
        }
        if (option.names.len > 1) {
            try w.writeByte('{');
            for (option.names, 0..) |name, i| {
                if (i != 0) try w.writeByte(',');
                try w.writeAll(name);
            }
            try w.writeByte('}');
        } else {
            try w.writeAll(option.names[0]);
        }
        try w.writeAll("'[");
        try writeZshDescription(w, option.description);
        try w.writeByte(']');
        if (option.takes_value) {
            try w.writeAll(":value:");
            if (option.values.len != 0) {
                try w.writeByte('(');
                for (option.values, 0..) |value, i| {
                    if (i != 0) try w.writeByte(' ');
                    try w.writeAll(value);
                }
                try w.writeByte(')');
            } else if (option.file_values) {
                try w.writeAll("_files");
            } else {
                // Takes a value but offers nothing.
                try w.writeAll("_nothing");
            }
        }
        try w.writeAll("' \\\n");
    }
    try w.writeAll(
        \\        '*::command:_command_names -e'
        \\}
        \\
        \\_poop "$@"
        \\
    );
}

/// Escapes a description for a single-quoted zsh `_arguments` spec.
fn writeZshDescription(w: *std.Io.Writer, text: []const u8) !void {
    for (text) |c| switch (c) {
        '\'' => try w.writeAll("'\\''"),
        '[' => try w.writeByte('('),
        ']' => try w.writeByte(')'),
        ':' => try w.writeByte(' '),
        else => try w.writeByte(c),
    };
}

pub fn fish(arena: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    try writeFish(&aw.writer, try parseOptions(arena, usage.text));
    return aw.written();
}

pub fn writeFish(w: *std.Io.Writer, options: []const Option) !void {
    try w.writeAll(
        \\# fish completion for poop
        \\# generated from the CLI usage text by src/completions.zig
        \\
    );
    for (options) |option| {
        try w.writeAll("complete -c poop");
        for (option.names) |name| {
            if (std.mem.startsWith(u8, name, "--")) {
                try w.print(" -l {s}", .{name[2..]});
            } else {
                try w.print(" -s {s}", .{name[1..]});
            }
        }
        if (option.description.len != 0) {
            try w.writeAll(" -d '");
            try writeFishDescription(w, option.description);
            try w.writeByte('\'');
        }
        if (option.takes_value) {
            try w.writeAll(" -r");
            if (option.values.len != 0) {
                try w.writeAll(" -a '");
                for (option.values, 0..) |value, i| {
                    if (i != 0) try w.writeByte(' ');
                    try w.writeAll(value);
                }
                try w.writeByte('\'');
            }
            try w.writeAll(if (option.file_values) " -F" else " -f");
        }
        try w.writeByte('\n');
    }
}

/// Escapes a description for a single-quoted fish string.
fn writeFishDescription(w: *std.Io.Writer, text: []const u8) !void {
    for (text) |c| switch (c) {
        '\'' => try w.writeAll("\\'"),
        '\\' => try w.writeAll("\\\\"),
        else => try w.writeByte(c),
    };
}

fn findOption(options: []const Option, name: []const u8) ?Option {
    for (options) |option| {
        for (option.names) |candidate| {
            if (std.mem.eql(u8, candidate, name)) return option;
        }
    }
    return null;
}

test "parses every option line of the usage text" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const options = try parseOptions(arena, usage.text);

    var expected: usize = 0;
    var lines = std.mem.splitScalar(u8, usage.text, '\n');
    while (lines.next()) |line| {
        if (isOptionLine(line)) expected += 1;
    }
    try std.testing.expect(expected > 25);
    try std.testing.expectEqual(expected, options.len);
}

test "classifies the options" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const options = try parseOptions(arena, usage.text);

    const duration = findOption(options, "--duration").?;
    try std.testing.expect(duration.takes_value);
    try std.testing.expectEqualStrings("-d", duration.names[0]);

    // The bracketed [=codes] does not take a separate value.
    try std.testing.expect(!findOption(options, "--ignore-failure").?.takes_value);

    try std.testing.expectEqualSlices([]const u8, &.{ "auto", "never", "ansi" }, findOption(options, "--color").?.values);
    try std.testing.expect(findOption(options, "--export-json").?.file_values);
    try std.testing.expect(findOption(options, "--output").?.file_values);
    try std.testing.expect(!findOption(options, "--show-output").?.takes_value);
}

test "the generated scripts mention every option" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const options = try parseOptions(arena, usage.text);
    const scripts = [_][]const u8{ try bash(arena), try zsh(arena), try fish(arena) };
    for (scripts, 0..) |script, script_index| {
        try std.testing.expect(script.len != 0);
        for (options) |option| {
            for (option.names) |name| {
                // fish spells them as `-l duration` / `-s d`.
                const needle = if (script_index == 2)
                    (if (std.mem.startsWith(u8, name, "--"))
                        try std.fmt.allocPrint(arena, "-l {s}", .{name[2..]})
                    else
                        try std.fmt.allocPrint(arena, "-s {s}", .{name[1..]}))
                else
                    name;
                try std.testing.expect(std.mem.indexOf(u8, script, needle) != null);
            }
        }
    }

    try std.testing.expect(std.mem.indexOf(u8, scripts[0], "complete -F _poop poop") != null);
    try std.testing.expect(std.mem.indexOf(u8, scripts[1], "#compdef poop") != null);
    try std.testing.expect(std.mem.indexOf(u8, scripts[2], "complete -c poop") != null);
}
