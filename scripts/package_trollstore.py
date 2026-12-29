#!/usr/bin/env python3
"""Turn the unsigned IPA into a file for TrollStore.

TrollStore signs what it installs by itself and keeps the entitlements it
finds. The unsigned IPA has none. TrollStore's fallback then leaves out the app
group, which the widget needs to see the player, asks for Developer Mode and
puts Coda's keychain in one group with every other such app. So this embeds
Coda's own entitlements with ldid, as TrollStore's readme describes.
"""

import argparse
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Tuple

# The last iOS that TrollStore can be installed on.
NEWEST_IOS = (17, 0)
# What TrollStore gives an app without a team. Any ten characters would do.
TEAM = "TROLLTROLL"


class PackageError(Exception):
    pass


def version(text: str) -> Tuple[int, ...]:
    parts = tuple(int(part) for part in str(text).split("."))
    return parts + (0,) * (2 - len(parts))


def read_info(bundle: Path) -> Dict[str, Any]:
    with (bundle / "Info.plist").open("rb") as stream:
        return plistlib.load(stream)


def entitlements(info: Dict[str, Any]) -> Dict[str, Any]:
    """What the app or widget described by [info] may do."""
    identifier = TEAM + "." + info["CFBundleIdentifier"]
    group = info.get("PlayerWidgetAppGroup", "")
    if not group.startswith("group."):
        raise PackageError(info["CFBundleIdentifier"] + " names no app group")
    return {
        "application-identifier": identifier,
        "com.apple.developer.team-identifier": TEAM,
        "com.apple.security.application-groups": [group],
        "keychain-access-groups": [identifier],
    }


def drop_newer_extensions(app: Path) -> List[str]:
    """Take out the extensions no iPhone with TrollStore can run."""
    dropped = []
    for bundle in sorted(app.glob("*/*.appex")):
        if version(read_info(bundle)["MinimumOSVersion"]) > NEWEST_IOS:
            shutil.rmtree(bundle)
            dropped.append(bundle.name)
            if not any(bundle.parent.iterdir()):
                bundle.parent.rmdir()
    return dropped


def sign(bundle: Path, ldid: str) -> None:
    info = read_info(bundle)
    binary = bundle / info["CFBundleExecutable"]
    wanted = entitlements(info)
    with tempfile.NamedTemporaryFile(suffix=".plist") as stream:
        plistlib.dump(wanted, stream)
        stream.flush()
        subprocess.run([ldid, "-S" + stream.name, str(binary)], check=True)
    found = subprocess.run([ldid, "-e", str(binary)], check=True, capture_output=True).stdout
    if not found.strip() or plistlib.loads(found) != wanted:
        raise PackageError(binary.name + " did not keep its entitlements")
    print("Signed " + info["CFBundleIdentifier"])


def package(ipa: Path, output: Path, ldid: str) -> None:
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        subprocess.run(["unzip", "-q", str(ipa.resolve()), "-d", directory], check=True)
        apps = list(root.glob("Payload/*.app"))
        if len(apps) != 1:
            raise PackageError("expected one app, found " + str(len(apps)))
        app = apps[0]
        oldest = read_info(app)["MinimumOSVersion"]
        if version(oldest) > NEWEST_IOS:
            raise PackageError("the app needs iOS " + oldest + ", newer than TrollStore runs on")
        for name in drop_newer_extensions(app):
            print("Left out " + name + ", which needs a newer iOS")
        for bundle in [app, *sorted(app.glob("*/*.appex"))]:
            sign(bundle, ldid)
        output = output.resolve()
        output.parent.mkdir(parents=True, exist_ok=True)
        output.unlink(missing_ok=True)
        subprocess.run(["zip", "-q", "-r", "-9", "-y", str(output), "Payload"], cwd=root, check=True)
    print("Wrote " + output.name + ", for iOS " + oldest + " and later")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("ipa", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--ldid", default="ldid")
    options = parser.parse_args()
    try:
        package(options.ipa, options.output, options.ldid)
    except (PackageError, OSError, subprocess.CalledProcessError, KeyError, ValueError) as error:
        print("error: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
