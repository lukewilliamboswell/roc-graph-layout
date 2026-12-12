"""The versioned compiler must work with both source packages and release archives."""

import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

from scripts import setup_roc_release as stable


WORKFLOW = Path(".github/workflows/release.yml")
TAG = "1.23.4"
ASSET = {"name": f"roc-linux_x86_64-{TAG}.tar.gz", "size": 17, "digest": "sha256:" + "f" * 64}
RELEASE = {"tag_name": TAG, "draft": False, "prerelease": False, "assets": [ASSET]}


class StableSelectionTests(unittest.TestCase):
    def test_selects_future_release_and_preserves_archive_identity(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary) / "output"
            subprocess.run(
                [sys.executable, "scripts/setup_roc_release.py", "select"],
                input=json.dumps(RELEASE), text=True, check=True,
                env={**os.environ, "GITHUB_OUTPUT": str(output)},
            )
            name, selection = output.read_text().split("=", 1)
            self.assertEqual(name, "compiler")
            self.assertEqual(json.loads(selection), {
                "tag": TAG, "size": ASSET["size"], "digest": ASSET["digest"],
            })

    def test_rejects_nonfinal_versions_and_unverified_assets(self):
        for invalid in [
            {"draft": True}, {"prerelease": True}, {"assets": []}, {"assets": [ASSET, ASSET]},
            {"assets": [dict(ASSET, size=0)]}, {"assets": [dict(ASSET, digest=None)]},
            {"assets": [dict(ASSET, digest="sha256:abc")]},
            {"assets": [dict(ASSET, name="roc-linux_arm64-1.23.4.tar.gz")]},
        ]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                stable.select({**RELEASE, **invalid})
        for tag in ["nightly", "0.1", "1.2.3-rc1", "01.2.3", "1.2.3\npath=bad", "../rogue"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                stable.archive_root(tag)

    def test_verifies_bytes_before_execution_and_checks_the_executable_version(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(subprocess, "check_output") as version:
            root = Path(tmp)
            archive = root / "compiler.tar.gz"
            with tarfile.open(archive, "w:gz") as bundle:
                exe = tarfile.TarInfo(f"roc-linux_x86_64-{TAG}/roc")
                exe.size = 3
                bundle.addfile(exe, io.BytesIO(b"roc"))
                bundle.addfile(tarfile.TarInfo("unexpected"))
            size = archive.stat().st_size
            digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
            for length, checksum in [(size + 1, digest), (size, "sha256:" + "0" * 64)]:
                with self.assertRaises(ValueError):
                    stable.verify_and_extract(archive, root, TAG, length, checksum)
            version.assert_not_called()
            version.return_value = "Roc compiler version nightly\n"
            with self.assertRaisesRegex(ValueError, "Expected Roc"):
                stable.verify_and_extract(archive, root, TAG, size, digest)
            other = root / "second"
            other.mkdir()
            version.return_value = f"Roc compiler version {TAG}\n"
            self.assertEqual(stable.verify_and_extract(archive, other, TAG, size, digest), other)
            version.assert_called_with([other / "roc", "version"], text=True)
            self.assertTrue(os.access(other / "roc", os.X_OK))
            self.assertFalse((other / "unexpected").exists())


class StableWorkflowTests(unittest.TestCase):
    def test_stable_checks_are_required_for_release(self):
        release = WORKFLOW.read_text()
        source = release.split("\n  stable:\n", 1)[1].split("\n  build:\n", 1)[0]
        bundle, publish = release.split("\n  test-bundle:\n", 1)[1].split("\n  publish:\n", 1)
        self.assertEqual(release.count("repos/roc-lang/roc/releases/latest"), 1)
        self.assertIn("contents: read", source)
        self.assertNotIn("needs:", source)
        self.assertNotIn("workflow_dispatch", source)
        for name in ("package", "package-mermaid"):
            self.assertIn(f"roc check {name}/main.roc", source)
            self.assertIn(f"roc test {name}/main.roc --opt=dev", source)
        self.assertIn("needs: [build, stable]", bundle)
        self.assertIn("needs.stable.outputs.compiler", bundle)
        self.assertIn("dist/layout-*.tar.zst dist/mermaid-*.tar.zst", bundle)
        nightly, stable_bundle = bundle.split("python3 scripts/setup_roc_release.py install")
        self.assertIn("blueprint run test-bundle", nightly)
        self.assertIn("roc test main.roc --opt=dev", stable_bundle)
        self.assertIn("blueprint run test-bundle", stable_bundle)
        self.assertIn("needs:\n      - build\n      - stable\n      - test-bundle", publish)
