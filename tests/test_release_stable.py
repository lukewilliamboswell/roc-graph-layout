"""The versioned compiler must work with both source packages and release archives."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from scripts import setup_roc_release as stable


WORKFLOW = Path(".github/workflows/release.yml")
TAG = "1.23.4"
ASSET = {"name": f"roc-linux_x86_64-{TAG}.tar.gz", "size": 17, "digest": "sha256:" + "f" * 64}
RELEASE = {"tag_name": TAG, "draft": False, "immutable": True, "prerelease": False, "assets": [ASSET]}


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
            {"draft": True}, {"prerelease": True}, {"immutable": False}, {"assets": []}, {"assets": [ASSET, ASSET]},
            {"assets": [dict(ASSET, size=0)]}, {"assets": [dict(ASSET, digest=None)]},
            {"assets": [dict(ASSET, digest="sha256:abc")]},
            {"assets": [dict(ASSET, name="roc-linux_arm64-1.23.4.tar.gz")]},
        ]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                stable.select({**RELEASE, **invalid})
        for tag in ["", "nightly", "0.1", "1.2.3-rc1", "01.2.3", "1.2.3\npath=bad", "../rogue"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                stable.archive_root(tag)

    def test_checks_archive_identity_and_path_before_executing_the_compiler(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stable_dir = root / "release"
            stable_dir.mkdir()
            marker = root / "invoked"
            compiler = stable_dir / "roc"
            compiler.write_text('#!/bin/sh\necho yes > "$MARKER"\necho "Roc compiler version $VERSION"\n')
            compiler.chmod(0o755)
            nightly = root / "roc"
            nightly.write_text('#!/bin/sh\necho nightly > "$MARKER"\n')
            nightly.chmod(0o755)
            environment = {
                **os.environ, "PATH": os.pathsep.join([str(stable_dir), str(root)]),
                "INSTALLED_TAG": TAG, "INSTALLED_SHA256": ASSET["digest"][7:],
                "INSTALLED_ROC": str(compiler), "ROC_RELEASE": json.dumps(stable.select(RELEASE)),
                "MARKER": str(marker), "VERSION": TAG,
            }

            def verify(**changes):
                return subprocess.run(
                    [sys.executable, "scripts/setup_roc_release.py", "verify"],
                    env={**environment, **changes}, capture_output=True, text=True,
                )

            for incorrect in [
                {"INSTALLED_TAG": ""}, {"INSTALLED_TAG": "0.1.0"},
                {"INSTALLED_SHA256": "0" * 64}, {"INSTALLED_SHA256": ""},
                {"INSTALLED_ROC": ""}, {"PATH": os.pathsep.join([str(root), str(stable_dir)])},
            ]:
                with self.subTest(incorrect=incorrect):
                    self.assertNotEqual(verify(**incorrect).returncode, 0)
                    self.assertFalse(marker.exists())
            wrong = verify(VERSION="nightly")
            self.assertNotEqual(wrong.returncode, 0)
            self.assertIn("Expected Roc", wrong.stderr)
            self.assertEqual(marker.read_text(), "yes\n")
            verified = verify()
            self.assertEqual(verified.returncode, 0, verified.stderr)
            self.assertIn(f"Verified Roc compiler version {TAG} ({ASSET['digest']})", verified.stdout)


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
        self.assertIn("if: needs.stable.result != 'success' || ", bundle)
        verify = "python3 scripts/setup_roc_release.py verify"
        for job, selected in [(source, "steps.select.outputs.compiler"), (bundle, "needs.stable.outputs.compiler")]:
            before, install = job.split("id: stable_roc")
            self.assertIn(f"{selected} == '' || !fromJSON({selected}).tag\n        run: exit 1", before)
            action, checks = install.split(verify)
            self.assertRegex(action, r"uses: lukewilliamboswell/roc-automation/actions/setup-roc-nightly@[a-f0-9]{40}\n")
            self.assertIn("nightly-tag: ${{ fromJSON(" + selected + ").tag }}", action)
            self.assertIn("ROC_RELEASE: ${{ " + selected + " }}", action)
            for variable, output in [("TAG", "tag"), ("SHA256", "sha256"), ("ROC", "roc")]:
                self.assertIn("INSTALLED_" + variable + ": ${{ steps.stable_roc.outputs." + output + " }}", action)
            self.assertIn("roc test ", checks)
        nightly, stable_bundle = bundle.split(verify)
        self.assertIn("blueprint run test-bundle", nightly)
        self.assertIn("roc test main.roc --opt=dev", stable_bundle)
        self.assertIn("blueprint run test-bundle", stable_bundle)
        self.assertIn("needs:\n      - build\n      - stable\n      - test-bundle", publish)
