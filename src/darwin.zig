//! Measuring CPU performance on macOS is done via private frameworks kperf and kperfdata.
//! Additionally, the kernel enforces root permissions while doing so.
//!
//! The code is based on the following two sources:
//! [ibireme/kpc_demo.c](https://gist.github.com/ibireme/173517c208c7dc333ba962c1f0d67d12)
//! [tmcgilchrist/mperf](https://github.com/tmcgilchrist/mperf)
const std = @import("std");
const posix_spawn = @import("darwin/posix_spawn.zig");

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
extern "kperf" fn kpc_set_counting(classes: u32) c_int;
extern "kperf" fn kpc_set_thread_counting(classes: u32) c_int;
extern "kperf" fn kperf_action_count_set(count: u32) c_int;
extern "kperf" fn kperf_action_count_get(count: *u32) c_int;
extern "kperf" fn kperf_action_samplers_set(actionid: u32, sample: u32) c_int;
extern "kperf" fn kperf_action_filter_set_by_pid(actionid: u32, pid: i32) c_int;
extern "kperf" fn kperf_ns_to_ticks(ns: u64) u64;
extern "kperf" fn kperf_timer_count_set(count: u32) c_int;
extern "kperf" fn kperf_timer_period_set(actionid: u32, tick: u64) c_int;
extern "kperf" fn kperf_timer_action_set(actionid: u32, timerid: u32) c_int;
extern "kperf" fn kperf_timer_pet_set(timerid: u32) c_int;
extern "kperf" fn kperf_sample_set(enabled: u32) c_int;

const CTL = struct {
    const UNSPEC = 0;
    const KERN = 1;
    const VM = 2;
    const VFS = 3;
    const NET = 4;
    const DEBUG = 5;
    const HW = 6;
    const MACHDEP = 7;
    const USER = 8;
    const MAXID = 9;
};

const KERN = struct {
    const OSTYPE = 1;
    const OSRELEASE = 2;
    const OSREV = 3;
    const VERSION = 4;
    const MAXVNODES = 5;
    const MAXPROC = 6;
    const MAXFILES = 7;
    const ARGMAX = 8;
    const SECURELVL = 9;
    const HOSTNAME = 10;
    const HOSTID = 11;
    const CLOCKRATE = 12;
    const VNODE = 13;
    const PROC = 14;
    const FILE = 15;
    const PROF = 16;
    const POSIX1 = 17;
    const NGROUPS = 18;
    const JOB_CONTROL = 19;
    const SAVED_IDS = 20;
    const BOOTTIME = 21;
    const NISDOMAINNAME = 22;
    const DOMAINNAME = KERN.NISDOMAINNAME;
    const MAXPARTITIONS = 23;
    const KDEBUG = 24;
    const UPDATEINTERVAL = 25;
    const OSRELDATE = 26;
    const NTP_PLL = 27;
    const BOOTFILE = 28;
    const MAXFILESPERPROC = 29;
    const MAXPROCPERUID = 30;
    const DUMPDEV = 31;
    const IPC = 32;
    const DUMMY = 33;
    const PS_STRINGS = 34;
    const USRSTACK32 = 35;
    const LOGSIGEXIT = 36;
    const SYMFILE = 37;
    const PROCARGS = 38;
    const NETBOOT = 40;
    const SYSV = 42;
    const AFFINITY = 43;
    const TRANSLATE = 44;
    const CLASSIC = KERN.TRANSLATE;
    const EXEC = 45;
    const CLASSICHANDLER = KERN.EXEC;
    const AIOMAX = 46;
    const AIOPROCMAX = 47;
    const AIOTHREADS = 48;
    const PROCARGS2 = 49;
    const COREFILE = 50;
    const COREDUMP = 51;
    const SUGID_COREDUMP = 52;
    const PROCDELAYTERM = 53;
    const SHREG_PRIVATIZABLE = 54;
    const LOW_PRI_WINDOW = 56;
    const LOW_PRI_DELAY = 57;
    const POSIX = 58;
    const USRSTACK64 = 59;
    const NX_PROTECTION = 60;
    const TFP = 61;
    const PROCNAME = 62;
    const THALTSTACK = 63;
    const SPECULATIVE_READS = 64;
    const OSVERSION = 65;
    const SAFEBOOT = 66;
    const RAGEVNODE = 68;
    const TTY = 69;
    const CHECKOPENEVT = 70;
    const THREADNAME = 71;
    const MAXID = 72;
};

