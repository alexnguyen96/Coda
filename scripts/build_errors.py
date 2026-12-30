#!/usr/bin/env python3
"""Show why a build failed as one annotation.

Takes the saved output of a build command.

GitHub shows a run's annotations to everyone, while its logs need an account.
"""

import re
import sys

# GitHub cuts an annotation off at 64 KiB.
LIMIT = 60_000
# The last lines, for a failure no pattern knows.
TAIL = 40

COLOUR = re.compile(r"\x1b\[[0-9;]*m")
# rustc, kotlinc, javac and clang, Dart, Swift and Xcode, Gradle, CocoaPods.
PROBLEM = re.compile(
    r"^e: |^error(\[E\d+\])?: |: (fatal )?error: |: Error: |^Error: "
    r"|^\s*(Swift Compiler|Xcode|Parse Issue) .*Error|^\[!\] "
    r"|^FAILURE: |^\* What went wrong:|^> .*(failed|Could not)"
    r"|^Undefined symbols|^\*\* .* FAILED \*\*"
)
# A failed test of cargo and of Flutter; passing tests print errors as well.
FAILED_TEST = re.compile(
    r"^test .* \.\.\. FAILED$|^thread '.*' .*panicked at |^\d\d:\d\d .*\[E\]$"
)
# What names the place of an error or its reason, after the error itself.
CONTEXT = 3
TEST_CONTEXT = 12


def problems(lines, pattern=PROBLEM, context=CONTEXT):
    """The lines that name a problem with what follows them, each once."""
    lines = [COLOUR.sub("", line).rstrip() for line in lines]
    kept, until = [], -1
    for index, line in enumerate(lines):
        if pattern.search(line):
            until = index + context
        if index <= until and line and line not in kept:
            kept.append(line)
    return kept


def report(lines):
    lines = list(lines)
    last = [COLOUR.sub("", line).rstrip() for line in lines if line.strip()][-TAIL:]
    tests = problems(lines, FAILED_TEST, TEST_CONTEXT)
    return [*tests, *problems(lines), "", "Last lines:", *last]


def annotation(lines):
    text = "\n".join(lines)[:LIMIT]
    escaped = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return f"::error title=Build errors::{escaped}"


def main():
    with open(sys.argv[1], encoding="utf-8", errors="replace") as log:
        print(annotation(report(log)))


if __name__ == "__main__":
    main()
