"""CI, docs, benchmarks, fuzzing, and releases pin the versioned Roc release.

Nightly compatibility runs separately in nightly.yml to catch upstream Roc
main regressions without blocking PRs or releases.
"""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

from scripts import setup_roc_release as stable


CI = Path(".github/workflows/ci.yml")
RELEASE = Path(".github/workflows/release.yml")
DOCS = Path(".github/workflows/docs.yml")
BENCH = Path(".github/workflows/bench.yml")
FUZZ = Path(".github/workflows/fuzz.yml")
NIGHTLY = Path(".github/workflows/nightly.yml")
BLUEPRINT = Path("Blueprint.roc")

TAG = "1.23.4"
ASSET = {"name": f"roc-linux_x86_64-{TAG}.tar.gz", "size": 17, "digest": "sha256:" + "f" * 64}
RELEASE_META = {"tag_name": TAG, "draft": False, "immutable": True, "prerelease": False, "assets": [ASSET]}


class StableSelectionTests(unittest.TestCase):
    def test_selects_future_release_and_preserves_archive_identity(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary) / "output"
            subprocess.run(
                [sys.executable, "scripts/setup_roc_release.py", "select"],
                input=json.dumps(RELEASE_META), text=True, check=True,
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
                stable.select({**RELEASE_META, **invalid})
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
                "INSTALLED_ROC": str(compiler), "ROC_RELEASE": json.dumps(stable.select(RELEASE_META)),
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


class PinnedVersionedWorkflowTests(unittest.TestCase):
    def test_all_primary_workflows_pin_the_blueprint_roc_release(self):
        blueprint = BLUEPRINT.read_text()
        match = re.search(r'Recipes\.roc_release\("([^"]+)"\)', blueprint)
        self.assertIsNotNone(match)
        pinned = match.group(1)
        stable.archive_root(pinned)
        for workflow in (CI, RELEASE, DOCS, BENCH, FUZZ):
            with self.subTest(workflow=workflow):
                text = workflow.read_text()
                self.assertIn(f'ROC_VERSION: "{pinned}"', text)
                self.assertNotIn("repos/roc-lang/nightlies", text)
                self.assertNotIn("select-nightly.yml", text)

    def test_release_workflow_verifies_pinned_compiler_and_unbundled_packages(self):
        release = RELEASE.read_text()
        build, rest = release.split("\n  test-bundle:\n", 1)
        bundle, publish = rest.split("\n  publish:\n", 1)
        self.assertIn('repos/roc-lang/roc/releases/tags/${REQUESTED_VERSION}', build)
        self.assertIn("python3 scripts/setup_roc_release.py select", build)
        self.assertIn("python3 scripts/setup_roc_release.py verify", build)
        self.assertIn("needs: [build]", bundle)
        self.assertIn("python3 scripts/setup_roc_release.py verify", bundle)
        self.assertIn("dist/layout-*.tar.zst dist/mermaid-*.tar.zst", bundle)
        self.assertIn("roc check main.roc", bundle)
        self.assertIn("roc test main.roc --opt=dev", bundle)
        self.assertIn("blueprint run test-bundle", bundle)
        self.assertIn("needs:\n      - build\n      - test-bundle", publish)
        self.assertIn("roc-version: ${{ fromJSON(needs.build.outputs.compiler).tag }}", release)

    def test_ci_keeps_required_status_check_names_and_nightly_stays_separate(self):
        ci = CI.read_text()
        self.assertIn("os: [ubuntu-24.04, macos-15]", ci)
        self.assertIn("name: Check (${{ matrix.os }})", ci)
        self.assertIn("name: Node editor browser tests", ci)
        self.assertIn("name: Mermaid independent oracle", ci)
        self.assertEqual(ci.count("version: ${{ env.ROC_VERSION }}"), 3)
        nightly = NIGHTLY.read_text()
        self.assertIn("release-compatibility.yml@", nightly)
        self.assertIn("roc-version: ${{ inputs.nightly-tag || 'latest-nightly' }}", nightly)
        self.assertIn("schedule:", nightly)
