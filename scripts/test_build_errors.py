import unittest

from build_errors import LIMIT, annotation, problems, report


class BuildErrorsTest(unittest.TestCase):
    def test_finds_the_errors_of_each_compiler(self):
        for line in (
            "error[E0425]: cannot find value `lease` in this scope",
            "e: file:///w/A.kt:3:5 Unresolved reference 'lease'.",
            "/w/A.java:3: error: cannot find symbol",
            "/w/ios/Runner/CoreBackend.swift:716:9: error: missing argument",
            "lib/main.dart:3:5: Error: Undefined name 'x'.",
            "* What went wrong:",
            "** ARCHIVE FAILED **",
        ):
            with self.subTest(line):
                self.assertEqual(problems(["fine", line]), [line])

    def test_ignores_lines_that_only_mention_errors(self):
        self.assertEqual(
            problems(["Compiling thiserror v2.0.0", "0 errors, 3 warnings", "ok"]), []
        )

    def test_keeps_what_follows_an_error_once_and_without_colour(self):
        lines = ["\x1b[31merror[E0425]\x1b[0m: no value", " --> src/a.rs:3:5", "", "x"]
        self.assertEqual(
            problems([*lines, "y", "z", *lines]),
            ["error[E0425]: no value", " --> src/a.rs:3:5", "x"],
        )

    def test_names_the_failed_tests_first(self):
        shown = report(
            [
                "Provider failed: Error: HTTP 500",
                "test pairing::a ... ok",
                "test pairing::b ... FAILED",
                "",
                "thread 'pairing::b' (7) panicked at tests/server.rs:3:5:",
                "assertion failed: left == right",
            ]
        )
        self.assertEqual(shown[0], "test pairing::b ... FAILED")
        self.assertIn("assertion failed: left == right", shown[:3])
        self.assertNotIn("test pairing::a ... ok", shown[:3])

    def test_ends_with_the_last_lines(self):
        shown = report(["old\n"] + [f"line {n}\n" for n in range(40)])
        self.assertNotIn("old", shown)
        self.assertEqual(shown[-1], "line 39")

    def test_annotation_is_one_line_within_the_limit(self):
        self.assertEqual(
            annotation(["50%", "next"]), "::error title=Build errors::50%25%0Anext"
        )
        self.assertLess(len(annotation(["x" * LIMIT * 2])), LIMIT + 100)


if __name__ == "__main__":
    unittest.main()
