"""The TrollStore file: what is signed with what, and what is left out."""

import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path

import package_trollstore as packer

GROUP = "group.example.app"

# Stands in for ldid: keeps the entitlements beside the binary.
LDID = """#!/bin/sh
case "$1" in
  -S*) cp "${1#-S}" "$2.signed" ;;
  -e) cat "$2.signed" ;;
esac
"""


class TrollStoreTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.ldid = self.root / "ldid"
        self.ldid.write_text(LDID)
        self.ldid.chmod(0o755)
        self.ipa = self.root / "in.ipa"
        self.output = self.root / "out" / "Coda.tipa"

    def write(self, minimum="15.0", group=GROUP):
        bundles = {
            "Payload/Runner.app/": ("Runner", "example.app", minimum),
            "Payload/Runner.app/PlugIns/Widget.appex/": ("Widget", "example.app.Widget", "17.0"),
            "Payload/Runner.app/Extensions/New.appex/": ("New", "example.app.New", "27.0"),
        }
        with zipfile.ZipFile(self.ipa, "w") as archive:
            for path, (name, identifier, oldest) in bundles.items():
                info = {
                    "CFBundleExecutable": name,
                    "CFBundleIdentifier": identifier,
                    "MinimumOSVersion": oldest,
                    "PlayerWidgetAppGroup": group,
                }
                archive.writestr(path + "Info.plist", plistlib.dumps(info))
                archive.writestr(path + name, "binary")
            archive.writestr("Payload/Runner.app/Frameworks/App.framework/App", "code")

    def package(self):
        packer.package(self.ipa, self.output, str(self.ldid))

    def test_app_and_widget_share_a_group_and_keep_their_own_keychain(self):
        self.write()
        self.package()
        with zipfile.ZipFile(self.output) as archive:
            app = plistlib.loads(archive.read("Payload/Runner.app/Runner.signed"))
            widget = plistlib.loads(archive.read("Payload/Runner.app/PlugIns/Widget.appex/Widget.signed"))
            self.assertIn("Payload/Runner.app/Frameworks/App.framework/App", archive.namelist())
        for found in (app, widget):
            self.assertEqual(found["com.apple.security.application-groups"], [GROUP])
            self.assertEqual(found["keychain-access-groups"], [found["application-identifier"]])
            # iOS 16 asks for Developer Mode with this one.
            self.assertNotIn("get-task-allow", found)
        self.assertEqual(app["application-identifier"], "TROLLTROLL.example.app")
        self.assertEqual(widget["application-identifier"], "TROLLTROLL.example.app.Widget")

    def test_an_extension_for_a_newer_ios_is_left_out(self):
        self.write()
        self.package()
        with zipfile.ZipFile(self.output) as archive:
            self.assertFalse([name for name in archive.namelist() if "Extensions" in name])

    def test_an_app_for_a_newer_ios_is_refused(self):
        self.write(minimum="17.1")
        with self.assertRaisesRegex(packer.PackageError, "newer than TrollStore"):
            self.package()
        self.assertFalse(self.output.exists())

    def test_a_missing_group_is_refused(self):
        self.write(group="$(PLAYER_WIDGET_APP_GROUP)")
        with self.assertRaisesRegex(packer.PackageError, "no app group"):
            self.package()

    def test_a_signature_that_did_not_take_is_refused(self):
        self.ldid.write_text("#!/bin/sh\nexit 0\n")
        self.write()
        with self.assertRaisesRegex(packer.PackageError, "did not keep"):
            self.package()


if __name__ == "__main__":
    unittest.main()
