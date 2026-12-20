//! The CLI usage text, shared by --help and the shell completions.
pub const text =
    \\Usage: poop [options] <command1> ... <commandN>
    \\
    \\Compares the performance of the provided commands.
    \\
    \\Options:
    \\ -d, --duration <ms>    (default: 5000) how long to repeatedly sample each command
    \\ -r, --runs <n>         run each command exactly n times (disables duration-based sampling)
    \\ --min-runs <n>         (default: 3) minimum samples per command
    \\ --max-runs <n>         (default: 10000) maximum samples per command
    \\ -w, --warmup <n>       (default: 0) unmeasured runs before sampling (e.g. to warm caches)
    \\ -P, --parameter-scan <var> <min> <max>
    \\                        benchmark {var} from min to max; repeat to combine parameters
    \\ -D, --parameter-step-size <n>
    \\                        (default: 1) step for --parameter-scan
    \\ -L, --parameter-list <var> <a,b,c>
    \\                        benchmark {var} for each comma-separated value
    \\ --color <when>         (default: auto) color output mode
    \\                            available options: 'auto', 'never', 'ansi'
    \\ --style <type>         (default: auto) output style: 'auto', 'basic', 'full',
    \\                        'nocolor', 'color' or 'none' (no report)
    \\ -f, --allow-failures   (default: false) compare performance if a non-zero exit code is returned
    \\ -i, --ignore-failure[=codes]
    \\                        like -f, or only ignore the comma-separated exit codes
    \\ -n, --command-name <name>
    \\                        label for the commands (once for all, or once per command)
    \\ --output <where>       measured command output: 'null' (default), 'inherit' or a file path
    \\ --show-output          show the measured command output (stdout and stderr)
    \\ --input <where>        measured command input: 'inherit' (default), 'null' or a file path
    \\ --env <NAME=VALUE>     set an environment variable for the measured command
    \\ --export-json <path>   write results as JSON to <path> (rewritten after each benchmark)
    \\ --export-csv <path>    write one CSV row per command and metric
    \\ --export-markdown <path>
    \\                        write a Markdown table of wall-clock results
    \\ --export-asciidoc <path>
    \\                        write an AsciiDoc table of wall-clock results
    \\ --export-orgmode <path>
    \\                        write an org-mode table of wall-clock results
    \\ --setup <cmd>          run cmd once before the runs of each command
    \\ --prepare <cmd>        run cmd before every (warmup and measured) execution
    \\ --conclude <cmd>       run cmd after every (warmup and measured) execution
    \\ --cleanup <cmd>        run cmd once after the runs of each command
    \\                            hooks run through the platform shell, e.g.
    \\                            --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches'
    \\ --list-darwin-events   (Darwin-only) lists available CPU performance counters events
    \\ -h, --help             print this help
    \\ -V, --version          print the version
    \\
;
