#!/usr/bin/env python3
"""Name the failed tests of a run as one annotation.

Takes the JSON report of `flutter test`, or a folder with the JUnit reports
Gradle writes.

GitHub shows a run's annotations to everyone, while its logs need an account.
"""

import json
import os
import sys
import xml.etree.ElementTree as ElementTree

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
            yield entry(path, test.get("name", "?"), errors.get(event["testID"], ""))


def entry(suite, name, error):
    reason = next((part.strip() for part in error.splitlines() if part.strip()), "")
    return f"{suite} | {name} | {reason[:160]}"


def failed_junit_tests(folder):
    """The same for every `TEST-*.xml` under `folder`."""
    for place, _, files in sorted(os.walk(folder)):
        for file in sorted(files):
            if not (file.startswith("TEST-") and file.endswith(".xml")):
                continue
            for case in ElementTree.parse(os.path.join(place, file)).iter("testcase"):
                failure = case.find("failure")
                if failure is None:
                    failure = case.find("error")
                if failure is not None:
                    suite = case.get("classname", "?").rpartition(".")[2]
                    yield entry(suite, case.get("name", "?"), failure.get("message") or "")


def annotation(names):
    text = "\n".join(names)[:LIMIT]
    escaped = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return f"::error title=Failed tests::{escaped}"


def main():
    source = sys.argv[1]
    if os.path.isdir(source):
        names = list(failed_junit_tests(source))
    else:
        with open(source, encoding="utf-8") as report:
            names = list(failed_tests(report))
    if names:
        print(annotation(names))


if __name__ == "__main__":
    main()