const KERN_KD = struct {
    const EFLAGS = 1;
    const DFLAGS = 2;
    const ENABLE = 3;
    const SETBUF = 4;
    const GETBUF = 5;
    const SETUP = 6;
    const REMOVE = 7;
    const SETREG = 8;
    const GETREG = 9;
    const READTR = 10;
    const PIDTR = 11;
    const THRMAP = 12;
    const PIDEX = 14;
    const SETRTCDEC = 15;
    const GETENTROPY = 16;
    const WRITETR = 17;
    const WRITEMAP = 18;
    const TEST = 19;
    const READCURTHRMAP = 21;
    const SET_TYPEFILTER = 22;
    const BUFWAIT = 23;
    const CPUMAP = 24;
    const CPUMAP_EXT = 25;
    const SET_EDM = 26;
    const GET_EDM = 27;
    const WRITETR_V3 = 28;
};

const KDBG = struct {
    const CLASSTYPE = 0x10000;
    const SUBCLSTYPE = 0x20000;
    const RANGETYPE = 0x40000;
    const TYPENONE = 0x80000;
    const VALCHECK = 0x00200000;
    const CLASS_OFFSET = 24;
    const SUBCLASS_OFFSET = 16;
    const CODE_OFFSET = 2;
    const CLASS_MASK = 0xff000000;
    const SUBCLASS_MASK = 0xff0000;
    const CODE_MASK = 0xfffc;
    const FUNC_MASK = 0x3;

    fn eventid(cclass: comptime_int, csubclass: comptime_int, ccode: comptime_int) comptime_int {
        return ((cclass & 0xff) << KDBG.CLASS_OFFSET) | ((csubclass & 0xff) << KDBG.SUBCLASS_OFFSET) | ((ccode & 0x3fff) << KDBG.CODE_OFFSET);
    }

    fn class(debugid: u32) u8 {
        return @intCast((debugid & KDBG.CLASS_MASK) >> KDBG.CLASS_OFFSET);
    }

    fn subclass(debugid: u32) u8 {
        return @intCast((debugid & KDBG.SUBCLASS_MASK) >> KDBG.SUBCLASS_OFFSET);
    }

    fn code(debugid: u32) u4 {
        return @intCast((debugid & KDBG.CODE_MASK) >> KDBG.CODE_OFFSET);
    }
};

const DBG_FUNC = struct {
    const START = 1;
    const END = 2;
    const NONE = 0;
};

const DBG = struct {
    const PERF = 37;
};

const PERF = struct {
    const KPC = 6;
    const KPC_DATA_THREAD = 8;
};

fn kdebug_reset() !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.REMOVE };
    try std.posix.sysctl(&name, null, null, null, 0);
}

fn kdebug_reinit() !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETUP };
    try std.posix.sysctl(&name, null, null, null, 0);
}

fn kdebug_setreg(kdr: *kd_regtype) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETREG };
    var size: usize = @sizeOf(kd_regtype);
    try std.posix.sysctl(&name, kdr, &size, null, 0);
}

fn kdebug_trace_setbuf(nbufs: usize) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.SETBUF, @intCast(nbufs) };
    try std.posix.sysctl(&name, null, null, null, 0);
}

fn kdebug_trace_read(buf: []kd_buf) !usize {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.READTR };
    var size = @sizeOf(kd_buf) * buf.len;
    try std.posix.sysctl(&name, @ptrCast(buf.ptr), &size, null, 0);
    return size;
}

fn kdebug_trace_enable(enable: bool) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.ENABLE, @intFromBool(enable) };
    try std.posix.sysctl(&name, null, null, null, 0);
}

const kbufinfo_t = struct {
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

fn kdebug_get_info(info: *kbufinfo_t) !void {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.GETBUF };
    var size: usize = @sizeOf(kbufinfo_t);
    try std.posix.sysctl(&name, info, &size, null, 0);
}

fn kdebug_wait(timeout_ms: usize) !bool {
    const name = [_]c_int{ CTL.KERN, KERN.KDEBUG, KERN_KD.BUFWAIT };
    var val: usize = timeout_ms;
    try std.posix.sysctl(&name, null, &val, null, 0);
    return val > 0;
}

