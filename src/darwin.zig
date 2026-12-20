//! Measuring CPU performance on macOS is done via private frameworks kperf and kperfdata.
//! Additionally, the kernel enforces root permissions while doing so.
//!
//! The code is based on the following two sources:
//! [ibireme/kpc_demo.c](https://gist.github.com/ibireme/173517c208c7dc333ba962c1f0d67d12)
//! [tmcgilchrist/mperf](https://github.com/tmcgilchrist/mperf)
const std = @import("std");
const kperf = @import("darwin/kperf.zig");
const posix_spawn = @import("darwin/posix_spawn.zig");
const main = @import("main.zig");
const Sample = main.Sample;

const Error = kperf.Error;

/// This backend measures every metric.
pub fn supports(comptime metric: []const u8) bool {
    _ = metric;
    return true;
}

const kpep_config = kperf.kpep_config;
const kpep_db = kperf.kpep_db;
const kpep_event = kperf.kpep_event;
const kpep_error = kperf.kpep_error;
const kpep_db_create = kperf.kpep_db_create;
const kpep_db_free = kperf.kpep_db_free;
const kpep_config_create = kperf.kpep_config_create;
const kpep_config_free = kperf.kpep_config_free;

const kpc_error = kperf.kpc_error;
const kpc_config_t = kperf.kpc_config_t;
const kpc_force_all_ctrs_get = kperf.kpc_force_all_ctrs_get;
const kpc_force_all_ctrs_set = kperf.kpc_force_all_ctrs_set;
const kpc_set_counting = kperf.kpc_set_counting;
const kpc_set_thread_counting = kperf.kpc_set_thread_counting;

const kd_buf = kperf.kd_buf;

const DBG = kperf.DBG;
const DBG_FUNC = kperf.DBG_FUNC;
const KDBG = kperf.KDBG;
const KPC_MAX_COUNTERS = kperf.KPC_MAX_COUNTERS;
const PERF = kperf.PERF;
const KPERF_ACTION_MAX = kperf.KPERF_ACTION_MAX;
const KPERF_TIMER_MAX = kperf.KPERF_TIMER_MAX;
const KPERF_SAMPLER = kperf.KPERF_SAMPLER;

const sample_period_ns = 1_000_000;
const sample_period_us = sample_period_ns / 1000;

const PerfEventName = struct {
    name: [:0]const u8,
    aliases: [3]?[:0]const u8,
};

const perf_event_names = [_]PerfEventName{
    .{ .name = "cycles", .aliases = .{ "ARM_CPU_CYCLE", "CORE_ACTIVE_CYCLE", "FIXED_CYCLES" } },
    .{ .name = "instructions", .aliases = .{ "ARM_INST_RETIRED", "INST_ALL", "FIXED_INSTRUCTIONS" } },
    .{ .name = "cache-references", .aliases = .{ "ARM_L1D_CACHE", null, null } },
    .{ .name = "cache-misses", .aliases = .{ "ARM_L1D_CACHE_REFILL", "L1D_CACHE_MISS_LD", "L1D_CACHE_MISS_LD_NONSPEC" } },
    .{ .name = "branch-misses", .aliases = .{ "ARM_BR_MIS_PRED", "BRANCH_MISPRED_NONSPEC", "BRANCH_MISPREDICT" } },
};

const PerfEvent = struct {
    name: []const u8,
    ev: *kpep_event,
};

