#!/usr/bin/env python3
"""Exercise the release-identity scan against disposable copies of its inputs."""

import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCAN = ROOT / "Scripts/validate-release-identity.sh"
ARCHIVE = Path("docs/issue-131-review/publication-evidence/live-issue-snapshot.json")
RELEASE = Path("App/Configuration/Release.xcconfig")
DEBUG = Path("App/Configuration/Debug.xcconfig")
PLIST = Path("App/Resources/Info.plist")


class ReleaseIdentityTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "fixture"
        for relative in (ARCHIVE, RELEASE, DEBUG, PLIST):
            target = self.root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)
        self.archive = self.root / ARCHIVE

    def scan(self):
        return subprocess.run([SCAN], cwd=self.root, text=True, capture_output=True, timeout=15)

    def assert_rejected(self, diagnostic):
        result = self.scan()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(diagnostic, result.stderr)
        return result

    def test_approved_archive_passes_unchanged(self):
        result = self.scan()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(hashlib.sha256(self.archive.read_bytes()).hexdigest(),
                         "543b85a9697db99ff6c8f96e3fae921ea1f768106b43158d82dcc3fd92b71bf4")

    def test_changed_archive(self):
        with self.archive.open("ab") as archive:
            archive.write(b"\n")
        self.assert_rejected("Review archive SHA-256 mismatch")

    def test_missing_archive(self):
        self.archive.unlink()
        self.assert_rejected("Expected regular, non-symlink review archive")

    def test_directory_at_archive_path(self):
        self.archive.unlink()
        self.archive.mkdir()
        self.assert_rejected("Expected regular, non-symlink review archive")

    def test_symlink_to_approved_bytes(self):
        original = self.root.parent / "original.json"
        self.archive.rename(original)
        self.archive.symlink_to(original)
        self.assert_rejected("Expected regular, non-symlink review archive")

    def test_symlinked_archive_parent(self):
        original = self.root.parent / "original-directory"
        self.archive.parent.rename(original)
        self.archive.parent.symlink_to(original, target_is_directory=True)
        self.assert_rejected("Expected regular, non-symlink review archive")

    def test_matching_identity_elsewhere(self):
        setting = "APP_DISPLAY_NAME = "
        value = next(line[len(setting):] for line in (self.root / RELEASE).read_text().splitlines()
                     if line.startswith(setting))
        others = (ARCHIVE.with_name("other.json"), Path("copy") / ARCHIVE)
        for relative in others:
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(value.lower() + "\n")
        result = self.assert_rejected("Release display identity leaked")
        for relative in others:
            self.assertIn(f"{relative}:1:", result.stdout)

    def test_invalid_debug_identity(self):
        path = self.root / DEBUG
        path.write_text(path.read_text().replace("APP_DISPLAY_NAME = ", "APP_DISPLAY_NAME = Wrong "))
        self.assert_rejected("Debug display identity must append the internal suffix")

    def test_invalid_resource_binding(self):
        path = self.root / PLIST
        path.write_text(path.read_text().replace("$(APP_DISPLAY_NAME)", "incorrect"))
        self.assert_rejected("The application resource must consume identity through build settings")


if __name__ == "__main__":
    unittest.main()
