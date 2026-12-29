"""App version: a release, the app in it and the store source agree."""

import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path

import app_version


APP_INFO = """class AppInfo {
  static const String version = '5.6.10';
  static const String buildNumber = '194';
}
"""

CHANGELOG = """# Changelog

## [Unreleased]

### Fixed

- A song that stopped.

## [5.6.10] - 2026-12-29
"""


class AppVersionTest(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.pubspec = self.root / "pubspec.yaml"
        self.info = self.root / "lib" / "constants" / "app_info.dart"
        self.changelog = self.root / "CHANGELOG.md"
        self.info.parent.mkdir(parents=True)
        self.pubspec.write_text("name: mornye\nversion: 5.6.10+194\n\nflutter:\n")
        self.info.write_text(APP_INFO)
        self.changelog.write_text(CHANGELOG)

    def ipa(self, app: str, extension: str) -> Path:
        path = self.root / "app.ipa"
        with zipfile.ZipFile(path, "w") as package:
            for name, version in {
                "Payload/Runner.app/Info.plist": app,
                "Payload/Runner.app/PlugIns/Widget.appex/Info.plist": extension,
                "Payload/Runner.app/Frameworks/Other.framework/Info.plist": "1.0",
            }.items():
                info = {"CFBundleShortVersionString": version}
                package.writestr(name, plistlib.dumps(info))
        return path

    def test_a_new_version_goes_into_the_app(self) -> None:
        self.assertEqual(app_version.set_version(self.root, "v5.6.11"), ("5.6.11", 195))
        self.assertEqual(
            self.pubspec.read_text(), "name: mornye\nversion: 5.6.11+195\n\nflutter:\n"
        )
        self.assertIn("version = '5.6.11';", self.info.read_text())
        self.assertIn("buildNumber = '195';", self.info.read_text())

    def test_the_version_the_app_has_changes_nothing(self) -> None:
        self.assertEqual(app_version.set_version(self.root, "5.6.10"), ("5.6.10", 194))
        self.assertEqual(self.info.read_text(), APP_INFO)

    def test_a_suffix_stays_in_the_app(self) -> None:
        self.assertEqual(
            app_version.set_version(self.root, "v5.7.0-beta.1"), ("5.7.0-beta.1", 195)
        )

    def test_an_older_or_broken_version_is_refused(self) -> None:
        for version in ("v1.0.0", "v5.6.9", "5.6", "v5.6.11.1", "", "v5.6.11 "):
            with self.subTest(version), self.assertRaises(app_version.VersionError):
                app_version.set_version(self.root, version)
        self.assertEqual(self.info.read_text(), APP_INFO)

    def test_a_release_is_recorded_once_with_its_notes(self) -> None:
        self.assertTrue(app_version.record(self.root, "v5.6.11", "2026-12-30"))
        text = self.changelog.read_text()
        self.assertIn(
            "## [Unreleased]\n\n## [5.6.11] - 2026-12-30\n\n### Fixed\n", text
        )
        self.assertEqual(app_version.current(self.root), ("5.6.11", 195))
        self.assertFalse(app_version.record(self.root, "v5.6.11", "2026-12-31"))
        self.assertFalse(app_version.record(self.root, "v5.6.10", "2026-12-31"))
        self.assertEqual(self.changelog.read_text(), text)

    def test_an_ipa_must_say_what_the_release_says(self) -> None:
        self.assertEqual(
            app_version.check(self.ipa("5.6.11", "5.6.11"), "v5.6.11"), "5.6.11"
        )
        self.assertEqual(
            app_version.check(self.ipa("5.6.11", "5.6.11"), "v5.6.11-hotfix"), "5.6.11"
        )
        for app, extension in (("5.6.10", "5.6.10"), ("5.6.11", "5.6.10")):
            with self.subTest(app), self.assertRaises(app_version.VersionError):
                app_version.check(self.ipa(app, extension), "v5.6.11")

    def test_an_ipa_without_an_app_is_refused(self) -> None:
        path = self.root / "empty.ipa"
        with zipfile.ZipFile(path, "w") as package:
            package.writestr("Payload/readme.txt", "")
        with self.assertRaises(app_version.VersionError):
            app_version.check(path, "v5.6.11")

    def test_this_app_says_one_version_everywhere(self) -> None:
        name, build = app_version.current(app_version.PROJECT_ROOT)
        info = app_version.PROJECT_ROOT / "lib" / "constants" / "app_info.dart"
        text = info.read_text(encoding="utf-8")
        self.assertIn(f"version = '{name}';", text)
        self.assertIn(f"buildNumber = '{build}';", text)


if __name__ == "__main__":
    unittest.main()
