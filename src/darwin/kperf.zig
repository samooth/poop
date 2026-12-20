const std = @import("std");

pub extern "kperfdata" fn kpep_db_create(name: ?[*:0]const u8, db: *?*kpep_db) c_int;
pub extern "kperfdata" fn kpep_db_free(db: *kpep_db) void;
pub extern "kperfdata" fn kpep_db_event(db: *kpep_db, name: [*:0]const u8, ev: *?*kpep_event) c_int;
pub extern "kperfdata" fn kpep_db_events(db: *kpep_db, buf: [*]?*const kpep_event, buf_size: usize) c_int;
pub extern "kperfdata" fn kpep_db_events_count(db: *kpep_db, count: *usize) c_int;
pub extern "kperfdata" fn kpep_config_create(db: *kpep_db, config: *?*kpep_config) c_int;
pub extern "kperfdata" fn kpep_config_free(config: *kpep_config) void;
pub extern "kperfdata" fn kpep_config_force_counters(config: *kpep_config) c_int;
pub extern "kperfdata" fn kpep_config_add_event(config: *kpep_config, ev: **kpep_event, flag: u32, err: *u32) c_int;
pub extern "kperfdata" fn kpep_config_kpc_classes(config: *kpep_config, classes: *u32) c_int;
pub extern "kperfdata" fn kpep_config_kpc_count(config: *kpep_config, count: *usize) c_int;
pub extern "kperfdata" fn kpep_config_kpc_map(config: *kpep_config, buf: [*]usize, buf_size: usize) c_int;
pub extern "kperfdata" fn kpep_config_kpc(config: *kpep_config, buf: [*]kpc_config_t, buf_size: usize) c_int;

pub extern "kperf" fn kpc_force_all_ctrs_get(val: *c_int) c_int;
pub extern "kperf" fn kpc_force_all_ctrs_set(val: c_int) c_int;
pub extern "kperf" fn kpc_set_config(classes: u32, config: [*]kpc_config_t) c_int;
pub extern "kperf" fn kpc_get_counter_count(classes: u32) u32;
pub extern "kperf" fn kpc_set_counting(classes: u32) c_int;
pub extern "kperf" fn kpc_set_thread_counting(classes: u32) c_int;
pub extern "kperf" fn kperf_action_count_set(count: u32) c_int;
pub extern "kperf" fn kperf_action_count_get(count: *u32) c_int;
pub extern "kperf" fn kperf_action_samplers_set(actionid: u32, sample: u32) c_int;
pub extern "kperf" fn kperf_action_filter_set_by_pid(actionid: u32, pid: i32) c_int;
pub extern "kperf" fn kperf_ns_to_ticks(ns: u64) u64;
pub extern "kperf" fn kperf_timer_count_set(count: u32) c_int;
pub extern "kperf" fn kperf_timer_period_set(actionid: u32, tick: u64) c_int;
pub extern "kperf" fn kperf_timer_action_set(actionid: u32, timerid: u32) c_int;
pub extern "kperf" fn kperf_timer_pet_set(timerid: u32) c_int;
pub extern "kperf" fn kperf_sample_set(enabled: u32) c_int;

pub const CTL = struct {
    pub const UNSPEC = 0;
    pub const KERN = 1;
    pub const VM = 2;
    pub const VFS = 3;
    pub const NET = 4;
    pub const DEBUG = 5;
    pub const HW = 6;
    pub const MACHDEP = 7;
    pub const USER = 8;
    pub const MAXID = 9;
};

