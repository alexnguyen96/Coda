"""Checks for the Android identity printed in the release notes."""

import unittest

import apk_signing


PACKAGE = "io.github.alexnguyen96.coda"
DIGEST = "b23dfbb115ef3a8e10028f72a1f891ef0038d6ee93e8f4d905da04cca99d7316"
REPORT = f"""Verifies
Number of signers: 1
V3.0 Signer: certificate SHA-256 digest: {DIGEST}
V3.0 Signer: public key SHA-256 digest: aded588a3670c4293bdd43c7a8aa645905fe640d21cb6445272699f1d14690e1
"""


class ApkSigningTest(unittest.TestCase):
    def test_release_signer(self):
        expected = bytes.fromhex(DIGEST).hex(":").upper()
        self.assertEqual(apk_signing.fingerprint(PACKAGE, REPORT), expected)
        self.assertEqual(
            apk_signing.fingerprint(PACKAGE, REPORT.replace("V3.0 Signer:", "Signer #1")),
            expected)

    def test_wrong_package(self):
        with self.assertRaisesRegex(ValueError, "package"):
            apk_signing.fingerprint(PACKAGE + ".debug", REPORT)

    def test_missing_or_ambiguous_certificate(self):
        for report in (
            "",
            REPORT.replace("certificate", "public key"),
            REPORT.replace(DIGEST, DIGEST[:-1]),
            REPORT.replace("V3.0 Signer:", "Source Stamp Signer:"),
            REPORT.replace("signers: 1", "signers: 2"),
            REPORT + "Number of signers: 2\n",
            REPORT + f"Signer #2 certificate SHA-256 digest: {'0' * 64}\n",
        ):
            with self.subTest(report=report), self.assertRaises(ValueError):
                apk_signing.fingerprint(PACKAGE, report)


if __name__ == "__main__":
    unittest.main()
