//! Measuring CPU performance on macOS is done via private frameworks kperf and kperfdata.
//! Additionally, the kernel enforces root permissions while doing so.
//!
//! The code is based on the following two sources:
//! [ibireme/kpc_demo.c](https://gist.github.com/ibireme/173517c208c7dc333ba962c1f0d67d12)
//! [tmcgilchrist/mperf](https://github.com/tmcgilchrist/mperf)
const std = @import("std");

extern "kperfdata" fn kpep_db_create(name: ?[*:0]const u8, db: *?*kpep_db) c_int;
extern "kperfdata" fn kpep_db_free(db: *kpep_db) void;
extern "kperfdata" fn kpep_db_event(db: *kpep_db, name: [*:0]const u8, ev: *?*kpep_event) c_int;
extern "kperfdata" fn kpep_db_events(db: *kpep_db, buf: [*]?*const kpep_event, buf_size: usize) c_int;
extern "kperfdata" fn kpep_db_events_count(db: *kpep_db, count: *usize) c_int;
extern "kperfdata" fn kpep_config_create(db: *kpep_db, config: *?*kpep_config) c_int;
extern "kperfdata" fn kpep_config_free(config: *kpep_config) void;
extern "kperfdata" fn kpep_config_force_counters(config: *kpep_config) c_int;
extern "kperfdata" fn kpep_config_add_event(config: *kpep_config, ev: **kpep_event, flag: u32, err: *u32) c_int;
extern "kperfdata" fn kpep_config_kpc_classes(config: *kpep_config, classes: *u32) c_int;
extern "kperfdata" fn kpep_config_kpc_count(config: *kpep_config, count: *usize) c_int;
extern "kperfdata" fn kpep_config_kpc_map(config: *kpep_config, buf: [*]usize, buf_size: usize) c_int;
extern "kperfdata" fn kpep_config_kpc(config: *kpep_config, buf: [*]kpc_config_t, buf_size: usize) c_int;

extern "kperf" fn kpc_force_all_ctrs_get(val: *c_int) c_int;
extern "kperf" fn kpc_force_all_ctrs_set(val: c_int) c_int;
extern "kperf" fn kpc_set_config(classes: u32, config: [*]kpc_config_t) c_int;
extern "kperf" fn kpc_get_counter_count(classes: u32) u32;

const kpep_db = opaque {};
const kpep_config = opaque {};

const kpc_config_t = u64;

const kpep_event = extern struct {
    name: [*:0]const u8,
    description: ?[*:0]const u8,
    errata: ?[*:0]const u8,
    alias: ?[*:0]const u8,
    fallback: ?[*:0]const u8,
    mask: u32,
    number: u8,
    umask: u8,
    reserved: u8,
    is_fixed: u8,
};

const kpep_db_internal = extern struct {
    name: ?[*:0]const u8,
    cpu_id: ?[*:0]const u8,
    marketing_name: ?[*:0]const u8,
    plist_data: ?*const anyopaque,
    event_map: ?*const anyopaque,
    event_arr: ?[*]const kpep_event,
    fixed_event_arr: *const ?[*]const kpep_event,
    alias_map: ?*const anyopaque,
    reserved_1: usize,
    reserved_2: usize,
    reserved_3: usize,
    event_count: usize,
    alias_count: usize,
    fixed_counter_count: usize,
    config_counter_count: usize,
    power_counter_count: usize,
    architecture: u32,
    fixed_counter_bits: u32,
    config_counter_bits: u32,
    power_counter_bits: u32,
};

const KPC_CLASS = struct {
    const FIXED: u32 = 0;
    const CONFIGURABLE: u32 = 1;
    const FIXED_MASK: u32 = 1 << KPC_CLASS.FIXED;
    const CONFIGURABLE_MASK: u32 = 1 << KPC_CLASS.CONFIGURABLE;
};
const KPC_MAX_COUNTERS: u32 = 32;

const KPEP_CONFIG_ERROR = enum(c_int) {
    NONE = 0,
    INVALID_ARGUMENT = 1,
    OUT_OF_MEMORY = 2,
    IO = 3,
    BUFFER_TOO_SMALL = 4,
    CUR_SYSTEM_UNKNOWN = 5,
    DB_PATH_INVALID = 6,
    DB_NOT_FOUND = 7,
    DB_ARCH_UNSUPPORTED = 8,
    DB_VERSION_UNSUPPORTED = 9,
    DB_CORRUPT = 10,
    EVENT_NOT_FOUND = 11,
    CONFLICTING_EVENTS = 12,
    COUNTERS_NOT_FORCED = 13,
    EVENT_UNAVAILABLE = 14,
    ERRNO = 15,
    _,
};

