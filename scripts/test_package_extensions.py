"""Extension packages: whole, listed with their checksum, the same everywhere."""

import contextlib
import hashlib
import io
import json
import shutil
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

import package_extensions

ROOT = Path(__file__).resolve().parent.parent


class PackageExtensionsTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.sources = self.root / "extensions"
        self.output = self.root / "out"

    def add(self, name, files=None, **values):
        """An extension with an index.js and what else `files` names."""
        directory = self.sources / name
        manifest = {"name": name, "version": "1.2.0", **values}
        for path, text in {"index.js": "start();\n", "manifest.json": json.dumps(manifest), **(files or {})}.items():
            target = directory / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(text, encoding="utf-8")
        return directory

    def test_the_app_has_the_packages_of_these_sources(self):
        with contextlib.redirect_stdout(io.StringIO()):
            code = package_extensions.main([str(ROOT / "assets" / "extensions"), "--check"])
        self.assertEqual(code, 0, "run scripts/package_extensions.py assets/extensions")

    def test_the_order_is_the_one_asked_for(self):
        for name in ("first", "last", "second"):
            self.add(name)
        (self.sources / "order.txt").write_text("last\nfirst\n", encoding="utf-8")
        index = json.loads(package_extensions.build(self.sources)["index.json"])
        self.assertEqual([entry["id"] for entry in index["extensions"]], ["last", "first", "second"])
        (self.sources / "order.txt").write_text("gone\n", encoding="utf-8")
        with self.assertRaises(package_extensions.PackageError):
            package_extensions.build(self.sources)

    def run_main(self, *arguments):
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            code = package_extensions.main(["--sources", str(self.sources), *map(str, arguments)])
        return code, output.getvalue(), errors.getvalue()

    def test_package_has_the_manifest_and_the_whole_script(self):
        self.add("example", {"index.js": "a();\n//#include src/b.js\n//#include ../shared/c.js\nd();\n", "src/b.js": "b();\n"})
        (self.sources / "shared").mkdir()
        (self.sources / "shared" / "c.js").write_text('c("\u00e9");\n', encoding="utf-8")
        self.assertEqual(self.run_main(self.output)[0], 0)
        with zipfile.ZipFile(self.output / "example.mornye-ext") as archive:
            self.assertEqual(archive.namelist(), ["manifest.json", "index.js"])
            self.assertIsNone(archive.testzip())
            self.assertEqual(archive.read("index.js").decode("utf-8"), 'a();\nb();\nc("\u00e9");\nd();\n')
            self.assertEqual(json.loads(archive.read("manifest.json"))["version"], "1.2.0")

    def test_a_file_can_be_put_in_as_text(self):
        self.add("example", {"index.js": "//#text PAGE page/a.js\nuse(PAGE);\n", "page/a.js": 'say("\u00e9\\n");\n'})
        code, whole, _ = self.run_main("--print", "example")
        self.assertEqual(code, 0)
        self.assertEqual(whole, 'const PAGE = "say(\\"\\u00e9\\\\n\\");\\n";\nuse(PAGE);\n')

    def test_index_names_every_package_with_its_checksum(self):
        self.add("second", version="0.3.0")
        self.add("first")
        self.assertEqual(self.run_main(self.output)[0], 0)
        index = json.loads((self.output / "index.json").read_text(encoding="utf-8"))
        self.assertEqual(
            [(entry["id"], entry["version"], entry["file"]) for entry in index["extensions"]],
            [("first", "1.2.0", "first.mornye-ext"), ("second", "0.3.0", "second.mornye-ext")],
        )
        for entry in index["extensions"]:
            content = (self.output / entry["file"]).read_bytes()
            self.assertEqual(entry["sha256"], hashlib.sha256(content).hexdigest())

    def test_same_sources_give_the_same_bytes_anywhere(self):
        self.add("example")
        first = package_extensions.build(self.sources)
        moved = self.root / "elsewhere"
        shutil.copytree(self.sources, moved, copy_function=shutil.copyfile)
        self.assertEqual(package_extensions.build(moved), first)
        # The bytes themselves are part of the promise, not only their order.
        self.assertEqual(
            hashlib.sha256(first["example.mornye-ext"]).hexdigest(),
            "d8fd62aeacaa10f4497f2cc1594f3f5c14b646f7437247305b13c88ca0c7ff47",
        )

    def test_check_finds_changed_missing_and_left_over_packages(self):
        directory = self.add("example")
        self.assertEqual(self.run_main(self.output, "--check")[0], 1)
        self.run_main(self.output)
        self.assertEqual(self.run_main(self.output, "--check")[0], 0)
        (directory / "index.js").write_text("other();\n", encoding="utf-8")
        code, _, errors = self.run_main(self.output, "--check")
        self.assertEqual(code, 1)
        self.assertIn("example.mornye-ext", errors)
        self.run_main(self.output)
        (self.output / "gone.mornye-ext").write_bytes(b"old")
        self.assertIn("gone.mornye-ext", self.run_main(self.output, "--check")[2])

    def test_packages_of_removed_extensions_are_deleted(self):
        self.add("example")
        self.output.mkdir()
        (self.output / "gone.mornye-ext").write_bytes(b"old")
        (self.output / "notes.txt").write_text("kept", encoding="utf-8")
        self.run_main(self.output)
        self.assertEqual(
            sorted(path.name for path in self.output.iterdir()),
            ["example.mornye-ext", "index.json", "notes.txt"],
        )

    def test_print_shows_the_whole_script(self):
        self.add("example", {"index.js": "//#include src/b.js\n", "src/b.js": "b();"})
        self.assertEqual(self.run_main("--print", "example")[:2], (0, "b();\n"))

    def test_unusable_sources_are_refused(self):
        cases = {
            "missing include": {"index.js": "//#include src/none.js\n"},
            "include outside": {"index.js": "//#include ../../secret.js\n"},
            "included twice": {"index.js": "//#include src/b.js\n//#include src/b.js\n", "src/b.js": "b();\n"},
            "missing text": {"index.js": "//#text PAGE src/none.js\n"},
            "text without a name": {"index.js": "//#text src/b.js\n", "src/b.js": "b();\n"},
            "misspelled include": {"index.js": "// #include src/b.js\n", "src/b.js": "b();\n"},
            "other name": {"manifest.json": '{"name": "other", "version": "1.0.0"}'},
            "no version": {"manifest.json": '{"name": "example"}'},
            "broken manifest": {"manifest.json": "{"},
        }
        (self.root / "secret.js").write_text("secret();\n", encoding="utf-8")
        for name, files in cases.items():
            with self.subTest(name):
                shutil.rmtree(self.sources, ignore_errors=True)
                self.add("example", files)
                code, _, errors = self.run_main(self.output)
                self.assertEqual(code, 1)
                self.assertTrue(errors.startswith("package_extensions.py: "), errors)
                self.assertFalse(self.output.exists())

    def test_no_extensions_is_an_error(self):
        self.sources.mkdir()
        self.assertEqual(self.run_main(self.output)[0], 1)


class BundledExtensionsTest(unittest.TestCase):
    def test_coda_extensions_can_be_packaged(self):
        files = package_extensions.build(package_extensions.SOURCES)
        index = json.loads(files["index.json"])
        self.assertTrue(index["extensions"])
        for entry in index["extensions"]:
            with zipfile.ZipFile(io.BytesIO(files[entry["file"]])) as archive:
                manifest = json.loads(archive.read("manifest.json"))
                self.assertNotIn("#include", archive.read("index.js").decode("utf-8"))
            self.assertIs(manifest["capabilities"]["streaming"], True)

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_coda_extensions_pass_their_own_tests(self):
        result = subprocess.run(
            ["node", str(ROOT / "extensions" / "tests" / "run.js")],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            universal_newlines=True,
            timeout=120,
        )
        self.assertEqual(result.returncode, 0, result.stdout)


if __name__ == "__main__":
    unittest.main()
