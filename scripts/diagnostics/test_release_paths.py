"""Regression tests for the path checks shared by both release scripts."""

import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


CHECKER = Path(__file__).resolve().parents[1] / "check-release-paths.py"


class ReleasePathTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "release.zip"

    def check_result(self, expected_error=None):
        result = subprocess.run([sys.executable, CHECKER, self.path], capture_output=True, text=True)
        if expected_error is None:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(expected_error, result.stderr)
            self.assertNotIn("fixture", result.stdout + result.stderr)

    def test_temporary_paths_across_read_boundary(self):
        for root in ("/tmp/", "/private/tmp/"):
            for encoding in ("utf-8", "utf-16le", "utf-16be"):
                with self.subTest(root=root, encoding=encoding):
                    payload = (root + "fixture/Source.swift").encode(encoding)
                    with ZipFile(self.path, "w", ZIP_DEFLATED) as archive:
                        archive.writestr("App/LaunchNext", b"x" * (1024 * 1024 - 3) + payload)
                    self.check_result("local build path detected in LaunchNext")

    def test_local_and_central_extra_fields_are_checked_independently(self):
        marker = b"/Users/fixture/Build/"
        padding = b"_" * len(marker)
        entry = ZipInfo("App/Resource")
        entry.extra = struct.pack("<HH", 0xCAFE, len(marker)) + padding
        with ZipFile(self.path, "w") as archive:
            archive.writestr("App/First", b"clean")
            archive.writestr(entry, b"clean")
        self.check_result()
        original = self.path.read_bytes()
        # Replace one field without moving any offsets or altering the file data.
        self.assertEqual(original.count(padding), 2)
        for local in (True, False):
            with self.subTest(local=local):
                offset = original.index(padding) if local else original.rindex(padding)
                self.path.write_bytes(original[:offset] + marker + original[offset + len(marker):])
                with ZipFile(self.path) as archive:
                    self.assertEqual(archive.read(entry.filename), b"clean")
                    self.assertEqual(marker in archive.getinfo(entry.filename).extra, not local)
                self.check_result("ZIP local header" if local else "ZIP metadata")

    def test_invalid_local_header_fails_closed(self):
        with ZipFile(self.path, "w") as archive:
            archive.writestr("App/Resource", b"clean")
        self.path.write_bytes(b"XXXX" + self.path.read_bytes()[4:])
        self.check_result("could not read release ZIP")


if __name__ == "__main__":
    unittest.main()
