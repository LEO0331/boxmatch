import json
import pathlib
import tempfile
import unittest
from unittest.mock import patch
import release_integrity as release


class ReleaseIntegrityTest(unittest.TestCase):
    def test_manifest_and_critical_asset_verification(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for name in release.CRITICAL:
                (root / name).write_bytes(name.encode())
            checksum = release.create(root, "revision")
            with patch.object(release, "fetch", side_effect=lambda _, path, __: (root / path).read_bytes()):
                release.verify_pages("https://example.invalid", "revision", checksum)
                (root / "main.dart.js").write_bytes(b"tampered")
                with self.assertRaises(ValueError):
                    release.verify_pages("https://example.invalid", "revision", checksum)
                with self.assertRaises(ValueError):
                    release.verify_pages("https://example.invalid", "wrong", checksum)

    def test_budget_and_health_revision(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for name in release.CRITICAL:
                (root / name).write_bytes(b"example")
            with patch.object(release, "RAW_BUDGET", 1):
                with self.assertRaises(ValueError):
                    release.create(root, "revision")
        with patch.object(release, "fetch", return_value=json.dumps({"ok": True, "revision": "old"}).encode()):
            with self.assertRaises(ValueError):
                release.verify_api("https://example.invalid", "new")
