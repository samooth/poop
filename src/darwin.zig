extern "kperfdata" fn kpep_db_create(name: ?[*:0]const u8, db: *?*kpep_db) c_int;
extern "kperfdata" fn kpep_db_free(db: *kpep_db) void;

const kpep_db = opaque {};

pub const Perf = struct {
    db: ?*kpep_db = null,

    pub fn init() Perf {
        var db: ?*kpep_db = null;
        _ = kpep_db_create(null, &db);
        return Perf{ .db = db };
    }

    pub fn deinit(perf: *Perf) void {
        if (perf.db) |db| {
            kpep_db_free(db);
        }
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