pub const KERN = struct {
    pub const OSTYPE = 1;
    pub const OSRELEASE = 2;
    pub const OSREV = 3;
    pub const VERSION = 4;
    pub const MAXVNODES = 5;
    pub const MAXPROC = 6;
    pub const MAXFILES = 7;
    pub const ARGMAX = 8;
    pub const SECURELVL = 9;
    pub const HOSTNAME = 10;
    pub const HOSTID = 11;
    pub const CLOCKRATE = 12;
    pub const VNODE = 13;
    pub const PROC = 14;
    pub const FILE = 15;
    pub const PROF = 16;
    pub const POSIX1 = 17;
    pub const NGROUPS = 18;
    pub const JOB_CONTROL = 19;
    pub const SAVED_IDS = 20;
    pub const BOOTTIME = 21;
    pub const NISDOMAINNAME = 22;
    pub const DOMAINNAME = 22;
    pub const MAXPARTITIONS = 23;
    pub const KDEBUG = 24;
    pub const UPDATEINTERVAL = 25;
    pub const OSRELDATE = 26;
    pub const NTP_PLL = 27;
    pub const BOOTFILE = 28;
    pub const MAXFILESPERPROC = 29;
    pub const MAXPROCPERUID = 30;
    pub const DUMPDEV = 31;
    pub const IPC = 32;
    pub const DUMMY = 33;
    pub const PS_STRINGS = 34;
    pub const USRSTACK32 = 35;
    pub const LOGSIGEXIT = 36;
    pub const SYMFILE = 37;
    pub const PROCARGS = 38;
    pub const NETBOOT = 40;
    pub const SYSV = 42;
    pub const AFFINITY = 43;
    pub const TRANSLATE = 44;
    pub const CLASSIC = 44;
    pub const EXEC = 45;
    pub const CLASSICHANDLER = 45;
    pub const AIOMAX = 46;
    pub const AIOPROCMAX = 47;
    pub const AIOTHREADS = 48;
    pub const PROCARGS2 = 49;
    pub const COREFILE = 50;
    pub const COREDUMP = 51;
    pub const SUGID_COREDUMP = 52;
    pub const PROCDELAYTERM = 53;
    pub const SHREG_PRIVATIZABLE = 54;
    pub const LOW_PRI_WINDOW = 56;
    pub const LOW_PRI_DELAY = 57;
    pub const POSIX = 58;
    pub const USRSTACK64 = 59;
    pub const NX_PROTECTION = 60;
    pub const TFP = 61;
    pub const PROCNAME = 62;
    pub const THALTSTACK = 63;
    pub const SPECULATIVE_READS = 64;
    pub const OSVERSION = 65;
    pub const SAFEBOOT = 66;
    pub const RAGEVNODE = 68;
    pub const TTY = 69;
    pub const CHECKOPENEVT = 70;
    pub const THREADNAME = 71;
    pub const MAXID = 72;
};

pub const KERN_KD = struct {
    pub const EFLAGS = 1;
    pub const DFLAGS = 2;
    pub const ENABLE = 3;
    pub const SETBUF = 4;
    pub const GETBUF = 5;
    pub const SETUP = 6;
    pub const REMOVE = 7;
    pub const SETREG = 8;
    pub const GETREG = 9;
    pub const READTR = 10;
    pub const PIDTR = 11;
    pub const THRMAP = 12;
    pub const PIDEX = 14;
    pub const SETRTCDEC = 15;
    pub const GETENTROPY = 16;
    pub const WRITETR = 17;
    pub const WRITEMAP = 18;
    pub const TEST = 19;
    pub const READCURTHRMAP = 21;
    pub const SET_TYPEFILTER = 22;
    pub const BUFWAIT = 23;
    pub const CPUMAP = 24;
    pub const CPUMAP_EXT = 25;
    pub const SET_EDM = 26;
    pub const GET_EDM = 27;
    pub const WRITETR_V3 = 28;
};

