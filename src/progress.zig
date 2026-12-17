const std = @import("std");
const builtin = @import("builtin");

const Spinner = struct {
    const Self = @This();
    pub const frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏";
    pub const frame1 = "⠋";
    pub const frame_count = frames.len / frame1.len;

    frame_idx: usize,

    pub fn init() Self {
        return Self{ .frame_idx = 0 };
    }

    pub fn get(self: *const Self) []const u8 {
        return frames[self.frame_idx * frame1.len ..][0..frame1.len];
    }

    pub fn next(self: *Self) void {
        self.frame_idx = (self.frame_idx + 1) % frame_count;
    }
};

const bar = "━";
const half_bar_left = "╸";
const half_bar_right = "╺";
const WIDTH_PADDING: usize = 100;

const Winsize = extern struct {
    ws_row: c_ushort,
    ws_col: c_ushort,
    ws_xpixel: c_ushort,
    ws_ypixel: c_ushort,
};

/// Width to assume when stdout is not a terminal (the query fails) or the
/// terminal reports no columns.
const default_screen_width: usize = 80;

fn widthOrFallback(columns: usize) usize {
    return if (columns == 0) default_screen_width else columns;
}

pub fn getScreenWidth(io: std.Io, stdout: std.Io.File) usize {
    return switch (builtin.os.tag) {
        .linux, .macos => posixScreenWidth(stdout),
        .windows => windowsScreenWidth(io, stdout),
        else => default_screen_width,
    };
}

fn posixScreenWidth(stdout: std.Io.File) usize {
    // https://docs.rs/libc/latest/libc/constant.TIOCGWINSZ.html
    const TIOCGWINSZ: u64 = switch (builtin.os.tag) {
        .linux => 0x5413,
        .macos => 1_074_295_912,
        else => unreachable, // only called on Linux and macOS
    };
    var winsize: Winsize = std.mem.zeroes(Winsize);
    switch (builtin.os.tag) {
        .linux => _ = std.os.linux.ioctl(stdout.handle, @intCast(TIOCGWINSZ), @intFromPtr(&winsize)),
        .macos => _ = std.c.ioctl(stdout.handle, TIOCGWINSZ, @intFromPtr(&winsize)),
        else => unreachable,
    }
    return widthOrFallback(winsize.ws_col);
}

fn windowsScreenWidth(io: std.Io, stdout: std.Io.File) usize {
    var info = std.os.windows.CONSOLE.USER_IO.GET_SCREEN_BUFFER_INFO;
    switch (info.operate(io, stdout) catch return default_screen_width) {
        .SUCCESS => {},
        else => return default_screen_width,
    }
    const columns = info.Data.dwWindowSize.X;
    return if (columns > 0) @intCast(columns) else default_screen_width;
}

pub const EscapeCodes = struct {
    pub const dim = "\x1b[2m";
    pub const pink = "\x1b[38;5;205m";
    pub const white = "\x1b[37m";
    pub const red = "\x1b[31m";
    pub const yellow = "\x1b[33m";
    pub const green = "\x1b[32m";
    pub const magenta = "\x1b[35m";
    pub const cyan = "\x1b[36m";
    pub const reset = "\x1b[0m";
    pub const erase_line = "\x1b[2K\r";
};

pub const ProgressBar = struct {
    const Self = @This();

    gpa: std.mem.Allocator,
    spinner: Spinner,
    current: u64,
    estimate: u64,
    stdout: std.Io.File,
    buf: std.ArrayList(u8),
    last_rendered: std.Io.Timestamp,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, stdout: std.Io.File) !Self {
        const width = getScreenWidth(io, stdout);
        const buf = try std.ArrayList(u8).initCapacity(gpa, width + WIDTH_PADDING);
        return Self{
            .gpa = gpa,
            .spinner = Spinner.init(),
            .last_rendered = .now(io, .awake),
            .current = 0,
            .estimate = 1,
            .stdout = stdout,
            .buf = buf,
        };
    }

    pub fn deinit(self: *Self) void {
        self.buf.deinit(self.gpa);
    }

    /// Clears then renders bar if enough time has passed since last render.
    pub fn render(self: *Self, io: std.Io) !void {
        const now = std.Io.Timestamp.now(io, .awake);
        if (self.last_rendered.durationTo(now).toNanoseconds() < 50 * std.time.ns_per_ms) {
            return;
        }
        try self.clear(io);
        self.last_rendered = now;
        const width = getScreenWidth(io, self.stdout);

        var aw: std.Io.Writer.Allocating = .fromArrayList(self.gpa, &self.buf);
        defer self.buf = aw.toArrayList();
        const writer = &aw.writer;
        // Saturating: very narrow terminals must not underflow.
        const bar_width = width -| Spinner.frame1.len -| " 10000 runs ".len -| " 100% ".len;
        try aw.ensureTotalCapacity(bar_width + WIDTH_PADDING);
        const prog_len = @min(bar_width * 2, (bar_width * 2) * self.current / @max(1, self.estimate));
        const full_bars_len: usize = @intCast(prog_len / 2);

        try writer.print("{s}{s}{s} {d: >5} runs ", .{ EscapeCodes.cyan, self.spinner.get(), EscapeCodes.reset, self.current });
        self.spinner.next();

        try writer.print("{s}", .{EscapeCodes.pink}); // pink
        for (0..full_bars_len) |_| {
            try writer.print(bar, .{});
        }
        if (prog_len % 2 == 1 and full_bars_len < bar_width) {
            try writer.print(half_bar_left, .{});
        }
        try writer.print("{s}{s}", .{ EscapeCodes.white, EscapeCodes.dim }); // white
        if (prog_len % 2 == 0 and full_bars_len < bar_width) {
            try writer.print(half_bar_right, .{});
        }
        for (0..(bar_width -| full_bars_len -| 1)) |_| {
            try writer.print(bar, .{});
        }
        try writer.print("{s}", .{EscapeCodes.reset}); // reset
        try writer.print(" {d: >3.0}% ", .{
            @as(f64, @floatFromInt(self.current)) * 100 / @as(f64, @floatFromInt(self.estimate)),
        });
        try self.stdout.writeStreamingAll(io, aw.written());
    }

    pub fn clear(self: *Self, io: std.Io) !void {
        try self.stdout.writeStreamingAll(io, EscapeCodes.erase_line); // clear and reset line
        self.buf.clearRetainingCapacity();
    }
};

test "widthOrFallback defaults when the terminal reports no columns" {
    try std.testing.expectEqual(default_screen_width, widthOrFallback(0));
    try std.testing.expectEqual(@as(usize, 120), widthOrFallback(120));
}
