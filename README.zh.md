# Performance Optimizer Observation Platform

[![ci](https://github.com/samooth/poop/actions/workflows/ci.yml/badge.svg)](https://github.com/samooth/poop/actions/workflows/ci.yml)

[English](README.md) · [Español](README.es.md) · [Français](README.fr.md) · 中文

别再把性能冲进下水道。

**注意** 这是 Andrew Kelley 的 [poop](https://github.com/andrewrk/poop) 的 fork。

## 概述

这个命令行工具使用 Linux 的 `perf_event_open` / macOS 的 kperf 和 kperfdata 功能，通过彩色终端界面比较多个命令的
性能。在其他平台（例如 Windows）上，它会退回测量实际耗时、CPU 时间和峰值内存，因为在那些平台上硬件计数器需要内核
驱动或 ETW。

如果内核拒绝访问硬件计数器（容器、限制性的 `perf_event_paranoid`、不支持这些事件的 CPU……），poop 会打印警告，并用
其余指标继续基准测试。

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

## 安装

在 [releases 页面](https://github.com/samooth/poop/releases) 提供了所有受支持平台的预编译包：
Linux（x86、x86_64、aarch64、riscv64）、macOS（aarch64）和 Windows（x86_64）。每个包包含
`poop` 可执行文件、man 手册页和翻译后的 README。

用 `zig build` 从源码构建还会安装 man 手册页和 shell 补全脚本（见[从源码构建](#从源码构建)）。

## 用法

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

在 macOS 上，由于需要借助私有框架并直接与内核交互来配置 CPU 计数器，你必须使用 `sudo`；据我所知没有别的办法
（至少我没找到）。不过，为了尽量减少用 `sudo` 运行命令的影响，`poop` 会尽力把有效 uid/gid 设置成你的用户，这样被测量
的命令（例如 `zig build-exe hello.zig`）会以你的用户而不是 root 生成产物。

在没有 `sudo`（或计数器不可用）时，poop 会退回测量实际耗时、CPU 时间和内存。

## 测量

不同命令的运行是交替进行的，因此负载或温度漂移对它们的影响相同。`--duration` 只统计每个命令自己的运行时间，钩子和其他命令占用的时间不计入其中。

## 导出

`--export-json <path>` 把每个完成的基准测试结果写入一个 JSON 文档。每次基准测试后都会重写该文件，因此之前命令的
结果不会因为后来的失败而丢失。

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

文档带有模式 `version`；每个结果在存在时还包含 `name`（来自 `--command-name`）和 `parameters`（来自 `-P`/`-L`）。

`measurements` 保存每个指标的汇总统计（示例为简洁起见省略了另外九项），并标明单位。平台无法测量的指标会被省略。
原始 `samples` 保持运行顺序并使用基本单位：`wall_time` 为纳秒，`peak_rss` 为字节，其余为事件计数。

`--export-csv <path>` 写出长格式 CSV（每个命令和指标一行，基本单位；环境无法提供的指标保留其行，带有 `available=false` 和空值），`--export-markdown <path>` 写出一个
Markdown 表格，包含相对于第一个命令的实际耗时统计。`--export-asciidoc <path>` 和 `--export-orgmode <path>` 以这些格式写出相同的表格。所有导出都和 JSON 文档一样在每次基准测试后重写。

## 统计

每个指标显示均值 ± 样本标准差、线性插值的四分位数和中位数、最小值/最大值，以及离群值数量：修改后的 z 分数
`0.6745 * |x - median| / MAD` 超过 3.5 的值。相对于第一个命令的差值带有 95% 置信区间（Student t 分布），只有当整个
区间都超出 ±1% 时才会标记（⚡/💩）。

## 紧凑布局

在比完整表格（约 146 列）更窄的终端上，报告会省略 `min … max` 和 `outliers` 列；通过管道输出时保留完整布局。

## 警告

每次基准测试后，poop 可能向 stderr 打印提示：第一次运行看起来像冷启动离群值时、命令耗时低于 5 ms（进程启动占主导）
时，或有以非零退出码结束并被 `-f`/`-i` 忽略的运行。

## 参数扫描

`-P`/`--parameter-scan <var> <min> <max>`（配合 `-D <step>`）和 `-L`/`--parameter-list <var> <a,b,c>` 会替换命令中的
`{var}` 并测量每种组合。两者都可以重复使用以形成笛卡尔积：

```sh
poop -P threads 1 8 -D 1 'make -j {threads}'
poop -L opt -O0,-O1,-O2,-O3 'zig build-exe main.zig {opt}'
poop -P size 16 64 -D 16 -L align 1,2 'my-bench {size} {align}'
```

第一个展开的命令是差值的参考。

## 钩子

四个选项在被测命令前后执行额外命令：

- `--setup <cmd>` 每个命令的运行之前执行一次，
- `--prepare <cmd>` 每次执行（预热和测量）之前执行，
- `--conclude <cmd>` 每次执行（预热和测量）之后执行，
- `--cleanup <cmd>` 每个命令的运行之后执行一次，失败时也会执行。

与被执行命令不同，钩子通过平台 shell 运行（Unix 上 `sh -c`，Windows 上 `cmd /C`），因此可以使用重定向和串联。
每个钩子可以指定一次（适用于所有命令）或每个命令一次，其中的 `-P`/`-L` 占位符 `{var}` 会被替换。钩子失败会中止运行。
它们的时间计入 `--duration`，但从不进入统计。使用冷文件系统缓存测量的示例：

```sh
sudo poop --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches' 'grep -R TODO src'
```

## 从源码构建

已用 [Zig](https://ziglang.org/) `0.16.0` 和 `0.17.0` 测试。

```
zig build
zig build test
```

`zig build` 还会在指定前缀下安装 `poop` 的 man 手册页以及 bash、zsh 和 fish 补全脚本。

### Android

Android 交叉编译需要 NDK（提供 bionic）。通过一个小的 libc 描述文件告诉 Zig 它的位置。`crt_dir` 中的 API 级别必须
与目标一致（Zig 默认 29；可传入例如 `-Dtarget=aarch64-linux-android.30` 来更改）：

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

（`gcc_dir` 由 Zig 0.16 读取，`cc_dir` 由 0.17 读取；每个版本忽略另一个的键。）

## 与 Hyperfine 的比较

Poop（目前）是全新的项目，而 [Hyperfine](https://github.com/sharkdp/hyperfine) 是一个成熟项目，有更多配置选项，通常
也更完善。

Poop 每次运行报告实际耗时和 CPU 时间（user/system）、峰值内存以及 5 个硬件计数器。Hyperfine 2.0 也支持硬件计数器，
但仅在 Linux 上（macOS 上只有周期和指令），而 poop 在 Linux 上通过 `perf_event_open`、在 macOS 上通过 kperf/kperfdata
读取。

Poop 不支持在 shell 中运行命令。好处是采集的数据不包含 shell 启动噪声，坏处是不支持命令中的 shell 语法。Hyperfine
默认也直接运行命令，并提供选项（`-S`）启用 shell。

Poop 把第一个命令作为参考，其余命令相对于它，并为每个差值估计 95% 置信区间，只标记统计上显著的变化。Hyperfine 也
把第一个命令作为参考，但只显示百分比变化，没有置信区间。

Poop 可在 Linux、macOS 和 Windows 上运行（硬件计数器仅在 Linux 和 macOS 上可用）。在 Android 上沙箱会阻止
`perf_event_open`，因此没有硬件计数器；实际耗时、CPU 时间和内存仍会报告。

## 许可证

MIT，见 [LICENSE](LICENSE)。