pub const KDBG = struct {
    pub const CLASSTYPE = 0x10000;
    pub const SUBCLSTYPE = 0x20000;
    pub const RANGETYPE = 0x40000;
    pub const TYPENONE = 0x80000;
    pub const VALCHECK = 0x00200000;
    pub const CLASS_OFFSET = 24;
    pub const SUBCLASS_OFFSET = 16;
    pub const CODE_OFFSET = 2;
    pub const CLASS_MASK = 0xff000000;
    pub const SUBCLASS_MASK = 0xff0000;
    pub const CODE_MASK = 0xfffc;
    pub const FUNC_MASK = 0x3;

    pub fn eventid(cclass: comptime_int, csubclass: comptime_int, ccode: comptime_int) comptime_int {
        return ((cclass & 0xff) << KDBG.CLASS_OFFSET) | ((csubclass & 0xff) << KDBG.SUBCLASS_OFFSET) | ((ccode & 0x3fff) << KDBG.CODE_OFFSET);
    }

    pub fn class(debugid: u32) u8 {
        return @intCast((debugid & KDBG.CLASS_MASK) >> KDBG.CLASS_OFFSET);
    }

    pub fn subclass(debugid: u32) u8 {
        return @intCast((debugid & KDBG.SUBCLASS_MASK) >> KDBG.SUBCLASS_OFFSET);
    }

    pub fn code(debugid: u32) u4 {
        return @intCast((debugid & KDBG.CODE_MASK) >> KDBG.CODE_OFFSET);
    }
};

pub const DBG_FUNC = struct {
    pub const START = 1;
    pub const END = 2;
    pub const NONE = 0;
};

pub const DBG = struct {
    pub const PERF = 37;
};

pub const PERF = struct {
    pub const KPC = 6;
    pub const KPC_DATA_THREAD = 8;
};

pub fn kdebug_reset() !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.REMOVE };
    try std.posix.sysctl(&name, null, null, null, 0);
}

pub fn kdebug_reinit() !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETUP };
    try std.posix.sysctl(&name, null, null, null, 0);
}

pub fn kdebug_setreg(kdr: *kd_regtype) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETREG };
    var size: usize = @sizeOf(kd_regtype);
    try std.posix.sysctl(&name, kdr, &size, null, 0);
}

pub fn kdebug_trace_setbuf(nbufs: usize) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETBUF, @intCast(nbufs) };
    try std.posix.sysctl(&name, null, null, null, 0);
}

pub fn kdebug_trace_read(buf: []kd_buf) !usize {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.READTR };
    var size = @sizeOf(kd_buf) * buf.len;
    try std.posix.sysctl(&name, @ptrCast(buf.ptr), &size, null, 0);
    return size;
}

pub fn kdebug_trace_enable(enable: bool) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.ENABLE, @intFromBool(enable) };
    try std.posix.sysctl(&name, null, null, null, 0);
}

pub const kbufinfo_t = struct {
    /// number of events that can fit in the buffers
    nkdbufs: c_int,
    /// set if trace is disabled
    nolog: c_int,
    /// kd_ctrl_page.flags
    flags: c_uint,
    /// number of threads in thread map
    nkdthreads: c_int,
    /// the owning pid
    bufid: c_int,
};

pub fn kdebug_get_info(info: *kbufinfo_t) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.GETBUF };
    var size: usize = @sizeOf(kbufinfo_t);
    try std.posix.sysctl(&name, info, &size, null, 0);
}

pub fn kdebug_wait(timeout_ms: usize) !bool {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.BUFWAIT };
    var val: usize = timeout_ms;
    try std.posix.sysctl(&name, null, &val, null, 0);
    return val > 0;
}

pub fn kperf_lightweight_pet_set(enabled: bool) void {
    var as_int: u32 = @intFromBool(enabled);
    // TODO handle error
    _ = std.c.sysctlbyname("kperf.lightweight_pet", null, null, &as_int, @sizeOf(u32));
}

pub const kpep_db = opaque {};
pub const kpep_config = opaque {};

pub const kpc_config_t = u64;

pub const kd_regtype = extern struct {
    type: c_uint,
    value1: c_uint,
    value2: c_uint,
    value3: c_uint,
    value4: c_uint,

    pub const empty = kd_regtype{
        .type = 0,
        .value1 = 0,
        .value2 = 0,
        .value3 = 0,
        .value4 = 0,
    };
};

pub const kd_buf = extern struct {
    timestamp: u64,
    arg1: u64,
    arg2: u64,
    arg3: u64,
    arg4: u64,
    /// Thread ID
    arg5: u64,
    debugid: u32,
    cpuid: u32,
    _unused: u64,
};

