"""Check the release inventory against known build inputs and file bytes."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = (ROOT / ".github/workflows/release.yml").read_text()
sys.path.insert(0, str(ROOT / "scripts"))
from admit_release_sources import SOURCES
sys.path.pop(0)


class ReleaseInventories(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for name in ("layout", "mermaid"):
            (self.root / f"{name}-abc.tar.zst").write_bytes(name.encode())
        for name in ("docs", "examples"):
            with zipfile.ZipFile(self.root / f"roc-graph-layout-{name}-1.2.3.zip", "w") as archive:
                archive.writestr("src/test", name)
        self.command = [
            sys.executable, str(ROOT / "sbom/prepare.py"), "--dist", ".", "--output", "out",
            "--version", "1.2.3", "--compiler-tag", "0.1.0",
            "--compiler-sha256", "a" * 64,
        ]

    def inventories(self):
        subprocess.run(self.command, cwd=self.root, check=True)
        return {p.stem: json.loads(p.read_text()) for p in (self.root / "out").glob("*.json")}

    def test_known_dependencies_and_members(self):
        data = self.inventories()
        self.assertEqual(set(data), {"layout", "mermaid", "examples", "docs", "manual"})
        for role, inventory in data.items():
            items = {c["id"]: c for c in inventory["components"]}
            edges = {(e["from"], e["to"]): e for e in inventory["relationships"]}
            self.assertEqual(set(items), {child for _, child in edges})
            self.assertTrue(all(parent in items or parent == "Subject" for parent, _ in edges))
            self.assertEqual(edges["basic-cli", "legacy-http"]["scope"], "build")
            for key, source in SOURCES.items():
                if key == "font" and role not in ("mermaid", "examples"):
                    self.assertNotIn("roc-font", items)
                    continue
                item = items["roc-font" if key == "font" else key]
                self.assertEqual((item["version"], item["download"], item["sha256"]),
                                 (source.tag, source.canonical_url, source.sha256))
            self.assertEqual("compiler" in items, role in ("layout", "mermaid", "docs"))
            if "compiler" in items:
                self.assertEqual(items["compiler"]["sha256"], "a" * 64)
                self.assertEqual(items["compiler"]["version"], "0.1.0")
                self.assertEqual(
                    items["compiler"]["download"],
                    "https://github.com/roc-lang/roc/releases/download/0.1.0/roc-linux_x86_64-0.1.0.tar.gz",
                )
            if role in ("docs", "examples"):
                self.assertEqual(edges["Subject", "member-1"]["relation"], "contains")
                self.assertEqual(items["member-1"]["sha256"], hashlib.sha256(role.encode()).hexdigest())
            if role == "examples":
                self.assertIn(("Subject", "mermaid"), edges)
                self.assertIn(("mermaid", "roc-font"), edges)
                for key in ("layout", "mermaid"):
                    self.assertEqual(items[key]["sha256"], hashlib.sha256(key.encode()).hexdigest())
            if role == "manual":
                self.assertEqual({g["component"] for g in inventory["unavailable_sboms"]}, {"stable", "roc-docs"})
                self.assertEqual(sum(e["relation"] == "contains" for e in edges.values()), 4)

    def test_ambiguous_bundles_and_unsafe_members_fail(self):
        duplicate = self.root / "layout-second.tar.zst"
        duplicate.touch()
        self.assertNotEqual(subprocess.run(self.command, cwd=self.root, capture_output=True).returncode, 0)
        duplicate.unlink()
        with zipfile.ZipFile(self.root / "roc-graph-layout-docs-1.2.3.zip", "a") as archive:
            archive.writestr("../outside", "bad")
        result = subprocess.run(self.command, cwd=self.root, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"Invalid ZIP member", result.stderr)

    def test_only_merge_evidence_from_one_build(self):
        script = WORKFLOW.split("        id: evidence\n")[1].split("        run: |\n")[1].split("      - name:")[0]
        dist = self.root / "dist"
        dist.mkdir()
        env = dict(os.environ, ASSETS="example", GITHUB_OUTPUT=str(self.root / "outputs"))
        for name in ("layout", "mermaid", "docs", "examples", "manual"):
            env[name.upper()] = name
            (self.root / name).write_text(json.dumps({
                "format": "fixture", "source": "same", "generator": "same", "producer": "same",
                "subjects": [name], "dependencies": [], "coverage": [],
            }))

        def merge():
            return subprocess.run(["bash", "-eo", "pipefail", "-c", textwrap.dedent(script)],
                                  cwd=self.root, env=env, capture_output=True)

        self.assertEqual(merge().returncode, 0)
        self.assertEqual(len(json.loads((dist / "sbom-evidence.json").read_text())["subjects"]), 5)
        path = self.root / "manual"
        path.write_text(json.dumps(dict(json.loads(path.read_text()), producer="different")))
        self.assertNotEqual(merge().returncode, 0)
