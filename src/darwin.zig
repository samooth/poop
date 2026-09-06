//! Measuring CPU performance on macOS is done via private frameworks kperf and kperfdata.
//! Additionally, the kernel enforces root permissions while doing so.
//!
//! The code is based on the following two sources:
//! [ibireme/kpc_demo.c](https://gist.github.com/ibireme/173517c208c7dc333ba962c1f0d67d12)
//! [tmcgilchrist/mperf](https://github.com/tmcgilchrist/mperf)
const std = @import("std");

extern "kperfdata" fn kpep_db_create(name: ?[*:0]const u8, db: *?*kpep_db) c_int;
extern "kperfdata" fn kpep_db_free(db: *kpep_db) void;
extern "kperfdata" fn kpep_config_create(db: *kpep_db, config: *?*kpep_config) c_int;
extern "kperfdata" fn kpep_config_free(config: *kpep_config) void;
extern "kperfdata" fn kpep_config_force_counters(config: *kpep_config) c_int;

extern "kperf" fn kpc_force_all_ctrs_get(val: *c_int) c_int;

const kpep_db = opaque {};
const kpep_config = opaque {};

pub const KpcError = error{ RootPermissionRequired, Unexpected };

fn errno(res: c_int) KpcError!void {
    switch (res) {
        0 => {},
        else => {
            std.debug.print("unexpected error code: {d}\n", .{res});
            return error.Unexpected;
        },
    }
}

pub const Perf = struct {
    db: *kpep_db,
    config: *kpep_config,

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

        return Perf{ .db = db.?, .config = config.? };
    }

    pub fn deinit(perf: *Perf) void {
        kpep_db_free(perf.db);
        kpep_config_free(perf.config);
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
