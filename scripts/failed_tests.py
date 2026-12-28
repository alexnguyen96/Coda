#!/usr/bin/env python3
"""Name the failed tests of a `flutter test` JSON report as one annotation.

GitHub shows a run's annotations to everyone, while its logs need an account.
"""

import json
import os
import sys

# GitHub cuts an annotation off at 64 KiB.
LIMIT = 60_000


def failed_tests(lines):
    """Yield "file | test | first line of the error" for each failed test."""
    suites, tests, errors = {}, {}, {}
    for line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if not isinstance(event, dict):
            continue
        kind = event.get("type")
        if kind == "suite":
            suites[event["suite"]["id"]] = event["suite"].get("path") or "?"
        elif kind == "testStart":
            tests[event["test"]["id"]] = event["test"]
        elif kind == "error":
            errors.setdefault(event["testID"], event.get("error") or "")
        elif kind == "testDone" and event.get("result") in ("failure", "error"):
            test = tests.get(event["testID"], {})
            path = os.path.basename(suites.get(test.get("suiteID"), "?"))
            reason = next(
                (part.strip() for part in errors.get(event["testID"], "").splitlines()
                 if part.strip()),
                "",
            )
            yield f"{path} | {test.get('name', '?')} | {reason[:160]}"


def annotation(names):
    text = "\n".join(names)[:LIMIT]
    escaped = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return f"::error title=Failed tests::{escaped}"


def main():
    with open(sys.argv[1], encoding="utf-8") as report:
        names = list(failed_tests(report))
    if names:
        print(annotation(names))


if __name__ == "__main__":
    main()