pub const kpep_event = extern struct {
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

pub const kpep_db_internal = extern struct {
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

pub const KPC_CLASS = struct {
    pub const FIXED = 0;
    pub const CONFIGURABLE = 1;
    pub const FIXED_MASK = 1 << KPC_CLASS.FIXED;
    pub const CONFIGURABLE_MASK = 1 << KPC_CLASS.CONFIGURABLE;
};
pub const KPC_MAX_COUNTERS = 32;

pub const KPERF_SAMPLER = struct {
    pub const TH_INFO = 1 << 0;
    pub const TH_SNAPSHOT = 1 << 1;
    pub const KSTACK = 1 << 2;
    pub const USTACK = 1 << 3;
    pub const PMC_THREAD = 1 << 4;
    pub const PMC_CPU = 1 << 5;
    pub const PMC_CONFIG = 1 << 6;
    pub const MEMINFO = 1 << 7;
    pub const TH_SCHEDULING = 1 << 8;
    pub const TH_DISPATCH = 1 << 9;
    pub const TK_SNAPSHOT = 1 << 10;
    pub const SYS_MEM = 1 << 11;
    pub const TH_INSCYC = 1 << 12;
    pub const TK_INFO = 1 << 13;
};
pub const KPERF_ACTION_MAX = 32;
pub const KPERF_TIMER_MAX = 8;

pub const KPEP_CONFIG_ERROR = enum(c_int) {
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
    Canceled,
    Unexpected,
};

pub fn kpep_error(res: c_int) Error!void {
    // Match the raw code (see `KPEP_CONFIG_ERROR` above) instead of casting via
    // `@enumFromInt`: the Zig 0.17 formatter rewrites that builtin to the
    // 0.17-only `@fromBackingInt`, which would break 0.16 builds.
    switch (res) {
        0 => {}, // NONE
        1 => return error.InvalidArgument, // INVALID_ARGUMENT
        2 => return error.OutOfMemory, // OUT_OF_MEMORY
        3 => return error.InputOutput, // IO
        4 => return error.BufferTooSmall, // BUFFER_TOO_SMALL
        5 => return error.CurrentSystemUnknown, // CUR_SYSTEM_UNKNOWN
        6 => return error.DbPathInvalid, // DB_PATH_INVALID
        7 => return error.DbNotFound, // DB_NOT_FOUND
        8 => return error.DbArchUnsupported, // DB_ARCH_UNSUPPORTED
        9 => return error.DbVersionUnsupported, // DB_VERSION_UNSUPPORTED
        10 => return error.DbCorrupt, // DB_CORRUPT
        11 => return error.EventNotFound, // EVENT_NOT_FOUND
        12 => return error.ConflictingEvents, // CONFLICTING_EVENTS
        13 => return error.CountersNotForced, // COUNTERS_NOT_FORCED
        14 => return error.EventUnavailable, // EVENT_UNAVAILABLE
        15 => return error.Errno, // ERRNO
        else => {
            std.debug.print("unexpected kpep error code: {d}\n", .{res});
            return error.Unexpected;
        },
    }
}

pub fn kpc_error(res: c_int) Error!void {
    switch (res) {
        0 => {},
        else => {
            std.debug.print("unexpected kpc error code: {d}\n", .{res});
            return error.Unexpected;
        },
    }
}

test "KDBG eventid round-trips through its bit fields" {
    const eventid = KDBG.eventid(DBG.PERF, PERF.KPC, PERF.KPC_DATA_THREAD);
    try std.testing.expectEqual(DBG.PERF, KDBG.class(eventid));
    try std.testing.expectEqual(PERF.KPC, KDBG.subclass(eventid));
    try std.testing.expectEqual(PERF.KPC_DATA_THREAD, KDBG.code(eventid));
}

test "kernel ABI layouts" {
    // kd_buf: timestamp, arg1..arg5, debugid, cpuid, _unused. If this
    // changes, the parsing in darwin.zig must be revisited.
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(kd_buf));
    try std.testing.expectEqual(@as(usize, 20), @sizeOf(kd_regtype));
}