const ThreadCounters = struct {
    timestamp: u64,
    counters: [KPC_MAX_COUNTERS]u64,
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
    sample: Sample = undefined,

    pub fn countersAvailable(perf: Perf) bool {
        _ = perf;
        return true;
    }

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
            const name_c = try gpa.dupeSentinel(u8, name, 0);
            defer gpa.free(name_c);
            const passwd = std.c.getpwnam(name_c) orelse break :blk null;
            break :blk .{ .uid = passwd.uid, .gid = passwd.gid };
        } else null;

        var force_attrs: c_int = 0;
        const force_attrs_result = kpc_force_all_ctrs_get(&force_attrs);
        if (force_attrs_result != 0) {
            // Not necessarily just "not root": SIP, a VM without PMU access
            // or an unsupported CPU configuration fail the same way.
            std.debug.print(
                "kpc_force_all_ctrs_get failed with {d}: the CPU counters need root and may also be unavailable under SIP or in a VM\n",
                .{force_attrs_result},
            );
            return error.RootPermissionRequired;
        }

        var db_ptr: ?*kpep_db = null;
        try kpep_error(kpep_db_create(null, &db_ptr));
        const db = db_ptr.?;

        var config_ptr: ?*kpep_config = null;
        try kpep_error(kpep_config_create(db, &config_ptr));
        const config = config_ptr.?;

        try kpep_error(kperf.kpep_config_force_counters(config));

        var events: [perf_event_names.len]PerfEvent = undefined;
        for (perf_event_names, &events) |event_name, *out| {
            out.* = try addEvent(db, config, event_name);
        }

        var classes: u32 = 0;
        var reg_count: usize = 0;
        var registers: [KPC_MAX_COUNTERS]kpc_config_t = undefined;
        var counter_map: [KPC_MAX_COUNTERS]usize = undefined;

        try kpep_error(kperf.kpep_config_kpc_classes(config, &classes));
        try kpep_error(kperf.kpep_config_kpc_count(config, &reg_count));
        try kpep_error(kperf.kpep_config_kpc_map(config, &counter_map, counter_map.len * @sizeOf(usize)));
        try kpep_error(kperf.kpep_config_kpc(config, &registers, registers.len * @sizeOf(kpc_config_t)));

        try kperf.kpc_error(kpc_force_all_ctrs_set(1));

        if (classes & kperf.KPC_CLASS.CONFIGURABLE_MASK != 0 and reg_count > 0) {
            try kperf.kpc_error(kperf.kpc_set_config(classes, &registers));
        }

        const counter_count = kperf.kpc_get_counter_count(classes);

        try kpc_error(kpc_set_counting(classes));
        try kpc_error(kpc_set_thread_counting(classes));

        // Wait for the kernel to set up initialize CPU counters
        _ = try io.sleep(.fromMicroseconds(sample_period_us), .awake);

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

    fn addEvent(db: *kpep_db, config: *kpep_config, event_name: PerfEventName) Error!PerfEvent {
        var ev: ?*kpep_event = null;
        var event = for (event_name.aliases) |maybe_name| {
            if (maybe_name) |name| {
                kpep_error(kperf.kpep_db_event(db, name.ptr, &ev)) catch continue;
                if (ev) |v| break PerfEvent{ .name = event_name.name, .ev = v };
            }
        } else return error.EventNotFound;

        var err: u32 = 0;
        try kpep_error(kperf.kpep_config_add_event(config, &event.ev, 0, &err));

        return event;
    }

    pub fn measure(
        perf: *Perf,
        argv: []const []const u8,
        w: *std.Io.Writer,
        discarded: *?usize,
        options: main.RunOptions,
    ) !std.process.Child.Term {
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
        }

        const flags: std.c.POSIX_SPAWN = .{
            .START_SUSPENDED = true,
            .CLOEXEC_DEFAULT = true,
            .RESETIDS = false, // must be set to false so that our e[ug]id hack works
        };
        try attr.set(flags);

        const dev_null_fd = try getDevNullFd();
        defer _ = std.c.close(dev_null_fd);

        // Files for --input/--output are opened here and duplicated into the
        // child, so they can be closed when this function returns.
        var stdin_file: ?std.Io.File = null;
        defer if (stdin_file) |file| file.close(perf.io);
        var stdout_file: ?std.Io.File = null;
        defer if (stdout_file) |file| file.close(perf.io);

        switch (options.input) {
            .inherit => try actions.inherit(std.posix.STDIN_FILENO),
            .ignore => try actions.dup2(dev_null_fd, std.posix.STDIN_FILENO),
            .file => |path| {
                const file = try std.Io.Dir.cwd().openFile(perf.io, path, .{});
                stdin_file = file;
                try actions.dup2(file.handle, std.posix.STDIN_FILENO);
            },
        }
        switch (options.output) {
            .ignore => try actions.dup2(dev_null_fd, std.posix.STDOUT_FILENO),
            .inherit => try actions.inherit(std.posix.STDOUT_FILENO),
            .file => |path| {
                const file = try std.Io.Dir.cwd().createFile(perf.io, path, .{});
                stdout_file = file;
                try actions.dup2(file.handle, std.posix.STDOUT_FILENO);
            },
        }

        const stderr_is_pipe = !options.inherit_stderr;
        var stderr_fds: [2]std.posix.fd_t = undefined;
        if (stderr_is_pipe) {
            switch (std.posix.errno(std.c.pipe(&stderr_fds))) {
                .SUCCESS => {},
                else => @panic("TODO"),
            }
            try actions.dup2(stderr_fds[1], std.posix.STDERR_FILENO);
            try actions.close(stderr_fds[0]);
            try actions.close(stderr_fds[1]);
        } else {
            try actions.inherit(std.posix.STDERR_FILENO);
        }
        defer {
            if (stderr_is_pipe) {
                _ = std.c.close(stderr_fds[0]);
                _ = std.c.close(stderr_fds[1]);
            }
        }

        const argv_buf = try arena.allocSentinel(?[*:0]u8, argv.len, null);
        for (argv, argv_buf) |arg, *out_arg| out_arg.* = (try arena.dupeSentinel(u8, arg, 0)).ptr;

        const envp: ?[*:null]?[*:0]u8 = if (options.environ_map) |map| blk: {
            const entries = try arena.allocSentinel(?[*:0]u8, map.count(), null);
            var it = map.iterator();
            var i: usize = 0;
            while (it.next()) |entry| : (i += 1) {
                entries[i] = (try std.fmt.allocPrintSentinel(arena, "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* }, 0)).ptr;
            }
            break :blk entries;
        } else std.c.environ;

        const pid = try posix_spawn.spawnp(argv[0], actions, attr, argv_buf, envp);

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

        try std.posix.kill(pid, std.c.SIG.CONT); // resume running child process

        const start = std.Io.Timestamp.now(perf.io, .awake);

        if (stderr_is_pipe) {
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
        }

        var term: std.process.Child.Term = undefined;
        while (true) {
            const res = try posix_spawn.wait4(pid, posix_spawn.WNOHANG, &rusage);
            term = res.term;

            try kperf_samples.ensureUnusedCapacity(arena, nbufs);
            const count = try kperf.kdebug_trace_read(kperf_tmp_buffer);

            for (kperf_tmp_buffer[0..count]) |raw| {
                const debugid = raw.debugid;
                const class = KDBG.class(debugid);
                const subclass = KDBG.subclass(debugid);
                const code = KDBG.code(debugid);
                if (class != DBG.PERF and subclass != PERF.KPC and code != PERF.KPC_DATA_THREAD) continue;
                kperf_samples.appendAssumeCapacity(raw);
            }

            if (res.pid != 0) break;

            _ = try perf.io.sleep(.fromMicroseconds(sample_period_us * 2), .awake);
        }

        const duration = start.untilNow(perf.io, .awake);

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

        const cpu = main.cpuTimes(rusage);

        perf.sample = .{
            .wall_time = @intCast(duration.toNanoseconds()),
            .user_time = cpu.user,
            .system_time = cpu.system,
            .cpu_time = cpu.total,
            .peak_rss = @intCast(rusage.maxrss),
            .cpu_cycles = total_counters[perf.counter_map[0]],
            .instructions = total_counters[perf.counter_map[1]],
            .cache_references = total_counters[perf.counter_map[2]],
            .cache_misses = total_counters[perf.counter_map[3]],
            .branch_misses = total_counters[perf.counter_map[4]],
        };

        return term;
    }

    fn setupCounters(pid: std.posix.pid_t, buffer_size: usize) !void {
        const actionid: u32 = 1;
        const timerid: u32 = 1;
        const tick = kperf.kperf_ns_to_ticks(sample_period_ns);

        try kpc_error(kperf.kperf_action_count_set(KPERF_ACTION_MAX));
        try kpc_error(kperf.kperf_timer_count_set(KPERF_TIMER_MAX));
        try kpc_error(kperf.kperf_action_samplers_set(actionid, KPERF_SAMPLER.PMC_THREAD));
        try kpc_error(kperf.kperf_action_filter_set_by_pid(actionid, pid));
        try kpc_error(kperf.kperf_timer_period_set(actionid, tick));
        try kpc_error(kperf.kperf_timer_action_set(actionid, timerid));
        try kpc_error(kperf.kperf_timer_pet_set(timerid));

        kperf.kperf_lightweight_pet_set(true);
        try kpc_error(kperf.kperf_sample_set(1));
        try kperf.kdebug_reset();
        try kperf.kdebug_trace_setbuf(buffer_size);
        try kperf.kdebug_reinit();

        var kdr: kperf.kd_regtype = .empty;
        kdr.type = KDBG.VALCHECK;
        kdr.value1 = KDBG.eventid(DBG.PERF, PERF.KPC, PERF.KPC_DATA_THREAD);

        try kperf.kdebug_setreg(&kdr);
        try kperf.kdebug_trace_enable(true);
    }

    fn cleanupCounters() !void {
        kperf.kperf_lightweight_pet_set(false);
        try kpc_error(kperf.kperf_sample_set(0));
        try kperf.kdebug_reset();
        try kperf.kdebug_trace_enable(false);
    }
};

fn getDevNullFd() !std.posix.fd_t {
    while (true) {
        const rc = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        switch (std.posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            .ACCES => return error.AccessDenied,
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NODEV => return error.NoDevice,
            .NOENT => return error.FileNotFound,
            .NOMEM => return error.SystemResources,
            .PERM => return error.PermissionDenied,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub fn listAvailableEvents(arena: std.mem.Allocator) void {
    listAvailableEventsImpl(arena) catch |err| {
        std.debug.print("could not list available CPU performance counters events: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn listAvailableEventsImpl(arena: std.mem.Allocator) Error!void {
    var db_ptr: ?*kpep_db = null;
    try kpep_error(kpep_db_create(null, &db_ptr));
    const db = db_ptr orelse return error.DbNotFound;
    const db_int: *kperf.kpep_db_internal = @ptrCast(@alignCast(db));

    var events_count: usize = 0;
    try kpep_error(kperf.kpep_db_events_count(db, &events_count));

    const events = try arena.alloc(?*const kpep_event, events_count);
    try kpep_error(kperf.kpep_db_events(db, events.ptr, events.len * @sizeOf(*kpep_event)));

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
