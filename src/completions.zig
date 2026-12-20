//! Shell completions (bash, zsh, fish) generated from the CLI usage text, so
//! they cannot drift from the options `poop --help` documents.
const std = @import("std");
const usage = @import("usage.zig");

pub const Option = struct {
    /// Every spelling, e.g. `-d` and `--duration`.
    names: []const []const u8,
    /// Number of separate values the option takes (0 for a flag).
    value_count: u8 = 0,
    /// Suggested values for the first value.
    values: []const []const u8 = &.{},
    /// The first value is a file path.
    file_values: bool = false,
    description: []const u8 = "",
};

/// A line of the usage text starts an option entry when it begins with
/// exactly one space and a dash (` -d, --duration ...`).
fn isOptionLine(line: []const u8) bool {
    return line.len >= 2 and line[0] == ' ' and line[1] == '-' and (line.len == 2 or line[2] != ' ');
}

/// Parses the option entries out of the CLI usage text, joining the
/// continuation lines into each description.
pub fn parseOptions(arena: std.mem.Allocator, text: []const u8) ![]const Option {
    var options: std.ArrayList(Option) = .empty;
    var description: std.ArrayList(u8) = .empty;
    var pending: ?usize = null;

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (isOptionLine(line)) {
            if (pending) |index| options.items[index].description = try description.toOwnedSlice(arena);
            description = .empty;

            var rest = std.mem.trimStart(u8, line, " ");
            var names: std.ArrayList([]const u8) = .empty;
            var value_count: u8 = 0;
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
                    value_count += 1;
                    rest = std.mem.trimStart(u8, rest[close + 1 ..], " ");
                } else break;
            }

            var option: Option = .{
                .names = try names.toOwnedSlice(arena),
                .value_count = value_count,
            };
            classify(&option);
            try options.append(arena, option);
            pending = options.items.len - 1;
            try description.appendSlice(arena, rest);
        } else if (pending != null and line.len > 2 and line[0] == ' ' and line[1] == ' ') {
            // Continuation of the previous option's description.
            const trimmed = std.mem.trim(u8, line, " ");
            if (trimmed.len != 0) {
                if (description.items.len != 0) try description.append(arena, ' ');
                try description.appendSlice(arena, trimmed);
            }
        }
    }
    if (pending) |index| options.items[index].description = try description.toOwnedSlice(arena);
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
        \\    (( COMP_CWORD == 0 )) && return
        \\    cur="${COMP_WORDS[COMP_CWORD]}"
        \\    prev="${COMP_WORDS[COMP_CWORD-1]}"
        \\
        \\    # --option=value is split into '--option', '=' and 'value'.
        \\    if [[ "$prev" == "=" ]]; then
        \\        prev="${COMP_WORDS[COMP_CWORD-2]}"
        \\    elif [[ "$cur" == "=" ]]; then
        \\        cur=""
        \\    fi
        \\
        \\    case "$prev" in
        \\
    );
    for (options) |option| {
        if (option.value_count == 0) continue;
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
        \\    # Scan the words before the cursor: values still expected for the
        \\    # previous option, whether a command was given and whether '--' was
        \\    # seen.
        \\    local -i i skip=0 command_seen=0 after_separator=0
        \\    for ((i = 1; i < COMP_CWORD; i++)); do
        \\        local word="${COMP_WORDS[i]}"
        \\        if (( skip > 0 )); then
        \\            ((skip--))
        \\            continue
        \\        fi
        \\        case "$word" in
        \\            --) after_separator=1 ;;
        \\
    );
    for (options) |option| {
        if (option.value_count < 2) continue;
        for (option.names, 0..) |name, i| {
            if (i != 0) try w.writeByte('|');
            try w.writeAll(name);
        }
        try w.print(") skip={d} ;;\n", .{option.value_count});
    }
    try w.writeAll("            ");
    var first = true;
    for (options) |option| {
        if (option.value_count != 1) continue;
        for (option.names) |name| {
            if (!first) try w.writeByte('|');
            first = false;
            try w.writeAll(name);
        }
    }
    try w.writeAll(
        \\) skip=1 ;;
        \\            -*) ;;
        \\            *) command_seen=1 ;;
        \\        esac
        \\    done
        \\
        \\    # Inside the values of an option: no completion.
        \\    if (( skip > 0 )); then
        \\        COMPREPLY=()
        \\        return
        \\    fi
        \\
        \\    if (( !after_separator )) && [[ "$cur" == -* ]]; then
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
        \\    if (( command_seen )); then
        \\        COMPREPLY=($(compgen -f -- "$cur"))
        \\    else
        \\        COMPREPLY=($(compgen -c -- "$cur"))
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

        for (0..option.value_count) |value_index| {
            try w.writeAll(":arg:");
            if (value_index != 0) {
                try w.writeAll("_nothing");
            } else if (option.values.len != 0 and option.file_values) {
                try w.writeAll("_alternative 'where:where:(");
                for (option.values, 0..) |value, i| {
                    if (i != 0) try w.writeByte(' ');
                    try w.writeAll(value);
                }
                try w.writeAll(")' 'file:file:_files'");
            } else if (option.values.len != 0) {
                try w.writeByte('(');
                for (option.values, 0..) |value, i| {
                    if (i != 0) try w.writeByte(' ');
                    try w.writeAll(value);
                }
                try w.writeByte(')');
            } else if (option.file_values) {
                try w.writeAll("_files");
            } else {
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
        if (option.value_count != 0) {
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

fn isNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

/// Whether `needle` appears in `haystack` delimited by non-option characters,
/// so that `-d` does not match inside `--duration`.
fn containsWord(haystack: []const u8, needle: []const u8) bool {
    var index: usize = 0;
    while (std.mem.indexOfPos(u8, haystack, index, needle)) |found| {
        const before_ok = found == 0 or !isNameChar(haystack[found - 1]);
        const after = found + needle.len;
        const after_ok = after == haystack.len or !isNameChar(haystack[after]);
        if (before_ok and after_ok) return true;
        index = found + 1;
    }
    return false;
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

    // Every option has at least one name and a description (the usage wraps
    // them onto continuation lines, which must be joined).
    for (options) |option| {
        try std.testing.expect(option.names.len != 0);
        try std.testing.expect(option.description.len != 0);
    }
    try std.testing.expect(std.mem.indexOf(u8, findOption(options, "--style").?.description, "output style") != null);
}

test "classifies the options" {
    var arena_instance = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_instance.deinit();
    const arena = arena_instance.allocator();

    const options = try parseOptions(arena, usage.text);

    const duration = findOption(options, "--duration").?;
    try std.testing.expectEqual(@as(u8, 1), duration.value_count);
    try std.testing.expectEqualStrings("-d", duration.names[0]);

    // The bracketed [=codes] does not take a separate value.
    try std.testing.expectEqual(@as(u8, 0), findOption(options, "--ignore-failure").?.value_count);
    try std.testing.expectEqual(@as(u8, 0), findOption(options, "--show-output").?.value_count);

    // Three values for a scan, two for a list.
    try std.testing.expectEqual(@as(u8, 3), findOption(options, "--parameter-scan").?.value_count);
    try std.testing.expectEqual(@as(u8, 2), findOption(options, "--parameter-list").?.value_count);

    try std.testing.expectEqualSlices([]const u8, &.{ "auto", "never", "ansi" }, findOption(options, "--color").?.values);
    try std.testing.expect(findOption(options, "--export-json").?.file_values);
    try std.testing.expect(findOption(options, "--output").?.file_values);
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
                try std.testing.expect(containsWord(script, needle));
            }
        }
    }

    try std.testing.expect(std.mem.indexOf(u8, scripts[0], "complete -F _poop poop") != null);
    try std.testing.expect(std.mem.indexOf(u8, scripts[1], "#compdef poop") != null);
    try std.testing.expect(std.mem.indexOf(u8, scripts[2], "complete -c poop") != null);
}

test "descriptions are escaped per shell" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();

    try writeZshDescription(&aw.writer, "it's [x]: y");
    try std.testing.expectEqualStrings("it'\\''s (x)  y", aw.written());

    aw.writer.end = 0;
    try writeFishDescription(&aw.writer, "it's \\ x");
    try std.testing.expectEqualStrings("it\\'s \\\\ x", aw.written());
}

test "containsWord respects option boundaries" {
    try std.testing.expect(containsWord("opts=\"-d --duration\"", "-d"));
    try std.testing.expect(!containsWord("--duration", "-d"));
    try std.testing.expect(containsWord("{-P,--parameter-scan}", "-P"));
}
