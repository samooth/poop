# Performance Optimizer Observation Platform

Stop flushing your performance down the drain.

**NOTE** This is a fork of Andrew Kelley's [poop](https://github.com/andrewrk/poop).

## Overview

This command line tool uses Linux's `perf_event_open` / macOS's kperf and kperfdata functionality to compare the performance of
multiple commands with a colorful terminal user interface.

![image](https://github.com/andrewrk/poop/assets/106511/6fc9d22b-f95b-46ce-8dc5-d5cecc77c226)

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
 --color <when>         (default: auto) color output mode
                            available options: 'auto', 'never', 'ansi'
 -f, --allow-failures   (default: false) compare performance if a non-zero exit code is returned
 --export-json <path>   write results as JSON to <path> (rewritten after each benchmark)
 --list-darwin-events   (Darwin-only) lists available CPU performance counters events

```

On macOS, due to the fact we need to resort to private frameworks and talk to the kernel directly to setup the CPU
counters, you need to use `sudo` and as far as I know there is no way around this (or at least I haven't found any).
However, to minimise the fallout of running your commands with `sudo`, `poop` will try its best to set the effective
uid/gid to your user's so that a measured command such as `zig build-exe hello.zig` produces artifacts as your user
and not as root.

## Building from Source

Tested with [Zig](https://ziglang.org/) `0.16.0` and `0.17.0`.

```
zig build
zig build test
```

## Comparison with Hyperfine

Poop (so far) is brand new, whereas
[Hyperfine](https://github.com/sharkdp/hyperfine) is a mature project with more
configuration options and generally more polish.

However, poop does report peak memory usage as well as 5 other hardware
counters, which I personally find useful when doing performance testing. Hey,
maybe it will inspire the Hyperfine maintainers to add the extra data points!

Poop does not support running the commands in a shell. This has the upside of
not including shell spawning noise in the data points collected, and the
downside of not supporting strings inside the commands. Hyperfine by default
runs the commands in a shell, with command line options to disable this.

Poop treats the first command as a reference and the subsequent ones relative
to it, giving the user the choice of the meaning of the coloring of the deltas.
Hyperfine by default prints the wall-clock-fastest command first, with a command
line option to select a different reference command explicitly.

While Hyperfine is cross-platform, Poop supports Linux and macOS only.
