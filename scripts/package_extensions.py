#!/usr/bin/env python3
"""Build the packages of Coda's own extensions.

The sources under extensions/ are split into small files. An extension's
index.js names them in lines such as `//#include src/api.js`, relative to its
directory, and this puts them together. `//#text PAGE src/page.js` puts a file
in as the text PAGE instead, for a script that runs somewhere else. The result
is one .mornye-ext file per extension and an index.json that lists them for the
app:

    {"extensions": [{"id": ..., "name": ..., "version": ..., "file": ..., "sha256": ...}]}

The same sources always give the same bytes, on every machine, so the app can
tell by the checksum whether a bundled package is new.
"""

import argparse
import hashlib
import io
import json
import re
import sys
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Tuple

SOURCES = Path(__file__).resolve().parent.parent / "extensions"
SUFFIX = ".mornye-ext"
INDEX = "index.json"
# Names, one per line, in the order the app asks them. The others follow.
ORDER = "order.txt"
INCLUDE = re.compile(r"//#(?:include|text\s+([A-Z][A-Z0-9_]*))\s+(\S+)\s*")
# What the app accepts as an extension's name.
IDENTIFIER = re.compile(r"[a-z0-9][a-z0-9._-]*")
# The first moment a ZIP archive can state.
TIMESTAMP = (1980, 1, 1, 0, 0, 0)
# The host reads no script beyond this.
MAX_SCRIPT = 8 * 1024 * 1024


class PackageError(Exception):
    pass


def script(directory: Path) -> str:
    """The extension's index.js with the files it names put in place."""
    root = directory.resolve().parent
    entry = directory / "index.js"
    used = set()
    lines = []
    for number, line in enumerate(entry.read_text(encoding="utf-8").splitlines(), 1):
        match = INCLUDE.fullmatch(line)
        if match is None:
            if "#include" in line or "//#text" in line:
                raise PackageError(f"{entry}:{number}: unreadable include")
            lines.append(line)
            continue
        constant, name = match.groups()
        path = (directory / name).resolve()
        if root not in path.parents or path.suffix != ".js" or not path.is_file():
            raise PackageError(f"{entry}:{number}: no such source: {name}")
        if path in used:
            raise PackageError(f"{entry}:{number}: included twice: {name}")
        used.add(path)
        content = path.read_text(encoding="utf-8")
        if constant:
            lines.append(f"const {constant} = {json.dumps(content)};")
        else:
            lines.extend(content.splitlines())
    return "\n".join(lines) + "\n"


def manifest(directory: Path) -> Dict[str, Any]:
    path = directory / "manifest.json"
    try:
        values = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise PackageError(f"{path}: {error}") from error
    if not isinstance(values, dict):
        raise PackageError(f"{path}: not an object")
    name = values.get("name")
    if name != directory.name or not IDENTIFIER.fullmatch(name):
        raise PackageError(f"{path}: name must be the directory's: {directory.name}")
    if not isinstance(values.get("version"), str) or not values["version"].strip():
        raise PackageError(f"{path}: version is missing")
    return values


def package(directory: Path) -> Tuple[Dict[str, Any], bytes]:
    """The manifest and the archive of one extension."""
    values = manifest(directory)
    code = script(directory).encode("utf-8")
    if len(code) > MAX_SCRIPT:
        raise PackageError(f"{directory}: the script is too large")
    text = json.dumps(values, ensure_ascii=False, indent=2) + "\n"
    output = io.BytesIO()
    # Stored, because compressed bytes differ between zlib versions. The app's
    # own package compresses its assets.
    with zipfile.ZipFile(output, "w", zipfile.ZIP_STORED) as archive:
        for name, content in (("manifest.json", text.encode("utf-8")), ("index.js", code)):
            info = zipfile.ZipInfo(name, TIMESTAMP)
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            archive.writestr(info, content)
    return values, output.getvalue()


def extensions(sources: Path) -> List[Path]:
    found = {path.parent.name: path.parent for path in sources.glob("*/manifest.json")}
    if not found:
        raise PackageError(f"{sources}: no extensions")
    listed = sources / ORDER
    order = listed.read_text(encoding="utf-8").split() if listed.is_file() else []
    if unknown := [name for name in order if name not in found]:
        raise PackageError(f"{listed}: no such extension: {', '.join(unknown)}")
    return [found[name] for name in order + sorted(set(found) - set(order))]


def build(sources: Path) -> Dict[str, bytes]:
    """All files of the output directory by name."""
    files = {}
    entries = []
    for directory in extensions(sources):
        values, content = package(directory)
        name = values["name"] + SUFFIX
        files[name] = content
        entries.append(
            {
                "id": values["name"],
                "name": values.get("displayName") or values["name"],
                "version": values["version"],
                "file": name,
                "sha256": hashlib.sha256(content).hexdigest(),
            }
        )
    files[INDEX] = (json.dumps({"extensions": entries}, indent=2) + "\n").encode("utf-8")
    return files


def write(files: Dict[str, bytes], output: Path) -> None:
    output.mkdir(parents=True, exist_ok=True)
    for old in output.glob("*" + SUFFIX):
        if old.name not in files:
            old.unlink()
    for name, content in files.items():
        (output / name).write_bytes(content)


def outdated(files: Dict[str, bytes], output: Path) -> List[str]:
    """The names in `output` that differ from what the sources give."""
    present = {path.name for path in output.glob("*" + SUFFIX)}
    names = [
        name
        for name, content in files.items()
        if not (output / name).is_file() or (output / name).read_bytes() != content
    ]
    return sorted(names + list(present - set(files)))


def main(arguments: List[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("output", type=Path, nargs="?", help="directory for the packages")
    parser.add_argument("--sources", type=Path, default=SOURCES)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--check", action="store_true", help="only tell whether output is current")
    action.add_argument("--print", metavar="ID", dest="show", help="print an extension's whole script")
    options = parser.parse_args(arguments)
    try:
        if options.show:
            sys.stdout.write(script(options.sources / options.show))
            return 0
        if options.output is None:
            parser.error("the output directory is required")
        files = build(options.sources)
        if options.check:
            names = outdated(files, options.output)
            if names:
                raise PackageError("not current: " + ", ".join(names))
        else:
            write(files, options.output)
            sys.stdout.write(files[INDEX].decode("utf-8"))
    except (PackageError, OSError) as error:
        print(f"{Path(__file__).name}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