fn kperf_lightweight_pet_set(enabled: bool) void {
    var as_int: u32 = @intFromBool(enabled);
    // TODO handle error
    _ = std.c.sysctlbyname("kperf.lightweight_pet", null, null, &as_int, @sizeOf(u32));
}

const kpep_db = opaque {};
const kpep_config = opaque {};

const kpc_config_t = u64;

const kd_regtype = extern struct {
    type: c_uint,
    value1: c_uint,
    value2: c_uint,
    value3: c_uint,
    value4: c_uint,

    const empty = kd_regtype{
        .type = 0,
        .value1 = 0,
        .value2 = 0,
        .value3 = 0,
        .value4 = 0,
    };
};

const kd_buf = extern struct {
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

const sample_period_ns = 1_000_000;

const KPC_CLASS = struct {
    const FIXED = 0;
    const CONFIGURABLE = 1;
    const FIXED_MASK = 1 << KPC_CLASS.FIXED;
    const CONFIGURABLE_MASK = 1 << KPC_CLASS.CONFIGURABLE;
};
const KPC_MAX_COUNTERS = 32;

const KPERF_SAMPLER = struct {
    const TH_INFO = 1 << 0;
    const TH_SNAPSHOT = 1 << 1;
    const KSTACK = 1 << 2;
    const USTACK = 1 << 3;
    const PMC_THREAD = 1 << 4;
    const PMC_CPU = 1 << 5;
    const PMC_CONFIG = 1 << 6;
    const MEMINFO = 1 << 7;
    const TH_SCHEDULING = 1 << 8;
    const TH_DISPATCH = 1 << 9;
    const TK_SNAPSHOT = 1 << 10;
    const SYS_MEM = 1 << 11;
    const TH_INSCYC = 1 << 12;
    const TK_INFO = 1 << 13;
};
const KPERF_ACTION_MAX = 32;
const KPERF_TIMER_MAX = 8;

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
    Canceled,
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
    // .{ .name = "branches", .aliases = .{ "INST_BRANCH", null } },
    .{ .name = "branch-misses", .aliases = .{ "BRANCH_MISPRED_NONSPEC", "BRANCH_MISPREDICT" } },
    .{ .name = "l1d-cache-misses-loads", .aliases = .{ "L1D_CACHE_MISS_LD", "L1D_CACHE_MISS_LD_NONSPEC" } },
    // .{ .name = "l1d-cache-misses-stores", .aliases = .{ "L1D_CACHE_MISS_ST", "L1D_CACHE_MISS_ST_NONSPEC" } },
};

const PerfEvent = struct {
    name: []const u8,
    ev: *kpep_event,
};

pub const Measurements = struct {
    duration: std.Io.Duration,
    peak_rss: usize,
    measurements: [perf_event_names.len]u64,

    const empty = Measurements{
        .duration = undefined,
        .peak_rss = 0,
        .measurements = undefined,
    };

    pub fn toSample(self: Measurements) Sample {
        return .{
            .wall_time = @intCast(self.duration.toNanoseconds()),
            .peak_rss = self.peak_rss,
            .cpu_cycles = self.measurements[0],
            .instructions = self.measurements[1],
            .branch_misses = self.measurements[2],
            .l1d_cache_misses_ld = self.measurements[3],
        };
    }
};

const ThreadCounters = struct {
    timestamp: u64,
    counters: [KPC_MAX_COUNTERS]u64,
};

pub const Sample = struct {
    wall_time: u64,
    cpu_cycles: u64,
    instructions: u64,
    branch_misses: u64,
    l1d_cache_misses_ld: u64,
    peak_rss: u64,

    pub fn lessThanContext(comptime field: []const u8) type {
        return struct {
            pub fn lessThan(
                _: void,
                lhs: Sample,
                rhs: Sample,
            ) bool {
                return @field(lhs, field) < @field(rhs, field);
            }
        };
    }
};

const UserInfo = struct {
    uid: std.c.uid_t,
    gid: std.c.gid_t,
};

