#!/usr/bin/env python3
"""Keep the version inside the app the same as the one a release promises.

`set` writes a release's version into the app before it is built, `check` reads
it back from a finished IPA, and `record` writes it on main after the release,
so that the next one goes on from there.
"""

import argparse
import datetime
import plistlib
import re
import sys
import zipfile
from pathlib import Path
from typing import Dict, Tuple


PROJECT_ROOT = Path(__file__).resolve().parent.parent
RELEASE = re.compile(r"v?(\d+\.\d+\.\d+)(-[0-9A-Za-z][0-9A-Za-z.-]*)?")
PUBSPEC = re.compile(r"^version: (\S+?)\+(\d+)[ \t]*$", re.MULTILINE)
INFO_VERSION = re.compile(r"(static const String version = ')[^']*(';)")
INFO_BUILD = re.compile(r"(static const String buildNumber = ')[^']*(';)")
UNRELEASED = re.compile(r"^## \[Unreleased\][ \t]*\n", re.MULTILINE)
BUNDLE_INFO = re.compile(
    r"Payload/[^/]+\.app/(?:(?:PlugIns|Extensions)/[^/]+\.appex/)?Info\.plist"
)


class VersionError(Exception):
    """A version that cannot be released, with the reason."""


def parse(version: str) -> Tuple[str, str]:
    """The numbers and the suffix of `v1.2.3-beta.1`, the `v` optional."""
    match = RELEASE.fullmatch(version)
    if not match:
        raise VersionError(f"{version!r} is not a version like v1.2.3")
    return match.group(1), match.group(2) or ""


def numbers(version: str) -> Tuple[int, ...]:
    return tuple(int(part) for part in parse(version)[0].split("."))


def current(root: Path) -> Tuple[str, int]:
    """The version and build number the app has now."""
    match = PUBSPEC.search((root / "pubspec.yaml").read_text(encoding="utf-8"))
    if not match:
        raise VersionError("pubspec.yaml has no line like `version: 1.2.3+4`")
    return match.group(1), int(match.group(2))


def _replace(path: Path, pattern: "re.Pattern[str]", value: str) -> None:
    text, count = pattern.subn(value, path.read_text(encoding="utf-8"))
    if count != 1:
        raise VersionError(f"{path.name} has {count} lines for the version, not 1")
    path.write_text(text, encoding="utf-8")


def set_version(root: Path, version: str) -> Tuple[str, int]:
    """Writes a release's version into the app, with the next build number."""
    wanted = "".join(parse(version))
    now, build = current(root)
    if numbers(wanted) < numbers(now):
        raise VersionError(f"{wanted} is older than the app, which is {now}")
    if wanted != now:
        # Android installs an update only over a lower build number.
        build += 1
    info = root / "lib" / "constants" / "app_info.dart"
    _replace(root / "pubspec.yaml", PUBSPEC, f"version: {wanted}+{build}")
    _replace(info, INFO_VERSION, rf"\g<1>{wanted}\g<2>")
    _replace(info, INFO_BUILD, rf"\g<1>{build}\g<2>")
    return wanted, build


def record(root: Path, version: str, date: str) -> bool:
    """Writes a finished release on main, unless main is there or further."""
    wanted = "".join(parse(version))
    now, _ = current(root)
    if wanted == now or numbers(wanted) < numbers(now):
        return False
    set_version(root, version)
    changelog = root / "CHANGELOG.md"
    text = changelog.read_text(encoding="utf-8")
    if f"## [{wanted}]" not in text:
        # The release took its notes from Unreleased: they are its own now.
        text = UNRELEASED.sub(f"## [Unreleased]\n\n## [{wanted}] - {date}\n", text, count=1)
        changelog.write_text(text, encoding="utf-8")
    return True


def ipa_versions(ipa: Path) -> Dict[str, str]:
    """What the app in an IPA, and each extension in it, calls itself."""
    with zipfile.ZipFile(ipa) as package:
        found = {
            name: plistlib.loads(package.read(name))["CFBundleShortVersionString"]
            for name in package.namelist()
            if BUNDLE_INFO.fullmatch(name)
        }
    if not any(name.count("/") == 2 for name in found):
        raise VersionError(f"{ipa.name} holds no app")
    return found


def check(ipa: Path, version: str) -> str:
    """The version of an IPA, which has to be the release's."""
    # An iOS version is only numbers, so 1.2.3-hotfix is 1.2.3 there.
    wanted = parse(version)[0]
    for name, found in ipa_versions(ipa).items():
        if found != wanted:
            raise VersionError(
                f"The release is {wanted} but {name} says {found}. Stores refuse "
                "an app whose version is not the one their source promises."
            )
    return wanted


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("set").add_argument("version")
    commands.add_parser("record").add_argument("version")
    checking = commands.add_parser("check")
    checking.add_argument("version")
    checking.add_argument("ipa", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "set":
            name, build = set_version(PROJECT_ROOT, args.version)
            print(f"The app is {name}, build {build}.")
        elif args.command == "record":
            today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
            done = record(PROJECT_ROOT, args.version, today)
            print("Recorded." if done else "Main has this version or a newer one.")
        else:
            print(check(args.ipa, args.version))
    except VersionError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
