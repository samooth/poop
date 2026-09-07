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
extern "kperfdata" fn kpep_config_create(db: *kpep_db, config: *?*kpep_config) c_int;
extern "kperfdata" fn kpep_config_free(config: *kpep_config) void;
extern "kperfdata" fn kpep_config_force_counters(config: *kpep_config) c_int;
extern "kperfdata" fn kpep_config_add_event(config: *kpep_config, ev: **kpep_event, flag: u32, err: *u32) c_int;

extern "kperf" fn kpc_force_all_ctrs_get(val: *c_int) c_int;

const kpep_db = opaque {};
const kpep_config = opaque {};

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

pub const KpcError = error{
    RootPermissionRequired,
    AddEventFailed,
    EventNotFound,
    Unexpected,
};

fn errno(res: c_int) KpcError!void {
    switch (res) {
        0 => {},
        else => {
            std.debug.print("unexpected error code: {d}\n", .{res});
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
    .{ .name = "l1d-cache-misses", .aliases = .{ "L1D_CACHE_MISS_LD", "L1D_CACHE_MISS_LD_NONSPEC" } },
    .{ .name = "l1i-cache-misses", .aliases = .{ "L1I_CACHE_MISS_DEMAND", null } },
};

const PerfEvent = struct {
    name: []const u8,
    ev: *kpep_event,
};

pub const Perf = struct {
    db: *kpep_db,
    config: *kpep_config,
    events: [perf_event_names.len]PerfEvent,

    pub fn init() KpcError!Perf {
        var force_attrs: c_int = 0;
        if (kpc_force_all_ctrs_get(&force_attrs) != 0) return error.RootPermissionRequired;
        std.debug.print("force_attrs = {d}\n", .{force_attrs});

        var db: ?*kpep_db = null;
        try errno(kpep_db_create(null, &db));

        std.debug.print("{?}\n", .{db});

        var config: ?*kpep_config = null;
        try errno(kpep_config_create(db.?, &config));
        try errno(kpep_config_force_counters(config.?));

        var events: [perf_event_names.len]PerfEvent = undefined;
        for (perf_event_names, &events) |event_name, *out| {
            const event = try addEvent(db.?, config.?, event_name);
            std.debug.print("successfully added event '{s}': {s} {s}\n\t{any}\n", .{
                event.name,
                if (event.ev.description) |desc| desc else "",
                if (event.ev.alias) |alias| alias else "",
                event.ev.*,
            });
            out.* = event;
        }

        return Perf{
            .db = db.?,
            .config = config.?,
            .events = events,
        };
    }

    pub fn deinit(perf: *Perf) void {
        kpep_db_free(perf.db);
        kpep_config_free(perf.config);
    }

    fn addEvent(db: *kpep_db, config: *kpep_config, event_name: PerfEventName) KpcError!PerfEvent {
        var ev: ?*kpep_event = null;
        var event = for (event_name.aliases) |maybe_name| {
            if (maybe_name) |name| {
                if (kpep_db_event(db, name.ptr, &ev) != 0) continue;
                if (ev) |v| break PerfEvent{ .name = event_name.name, .ev = v };
            }
        } else return error.EventNotFound;

        var err: u32 = 0;
        if (kpep_config_add_event(config, &event.ev, 0, &err) != 0) {
            std.debug.print("failed to add event '{s}' (conflict: 0x{x})\n", .{ event.name, err });
            // TODO pull actual error from internal db
            return error.AddEventFailed;
        }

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
