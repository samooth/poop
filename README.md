# Performance Optimizer Observation Platform

[![ci](https://github.com/samooth/poop/actions/workflows/ci.yml/badge.svg)](https://github.com/samooth/poop/actions/workflows/ci.yml)

English · [Español](README.es.md) · [Français](README.fr.md) · [中文](README.zh.md)

Stop flushing your performance down the drain.

**NOTE** This is a fork of Andrew Kelley's [poop](https://github.com/andrewrk/poop).

## Overview

This command line tool uses Linux's `perf_event_open` / macOS's kperf and kperfdata functionality to
compare the performance of multiple commands with a colorful terminal user interface. On other
platforms (e.g. Windows) it falls back to wall-clock time, CPU time and peak memory, as hardware
counters need a kernel driver or ETW there.

If the kernel refuses access to the hardware counters (containers, a restrictive
`perf_event_paranoid`, a CPU without those events…), poop prints a warning and keeps benchmarking
with the remaining metrics.

```
Benchmark 1 (71 runs): /bin/sleep 0.02
  measurement        mean ± σ                       delta
  wall_time          21.4ms ± 85.2us               0%
  user_time           172us ±  412us               0%
  system_time         986us ±  415us               0%
  cpu_time           1.16ms ± 77.9us               0%
  peak_rss           2.35MB ± 3.97KB               0%
  cpu_cycles          550K  ± 77.0K                0%
  instructions        319K  ± 57.3                 0%
  cache_references   24.9K  ±  578                 0%
  cache_misses       8.57K  ±  275                 0%
  branch_misses      4.71K  ±  130                 0%
Benchmark 2 (132 runs): /bin/sleep 0.01
  measurement        mean ± σ                       delta
  wall_time          11.4ms ±  124us               ⚡- 46.7% ±  0.2%
  user_time           396us ±  544us               💩+129.7% ± 84.2%
  system_time         752us ±  538us               ⚡- 23.7% ± 14.6%
  cpu_time           1.15ms ± 95.1us                 -  0.9% ±  2.2%
  peak_rss           2.35MB ± 3.96KB                 -  0.0% ±  0.0%
  cpu_cycles          547K  ± 87.5K                  -  0.6% ±  4.4%
  instructions        319K  ± 83.0                   +  0.0% ±  0.0%
  cache_references   24.9K  ±  726                   -  0.1% ±  0.8%
  cache_misses       8.63K  ±  342                   +  0.7% ±  1.1%
  branch_misses      4.68K  ±  161                   -  0.7% ±  0.9%
```

## Install

Prebuilt archives for every supported platform are on the
[releases page](https://github.com/samooth/poop/releases): Linux (x86,
x86_64, aarch64, riscv64), macOS (aarch64) and Windows (x86_64). Each archive
contains the `poop` binary, the man page and the translated readmes.

Building from source with `zig build` also installs the man page and the shell
completions (see [Building from Source](#building-from-source)).

## Usage

```
Usage: poop [options] <command1> ... <commandN>

Compares the performance of the provided commands.

Options:
 -d, --duration <ms>    (default: 5000) how long to repeatedly sample each command
 -r, --runs <n>         run each command exactly n times (disables duration-based sampling)
 --min-runs <n>         (default: 3) minimum samples per command
 --max-runs <n>         (default: 10000) maximum samples per command
 -w, --warmup <n>       (default: 0) unmeasured runs before sampling (e.g. to warm caches)
 -P, --parameter-scan <var> <min> <max>
                        benchmark {var} from min to max; repeat to combine parameters
 -D, --parameter-step-size <n>
                        (default: 1) step for --parameter-scan
 -L, --parameter-list <var> <a,b,c>
                        benchmark {var} for each comma-separated value
 --color <when>         (default: auto) color output mode
                            available options: 'auto', 'never', 'ansi'
 --style <type>         (default: auto) output style: 'auto', 'basic', 'full',
                        'nocolor', 'color' or 'none' (no report)
 -f, --allow-failures   (default: false) compare performance if a non-zero exit code is returned
 -i, --ignore-failure[=codes]
                        like -f, or only ignore the comma-separated exit codes
 -n, --command-name <name>
                        label for the commands (once for all, or once per command)
 --output <where>       measured command output: 'null' (default), 'inherit' or a file path
 --show-output          show the measured command output (stdout and stderr)
 --input <where>        measured command input: 'inherit' (default), 'null' or a file path
 --env <NAME=VALUE>     set an environment variable for the measured command
 --export-json <path>   write results as JSON to <path> (rewritten after each benchmark)
 --export-csv <path>    write one CSV row per command and metric
 --export-markdown <path>
                        write a Markdown table of wall-clock results
 --export-asciidoc <path>
                        write an AsciiDoc table of wall-clock results
 --export-orgmode <path>
                        write an org-mode table of wall-clock results
 --setup <cmd>          run cmd once before the runs of each command
 --prepare <cmd>        run cmd before every (warmup and measured) execution
 --conclude <cmd>       run cmd after every (warmup and measured) execution
 --cleanup <cmd>        run cmd once after the runs of each command
                            hooks run through the platform shell, e.g.
                            --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches'
 --list-darwin-events   (Darwin-only) lists available CPU performance counters events
 -h, --help             print this help
 -V, --version          print the version

```

On macOS, due to the fact we need to resort to private frameworks and talk to the kernel directly to
setup the CPU counters, you need to use `sudo` and as far as I know there is no way around this (or
at least I haven't found any). However, to minimise the fallout of running your commands with
`sudo`, `poop` will try its best to set the effective uid/gid to your user's so that a measured
command such as `zig build-exe hello.zig` produces artifacts as your user and not as root.

Without `sudo` (or when the counters are unavailable), poop falls back to
wall-clock time, CPU time and memory.

## Measurement

Runs of the different commands are interleaved, so drift in load or
temperature affects all of them equally. `--duration` measures each command's
own runs: hook time and the time spent on the other commands do not count
towards it.

## Exports

`--export-json <path>` writes the results of every finished benchmark to a JSON
document. The file is rewritten after each benchmark, so the results of earlier
commands survive a later failure.

```json
{
  "version": 1,
  "results": [
    {
      "command": "zig build-exe hello.zig",
      "argv": ["zig", "build-exe", "hello.zig"],
      "sample_count": 123,
      "measurements": {
        "wall_time": {
          "unit": "nanoseconds",
          "mean": 1234567.8, "std_dev": 34567.8,
          "min": 1200000, "q1": 1220000, "median": 1230000,
          "q3": 1240000, "max": 1300000,
          "outliers": 1, "sample_count": 123
        }
      },
      "samples": [
        {
          "wall_time": 1200000, "user_time": 900000, "system_time": 200000,
          "cpu_time": 1100000, "cpu_cycles": 100, "instructions": 50,
          "cache_references": 10, "cache_misses": 2, "branch_misses": 1,
          "peak_rss": 4096
        }
      ]
    }
  ]
}
```

The document carries a schema `version`; each result also includes its `name` (from
`--command-name`) and `parameters` (from `-P`/`-L`) when set.

`measurements` holds the summary statistics per metric (the example omits the
other nine entries for brevity) and states each unit. Metrics the platform cannot
measure are omitted. Raw `samples` keep their run order and use base units:
`wall_time` in nanoseconds, `peak_rss` in bytes and the rest are event counts.

`--export-csv <path>` writes a long-format CSV (one row per command and metric, base units; metrics
the environment cannot provide keep their row with `available=false` and empty values) and
`--export-markdown <path>` a Markdown table with the wall-clock statistics relative to the first
command. `--export-asciidoc <path>` and `--export-orgmode <path>` write the same table in those
formats. All exports are rewritten after each benchmark, like the JSON document.

## Statistics

Each metric reports the mean ± sample standard deviation, linearly
interpolated quartiles and median, min/max, and the number of outliers: values
whose modified Z-score `0.6745 * |x - median| / MAD` exceeds 3.5. Deltas
against the first command come with a 95% confidence interval (Student's t) and
are only marked (⚡/💩) when the whole interval lies beyond ±1%.

## Compact layout

On terminals narrower than the full table (~146 columns) the report drops the
`min … max` and `outliers` columns; piped output keeps the full layout.

## Warnings

After each benchmark, poop may print hints to stderr: when the first run looks
like a cold-start outlier, when the command takes under 5 ms (process startup
dominates the measurement), or when runs exited non-zero and were ignored with
`-f`/`-i`.

## Parameter sweeps

`-P`/`--parameter-scan <var> <min> <max>` (with `-D <step>`) and
`-L`/`--parameter-list <var> <a,b,c>` replace `{var}` in the commands and
benchmark every combination. Both can be repeated to form the cartesian product:

```sh
poop -P threads 1 8 -D 1 'make -j {threads}'
poop -L opt -O0,-O1,-O2,-O3 'zig build-exe main.zig {opt}'
poop -P size 16 64 -D 16 -L align 1,2 'my-bench {size} {align}'
```

The first expanded command is the reference for the deltas.

## Hooks

Four options run extra commands around the benchmarked command:

- `--setup <cmd>` once before the runs of each command,
- `--prepare <cmd>` before every (warmup and measured) execution,
- `--conclude <cmd>` after every (warmup and measured) execution,
- `--cleanup <cmd>` once after the runs of each command, also on failure.

Hooks run through the platform shell (`sh -c` on Unix, `cmd /C` on Windows),
unlike the benchmarked command, so they can use redirections and chaining. Each
hook can be given once (applies to every command) or once per command, and
`{var}` placeholders from `-P`/`-L` are substituted in them. A failing hook
aborts the run. Their time counts towards `--duration` but never enters the
statistics. Example benchmarking with cold filesystem caches:

```sh
sudo poop --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches' 'grep -R TODO src'
```

## Building from source

Tested with [Zig](https://ziglang.org/) `0.16.0` and `0.17.0`.

```
zig build
zig build test
```

`zig build` also installs the `poop` man page and the bash, zsh and fish
completions under the chosen prefix.

### Android

Cross-compiling for Android needs the NDK, which provides bionic. Point Zig at
it with a small libc description file. The API level in `crt_dir` must match the
target (Zig defaults to 29; pass e.g. `-Dtarget=aarch64-linux-android.30` to
change it):

```sh
NDK=/path/to/android-ndk
ARCH=aarch64 # or x86_64
API=29
# darwin-x86_64 instead of linux-x86_64 on macOS hosts
SR=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot
cat > android-libc.txt <<EOF
include_dir=$SR/usr/include
sys_include_dir=$SR/usr/include
crt_dir=$SR/usr/lib/$ARCH-linux-android/$API
msvc_lib_dir=
kernel32_lib_dir=
gcc_dir=$SR/usr/lib/$ARCH-linux-android/$API
cc_dir=$SR/usr/lib/$ARCH-linux-android/$API
darwin_sdk_dir=
EOF
zig build -Dtarget=$ARCH-linux-android --libc android-libc.txt
```

(`gcc_dir` is read by Zig 0.16, `cc_dir` by 0.17; each ignores the other's key.)

## Comparison with Hyperfine

Poop (so far) is brand new, whereas
[Hyperfine](https://github.com/sharkdp/hyperfine) is a mature project with more
configuration options and generally more polish.

Poop reports wall-clock and CPU time (user/system), peak memory usage and 5
hardware counters per run.
Hyperfine 2.0 also supports hardware counters, but only on Linux (and just
cycles and instructions on macOS), whereas poop reads them through
`perf_event_open` on Linux and kperf/kperfdata on macOS.

Poop does not support running the commands in a shell. This has the upside of
not including shell spawning noise in the data points collected, and the
downside of not supporting shell syntax inside the commands. Hyperfine runs
commands directly by default too, with an option (`-S`) to enable a shell.

Poop treats the first command as a reference and the subsequent ones relative
to it, and estimates a 95% confidence interval for each delta, marking only the
statistically significant changes. Hyperfine also uses the first command as the
reference, but reports plain percentage changes without a confidence interval.

Poop runs on Linux, macOS and Windows (hardware counters are only available on Linux and macOS). On
Android the sandbox blocks `perf_event_open`, so hardware counters are unavailable there; wall-clock
time, CPU time and memory are still reported.

## License

MIT, see [LICENSE](LICENSE).