pub const Error = error{
    RootPermissionRequired,
    InvalidArgument,
    OutOfMemory,
    InputOutput,
    BufferTooSmall,
    CurrentSystemUnknown,
    DbPathInvalid,
    DbNotFound,
    DbArchUnsupported,
    DbVersionUnsupported,
    DbCorrupt,
    EventNotFound,
    ConflictingEvents,
    CountersNotForced,
    EventUnavailable,
    Errno,
    Unexpected,
};

fn kpep_error(res: c_int) Error!void {
    switch (@as(KPEP_CONFIG_ERROR, @enumFromInt(res))) {
        .NONE => {},
        .INVALID_ARGUMENT => return error.InvalidArgument,
        .OUT_OF_MEMORY => return error.OutOfMemory,
        .IO => return error.InputOutput,
        .BUFFER_TOO_SMALL => return error.BufferTooSmall,
        .CUR_SYSTEM_UNKNOWN => return error.CurrentSystemUnknown,
        .DB_PATH_INVALID => return error.DbPathInvalid,
        .DB_NOT_FOUND => return error.DbNotFound,
        .DB_ARCH_UNSUPPORTED => return error.DbArchUnsupported,
        .DB_VERSION_UNSUPPORTED => return error.DbVersionUnsupported,
        .DB_CORRUPT => return error.DbCorrupt,
        .EVENT_NOT_FOUND => return error.EventNotFound,
        .CONFLICTING_EVENTS => return error.ConflictingEvents,
        .COUNTERS_NOT_FORCED => return error.CountersNotForced,
        .EVENT_UNAVAILABLE => return error.EventUnavailable,
        .ERRNO => return error.Errno,
        else => {
            std.debug.print("unexpected kpep error code: {d}\n", .{res});
            return error.Unexpected;
        },
    }
}

fn kpc_error(res: c_int) Error!void {
    switch (res) {
        0 => {},
        else => {
            std.debug.print("unexpected kpc error code: {d}\n", .{res});
            return error.Unexpected;
        },
    }
}

const PerfEventName = struct {
    name: [:0]const u8,
    aliases: [2]?[:0]const u8,
};

const perf_event_names = [_]PerfEventName{
    .{ .name = "cycles", .aliases = .{ "FIXED_CYCLES", null } },
    .{ .name = "instructions", .aliases = .{ "FIXED_INSTRUCTIONS", null } },
    .{ .name = "branches", .aliases = .{ "INST_BRANCH", null } },
    .{ .name = "branch-misses", .aliases = .{ "BRANCH_MISPRED_NONSPEC", "BRANCH_MISPREDICT" } },
    .{ .name = "l1d-cache-misses-loads", .aliases = .{ "L1D_CACHE_MISS_LD", "L1D_CACHE_MISS_LD_NONSPEC" } },
    .{ .name = "l1d-cache-misses-stores", .aliases = .{ "L1D_CACHE_MISS_ST", "L1D_CACHE_MISS_ST_NONSPEC" } },
};

const PerfEvent = struct {
    name: []const u8,
    ev: *kpep_event,
};

