import json
import unittest

from failed_tests import annotation, failed_tests


def report(*events):
    return [json.dumps(event) for event in events]


class FailedTestsTest(unittest.TestCase):
    def test_names_failures_and_errors_only(self):
        lines = report(
            {"type": "suite", "suite": {"id": 0, "path": "/w/test/a_test.dart"}},
            {"type": "testStart", "test": {"id": 1, "name": "good", "suiteID": 0}},
            {"type": "testDone", "testID": 1, "result": "success"},
            {"type": "testStart", "test": {"id": 2, "name": "bad", "suiteID": 0}},
            {"type": "error", "testID": 2, "error": "\nExpected: 1\n  Actual: 2"},
            {"type": "testDone", "testID": 2, "result": "failure"},
            {"type": "testStart", "test": {"id": 3, "name": "broken", "suiteID": 0}},
            {"type": "testDone", "testID": 3, "result": "error"},
        )
        self.assertEqual(
            list(failed_tests(lines)),
            ["a_test.dart | bad | Expected: 1", "a_test.dart | broken | "],
        )

    def test_skips_lines_that_are_no_events(self):
        self.assertEqual(list(failed_tests(["", "[]", "not json"])), [])

    def test_keeps_one_annotation_on_one_line(self):
        self.assertEqual(
            annotation(["a | 50% | x", "b"]),
            "::error title=Failed tests::a | 50%25 | x%0Ab",
        )


if __name__ == "__main__":
    unittest.main()
