#!/usr/bin/env python3
"""Checks that the documentation matches the CLI.

Run from the repository root:

- the Usage block of every readme matches the CLI usage text,
- the translated readmes keep the code blocks of README.md verbatim,
- every readme links to the other languages,
- every option of the usage text appears in the man page,
- the man page version matches `poop --version`.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
READMES = ["README.md", "README.es.md", "README.fr.md", "README.zh.md"]
failures = []


def fail(message):
    failures.append(message)


def usage_text():
    source = (ROOT / "src/usage.zig").read_text()
    match = re.search(r"pub const text =\n(.*?)\n;", source, re.S)
    if not match:
        sys.exit("cannot find the usage text in src/usage.zig")
    return "".join(
        line.split("\\\\", 1)[1] + "\n" if "\\\\" in line else "\n"
        for line in match.group(1).splitlines()
    )


def code_blocks(readme):
    return re.findall(r"```[a-z]*\n(.*?)```", readme, re.S)


def option_names(usage):
    names = set()
    for line in usage.splitlines():
        match = re.match(r"\s*((?:-{1,2}[A-Za-z][A-Za-z-]*[,\s]*)+)", line)
        if match:
            names |= {token for token in re.split(r"[,\s]+", match.group(1)) if token}
    return names


def main():
    usage = usage_text()

    base_blocks = None
    for name in READMES:
        readme = (ROOT / name).read_text()

        for other in READMES:
            if other != name and other not in readme:
                fail(f"{name}: no link to {other}")

        # The first code block is always the Usage block.
        blocks = code_blocks(readme)
        if not blocks or blocks[0] != usage:
            fail(f"{name}: the Usage block does not match the CLI usage text")
        if base_blocks is None:
            base_blocks = blocks
        elif blocks != base_blocks:
            fail(f"{name}: code blocks differ from README.md")

    man_page = (ROOT / "doc/poop.1").read_text()
    for option in sorted(option_names(usage)):
        # roff escapes the hyphens of option names; require whole-name matches
        # so that -d is not satisfied by \-\-duration.
        escaped = re.escape(option.replace("-", r"\-"))
        pattern = r"(?<![A-Za-z0-9_-])" + escaped + r"(?![A-Za-z0-9_-])"
        if not re.search(pattern, man_page):
            fail(f"doc/poop.1: {option} is not documented")

    version = re.search(r'const version = "([^"]+)"', (ROOT / "src/main.zig").read_text())
    man_version = re.search(r'"poop ([0-9.]+)"', man_page)
    if not version or not man_version:
        fail("cannot find the version in src/main.zig or doc/poop.1")
    elif version.group(1) != man_version.group(1):
        fail(f"doc/poop.1: version {man_version.group(1)} != {version.group(1)} from src/main.zig")

    if failures:
        print("documentation problems:", file=sys.stderr)
        for message in failures:
            print(f"  - {message}", file=sys.stderr)
        sys.exit(1)
    print("documentation is up to date")


if __name__ == "__main__":
    main()