pub const Perf = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    db: *kpep_db,
    user_info: ?UserInfo = null,
    config: *kpep_config,
    events: [perf_event_names.len]PerfEvent,
    classes: u32,
    // Registers array contains reg_count elements.
    registers: [KPC_MAX_COUNTERS]kpc_config_t,
    reg_count: usize,
    // Counter map contains events.len elements and NOT counter_count which may come as a surprise.
    counter_map: [KPC_MAX_COUNTERS]usize,
    counter_count: u32,
    measurements: ?Measurements = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ_map: std.process.Environ.Map) Error!Perf {
        // Once we set the performance counters, we need to unset them even when encountering a SIGINT, etc.
        // If we don't do that, the next time we run the program, the kernel will refuse to re-init
        // the counters until we clear them.
        // Register custom signal handlers that will reset the counters.
        const S = struct {
            fn handler(sig: std.posix.SIG, info: *const std.posix.siginfo_t, ctx_ptr: ?*anyopaque) callconv(.c) void {
                _ = sig;
                _ = info;
                _ = ctx_ptr;
                cleanupCounters() catch {};
                std.c._exit(1);
            }
        };
        var sa: std.posix.Sigaction = .{
            .handler = .{ .sigaction = &S.handler },
            .mask = std.posix.sigemptyset(),
            .flags = std.posix.SA.SIGINFO,
        };
        std.posix.sigaction(std.posix.SIG.ABRT, &sa, null);
        std.posix.sigaction(std.posix.SIG.SEGV, &sa, null);
        std.posix.sigaction(std.posix.SIG.INT, &sa, null);
        std.posix.sigaction(std.posix.SIG.TERM, &sa, null);

        // It is incredibly frustrating that we need to run this program as root in order to get access to
        // CPU performance counters. On Linux, everything is just so much saner...
        // Anyhow, this is problematic for any command we want to profile that writes to disk as then the created
        // artifact will use (uid,gid)=(0,0) of root. But there is a hack we can employ. It is not super pretty,
        // however, all we gotta do is set e[ug]id to the user's real values (the user who is invoking the profiler
        // with sudo). This will be best-effort in the sense that we will try to infer this from `SUDO_USER`.
        const user_info: ?UserInfo = if (environ_map.get("SUDO_USER")) |name| blk: {
            const name_c = try gpa.dupeZ(u8, name);
            defer gpa.free(name_c);
            const passwd = std.c.getpwnam(name_c) orelse break :blk null;
            break :blk .{ .uid = passwd.uid, .gid = passwd.gid };
        } else null;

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

        try kpc_error(kpc_set_counting(classes));
        try kpc_error(kpc_set_thread_counting(classes));

        _ = try io.sleep(.fromMicroseconds(1000), .awake);

        return Perf{
            .gpa = gpa,
            .io = io,
            .db = db,
            .user_info = user_info,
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
        kpc_error(kpc_force_all_ctrs_set(0)) catch {};
        kpc_error(kpc_set_counting(0)) catch {};
        kpc_error(kpc_set_thread_counting(0)) catch {};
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

    pub fn measure(perf: *Perf, argv: []const []const u8, w: *std.Io.Writer, discarded: *?usize) !std.process.Child.Term {
        _ = discarded;
        var arena_allocator = std.heap.ArenaAllocator.init(perf.gpa);
        defer arena_allocator.deinit();
        const arena = arena_allocator.allocator();

        var attr = try posix_spawn.Attr.init();
        defer attr.deinit();

        var actions = try posix_spawn.Actions.init();
        defer actions.deinit();

        // For some reason, we need to start with gid and then follow up with uid as otherwise
        // setting gid has no effect. Perhaps a bug in the XNU kernel and/or libSystem?
        if (perf.user_info) |user_info| {
            _ = std.c.setegid(user_info.gid);
            _ = std.c.seteuid(user_info.uid);
            std.debug.print("PARENT (uid,gid,euid,egid) = ({},{},{},{})\n", .{ std.c.getuid(), std.c.getgid(), std.c.geteuid(), std.c.getegid() });
        }

        const flags: std.c.POSIX_SPAWN = .{
            .START_SUSPENDED = true,
            .CLOEXEC_DEFAULT = true,
            .RESETIDS = false, // must be set to false so that our e[ug]id hack works
        };
        try attr.set(flags);

        const rc = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        const dev_null_fd: std.posix.fd_t = switch (std.posix.errno(rc)) {
            .SUCCESS => @intCast(rc),
            else => @panic("TODO"),
        };
        defer _ = std.c.close(dev_null_fd);

        var stderr_fds: [2]std.posix.fd_t = undefined;
        switch (std.posix.errno(std.c.pipe(&stderr_fds))) {
            .SUCCESS => {},
            else => @panic("TODO"),
        }
        defer {
            _ = std.c.close(stderr_fds[0]);
            _ = std.c.close(stderr_fds[1]);
        }

        try actions.inherit(std.posix.STDIN_FILENO);
        try actions.dup2(dev_null_fd, std.posix.STDOUT_FILENO);
        try actions.dup2(stderr_fds[1], std.posix.STDERR_FILENO);
        try actions.close(stderr_fds[0]);
        try actions.close(stderr_fds[1]);

        const argv_buf = try arena.allocSentinel(?[*:0]u8, argv.len, null);
        for (argv, argv_buf) |arg, *out_arg| out_arg.* = (try arena.dupeZ(u8, arg)).ptr;

        const pid = try posix_spawn.spawnp(argv[0], actions, attr, argv_buf, std.c.environ);
        std.debug.print("pid={d}\n", .{pid});

        if (perf.user_info != null) {
            _ = std.c.setegid(0);
            _ = std.c.seteuid(0);
        }

        const nbufs = 1_000_000;
        try setupCounters(pid, nbufs);
        defer cleanupCounters() catch |err| {
            std.debug.print("cleanup failed with error: {s}\n", .{@errorName(err)});
        };

        var kperf_samples: std.ArrayList(kd_buf) = try .initCapacity(arena, nbufs * 2);
        const kperf_tmp_buffer = try arena.alloc(kd_buf, nbufs);

        var rusage: std.posix.rusage = undefined;

        const mach_task = try posix_spawn.machTaskForPid(pid);

        const start = std.Io.Timestamp.now(perf.io, .awake);

        try mach_task.@"resume"();

        var buffer: [4096]u8 = undefined;
        var plist: [1]std.posix.pollfd = .{
            .{ .fd = stderr_fds[0], .events = std.posix.POLL.IN, .revents = undefined },
        };
        const events_len = try std.posix.poll(&plist, 1000);
        if (events_len > 0 and
            plist[0].revents & std.posix.POLL.IN == std.posix.POLL.IN)
        {
            const nread = try std.posix.read(stderr_fds[0], &buffer);
            try w.writeAll(buffer[0..nread]);
        }

        var res: posix_spawn.WaitResult = undefined;
        while (true) {
            // _ = try io.sleep(.fromMicroseconds(sample_period_ns / 1000 * 2), .awake);

            const tres = posix_spawn.wait4(pid, posix_spawn.WNOHANG, &rusage) catch |err| blk: {
                std.debug.print("err={any}\n", .{err});
                switch (err) {
                    error.Interrupted => break :blk null,
                    else => return err,
                }
            };
            std.debug.print("tres={any}\n", .{tres});

            // std.debug.print("HMM {any}\n", .{try kdebug_wait(100)});
            try kperf_samples.ensureUnusedCapacity(arena, nbufs);
            const count = try kdebug_trace_read(kperf_tmp_buffer);
            std.debug.print("read {d} raw samples\n", .{count});

            for (kperf_tmp_buffer[0..count]) |raw| {
                const debugid = raw.debugid;
                const class = KDBG.class(debugid);
                const subclass = KDBG.subclass(debugid);
                const code = KDBG.code(debugid);
                if (class != DBG.PERF and subclass != PERF.KPC and code != PERF.KPC_DATA_THREAD) continue;
                kperf_samples.appendAssumeCapacity(raw);
            }

            if (tres) |tr| {
                if (tr.pid == pid) {
                    res = tr;
                    break;
                }
            }
        }

        const duration = start.untilNow(perf.io, .awake);

        std.debug.print("total filtered samples: {d}\n", .{kperf_samples.items.len});

        var measurements: Measurements = .empty;
        measurements.duration = duration;
        measurements.peak_rss = @intCast(rusage.maxrss);

        var counters: [KPC_MAX_COUNTERS]u64 = undefined;
        var counters_per_thread: std.AutoHashMap(u64, struct { ?ThreadCounters, ?ThreadCounters }) = .init(arena);
        const exp_count = perf.counter_count;

        var raw_idx: usize = 0;
        while (raw_idx < kperf_samples.items.len) : (raw_idx += 1) {
            const raw = kperf_samples.items[raw_idx];

            const func = raw.debugid & KDBG.FUNC_MASK;
            if (func != DBG_FUNC.START) continue;

            const thread_id = raw.arg5;
            if (thread_id == 0) continue;

            @memset(&counters, 0);

            var count: usize = 0;
            counters[count] = raw.arg1;
            count += 1;
            counters[count] = raw.arg2;
            count += 1;
            counters[count] = raw.arg3;
            count += 1;
            counters[count] = raw.arg4;
            count += 1;

            if (count < exp_count) {
                while (raw_idx + 1 < kperf_samples.items.len and count < exp_count) : (raw_idx += 1) {
                    const raw2 = kperf_samples.items[raw_idx + 1];

                    const func2 = raw2.debugid & KDBG.FUNC_MASK;
                    if (func2 == DBG_FUNC.START) break;

                    const thread_id2 = raw2.arg5;
                    if (thread_id != thread_id2) break;

                    if (count < exp_count) {
                        counters[count] = raw2.arg1;
                        count += 1;
                    }
                    if (count < exp_count) {
                        counters[count] = raw2.arg2;
                        count += 1;
                    }
                    if (count < exp_count) {
                        counters[count] = raw2.arg3;
                        count += 1;
                    }
                    if (count < exp_count) {
                        counters[count] = raw2.arg4;
                        count += 1;
                    }
                }
            }

            if (count < exp_count) continue; // incomplete sample

            std.debug.print("count={d}, tid={d}, counters={any}\n", .{ count, thread_id, counters });

            const gop = try counters_per_thread.getOrPut(thread_id);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{ null, null };
            }
            const data = gop.value_ptr;
            if (data.@"0" == null) {
                const first = &data.@"0";
                first.* = .{ .timestamp = raw.timestamp, .counters = undefined };
                @memcpy(&first.*.?.counters, &counters);
            } else {
                const last = &data.@"1";
                last.* = .{ .timestamp = raw.timestamp, .counters = undefined };
                @memcpy(&last.*.?.counters, &counters);
            }
        }

        var total_counters: [KPC_MAX_COUNTERS]u64 = undefined;
        @memset(&total_counters, 0);

        var it = counters_per_thread.valueIterator();
        while (it.next()) |data| {
            const first = data.@"0" orelse continue;
            const last = data.@"1" orelse continue;
            if (first.timestamp == last.timestamp) continue;

            for (
                total_counters[0..perf.counter_count],
                first.counters[0..perf.counter_count],
                last.counters[0..perf.counter_count],
            ) |*total, fc, lc| {
                total.* += lc - fc;
            }
        }

        for (&measurements.measurements, 0..) |*measurement, idx| {
            const count = total_counters[perf.counter_map[idx]];
            measurement.* = count;
        }
        perf.measurements = measurements;

        return std.Io.Threaded.statusToTerm(@bitCast(res.status));
    }

    fn setupCounters(pid: std.posix.pid_t, buffer_size: usize) !void {
        const actionid: u32 = 1;
        const timerid: u32 = 1;
        const tick = kperf_ns_to_ticks(sample_period_ns);

        try kpc_error(kperf_action_count_set(KPERF_ACTION_MAX));
        try kpc_error(kperf_timer_count_set(KPERF_TIMER_MAX));
        try kpc_error(kperf_action_samplers_set(actionid, KPERF_SAMPLER.PMC_THREAD));
        try kpc_error(kperf_action_filter_set_by_pid(actionid, pid));
        try kpc_error(kperf_timer_period_set(actionid, tick));
        try kpc_error(kperf_timer_action_set(actionid, timerid));
        try kpc_error(kperf_timer_pet_set(timerid));

        kperf_lightweight_pet_set(true);

        try kpc_error(kperf_sample_set(1));

        try kdebug_reset();

        try kdebug_trace_setbuf(buffer_size);

        try kdebug_reinit();

        var kdr: kd_regtype = .empty;
        kdr.type = KDBG.VALCHECK;
        kdr.value1 = KDBG.eventid(DBG.PERF, PERF.KPC, PERF.KPC_DATA_THREAD);

        try kdebug_setreg(&kdr);
        try kdebug_trace_enable(true);

        var info: kbufinfo_t = undefined;
        try kdebug_get_info(&info);
        std.debug.print("info={any}\n", .{info});
    }

    fn cleanupCounters() !void {
        kperf_lightweight_pet_set(false);
        try kpc_error(kperf_sample_set(0));
        try kdebug_reset();
        try kdebug_trace_enable(false);
    }
};
