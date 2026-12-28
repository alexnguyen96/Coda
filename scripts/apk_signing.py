#!/usr/bin/env python3
"""Check who signed a release APK and print the two lines for AppVerifier."""

import argparse
import re
import sys


PACKAGE_NAME = "io.github.alexnguyen96.coda"


def fingerprint(package: str, report: str) -> str:
    """The signer's certificate, once apksigner has verified the signatures."""
    if package != PACKAGE_NAME:
        raise ValueError(f"Expected Android package {PACKAGE_NAME}, got {package!r}")
    lines = report.splitlines()
    counts = [line for line in lines if line.startswith("Number of signers:")]
    if counts != ["Number of signers: 1"]:
        raise ValueError("Expected exactly one APK signer")

    # Build Tools 37 labels the signer by scheme. Older versions use its index.
    certificates = [line for line in lines if "certificate SHA-256 digest:" in line]
    if len(certificates) != 1:
        raise ValueError("Expected exactly one signing certificate SHA-256 digest")
    match = re.fullmatch(
        r"(?:V3\.0 Signer:|Signer #1) certificate SHA-256 digest: ([a-fA-F0-9]{64})",
        certificates[0],
    )
    if not match:
        raise ValueError("The APK report names no signing certificate")
    return bytes.fromhex(match[1]).hex(":").upper()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", required=True,
                        help="The APK's package; the apksigner report is on stdin")
    args = parser.parse_args()
    try:
        print(f"{args.package}\n{fingerprint(args.package, sys.stdin.read())}")
    except ValueError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