pub const Perf = struct {
    db: *kpep_db,
    config: *kpep_config,
    events: [perf_event_names.len]PerfEvent,
    classes: u32,
    // Registers array contains reg_count elements.
    registers: [KPC_MAX_COUNTERS]kpc_config_t,
    reg_count: usize,
    // Counter map contains events.len elements and NOT counter_count which may come as a surprise.
    counter_map: [KPC_MAX_COUNTERS]usize,
    counter_count: u32,

    pub fn init(gpa: std.mem.Allocator) Error!Perf {
        var force_attrs: c_int = 0;
        if (kpc_force_all_ctrs_get(&force_attrs) != 0) return error.RootPermissionRequired;
        std.debug.print("force_attrs = {d}\n", .{force_attrs});

        var db_ptr: ?*kpep_db = null;
        try kpep_error(kpep_db_create(null, &db_ptr));
        const db = db_ptr.?;

        std.debug.print("{?}\n", .{db});
        try listAvailableEvents(db, gpa);

        var config_ptr: ?*kpep_config = null;
        try kpep_error(kpep_config_create(db, &config_ptr));
        const config = config_ptr.?;

        try kpep_error(kpep_config_force_counters(config));

        var events: [perf_event_names.len]PerfEvent = undefined;
        for (perf_event_names, &events) |event_name, *out| {
            const event = try addEvent(db, config, event_name);
            std.debug.print("successfully added event '{s}': {s} {s}\n\t{any}\n", .{
                event.name,
                if (event.ev.description) |desc| desc else "",
                if (event.ev.alias) |alias| alias else "",
                event.ev.*,
            });
            out.* = event;
        }

        var classes: u32 = 0;
        var reg_count: usize = 0;
        var registers: [KPC_MAX_COUNTERS]kpc_config_t = undefined;
        var counter_map: [KPC_MAX_COUNTERS]usize = undefined;

        try kpep_error(kpep_config_kpc_classes(config, &classes));
        try kpep_error(kpep_config_kpc_count(config, &reg_count));
        try kpep_error(kpep_config_kpc_map(config, &counter_map, counter_map.len * @sizeOf(usize)));
        try kpep_error(kpep_config_kpc(config, &registers, registers.len * @sizeOf(kpc_config_t)));

        try kpc_error(kpc_force_all_ctrs_set(1));

        if (classes & KPC_CLASS.CONFIGURABLE_MASK != 0 and reg_count > 0) {
            try kpc_error(kpc_set_config(classes, &registers));
        }

        const counter_count = kpc_get_counter_count(classes);
        std.debug.print("classes={d}, counter_count={d}, reg_count={d}\n", .{ classes, counter_count, reg_count });
        std.debug.print("counter_map={any}, registers={any}\n", .{ counter_map[0..events.len], registers[0..reg_count] });

        return Perf{
            .db = db,
            .config = config,
            .events = events,
            .classes = classes,
            .registers = registers,
            .reg_count = reg_count,
            .counter_map = counter_map,
            .counter_count = counter_count,
        };
    }

    pub fn deinit(perf: *Perf) void {
        kpep_db_free(perf.db);
        kpep_config_free(perf.config);
    }

    fn listAvailableEvents(db: *kpep_db, gpa: std.mem.Allocator) Error!void {
        const db_int: *kpep_db_internal = @ptrCast(@alignCast(db));

        var events_count: usize = 0;
        try kpep_error(kpep_db_events_count(db, &events_count));

        const events = try gpa.alloc(?*const kpep_event, events_count);
        defer gpa.free(events);
        try kpep_error(kpep_db_events(db, events.ptr, events.len * @sizeOf(*kpep_event)));

        std.debug.print("------------------------\n", .{});
        std.debug.print("PMC database: {s} ({s})\n", .{ db_int.name orelse "unknown", db_int.marketing_name orelse "" });
        std.debug.print("Fixed counters: {d}\n", .{db_int.fixed_counter_count});
        std.debug.print("Configurable counters: {d}\n", .{db_int.config_counter_count});

        std.debug.print("Events:\n", .{});
        for (events) |event| {
            const ev = event orelse continue;
            std.debug.print("\t{s}", .{ev.name});
            if (ev.description) |desc| {
                std.debug.print(" - {s}", .{desc});
            }
            std.debug.print("\n", .{});
        }

        std.debug.print("------------------------\n", .{});
    }

    fn addEvent(db: *kpep_db, config: *kpep_config, event_name: PerfEventName) Error!PerfEvent {
        var ev: ?*kpep_event = null;
        var event = for (event_name.aliases) |maybe_name| {
            if (maybe_name) |name| {
                kpep_error(kpep_db_event(db, name.ptr, &ev)) catch continue;
                if (ev) |v| break PerfEvent{ .name = event_name.name, .ev = v };
            }
        } else return error.EventNotFound;

        var err: u32 = 0;
        try kpep_error(kpep_config_add_event(config, &event.ev, 0, &err));

        return event;
    }

    pub fn start(perf: *Perf) void {
        _ = perf;
    }

    pub fn stop(perf: *Perf) void {
        _ = perf;
    }

    pub fn cpuCycles(perf: *const Perf) u64 {
        _ = perf;
        return 0;
    }

    pub fn instructions(perf: *const Perf) u64 {
        _ = perf;
        return 0;
    }

    pub fn cacheReferences(perf: *const Perf) u64 {
        _ = perf;
        return 0;
    }

    pub fn cacheMisses(perf: *const Perf) u64 {
        _ = perf;
        return 0;
    }

    pub fn branchMisses(perf: *const Perf) u64 {
        _ = perf;
        return 0;
    }
};
