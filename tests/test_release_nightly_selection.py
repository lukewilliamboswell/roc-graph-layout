import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


FUZZ = Path(".github/workflows/fuzz.yml")
SELECT = Path(".github/workflows/select-nightly.yml")
CI = Path(".github/workflows/ci.yml")
RELEASE = Path(".github/workflows/release.yml")
DOCS = Path(".github/workflows/docs.yml")
NOV7 = "nightly-2026-11-07-ad3a5d2"
NOV9 = "nightly-2026-11-09-9e85de7"
GH_ARGS = ["api", "--hostname", "github.com", "repos/roc-lang/nightlies/releases/latest", "--jq", ".tag_name | tojson"]


def resolver_shell(workflow):
    lines = workflow.read_text().splitlines()
    subject = {RELEASE: "release", SELECT: "latest"}[workflow]
    start = lines.index(f"      - name: Resolve the {subject} compiler")
    start = lines.index("        run: |", start) + 1
    body = []
    for line in lines[start:]:
        if line and not line.startswith("          "):
            break
        body.append(line[10:] if line else "")
    return "\n".join(body) + "\n"


class LatestNightlyChecks:
    """Both workflows must validate a single lookup before writing job outputs."""

    def run_selection(self, requested, latest=NOV9, raw_output=None, gh_code=0):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            calls, output, marker = root / "calls.json", root / "output", root / "executed"
            output.write_text("existing=preserved\n")
            gh = root / "gh"
            gh.write_text("#!" + sys.executable + "\n" +
                          "import json,os,pathlib,sys\n"
                          "with open(os.environ['GH_CALLS'],'a') as calls: calls.write(json.dumps(sys.argv[1:])+'\\n')\n"
                          "sys.stdout.write(os.environ['GH_STUB_OUTPUT'])\n"
                          "raise SystemExit(int(os.environ['GH_STUB_CODE']))\n")
            gh.chmod(0o755)
            environment = {**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"],
                           "REQUESTED_NIGHTLY": requested, "GITHUB_OUTPUT": str(output),
                           "GH_CALLS": str(calls), "GH_STUB_CODE": str(gh_code),
                           "GH_STUB_OUTPUT": json.dumps(latest) + "\n" if raw_output is None else raw_output,
                           "INJECTION_MARKER": str(marker), "PYTHONDONTWRITEBYTECODE": "1"}
            result = subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail"],
                                    input=resolver_shell(self.workflow), env=environment, text=True,
                                    capture_output=True, timeout=5)
            return result, output.read_text(), [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else None, marker.exists()

    def test_empty_selects_official_latest_once(self):
        result, output, calls, executed = self.run_selection("")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [GH_ARGS])
        self.assertEqual(output, "existing=preserved\ntag=" + NOV9 + "\n")
        self.assertFalse(executed)

    def test_malformed_latest_metadata_cannot_become_output(self):
        for latest in ("", "0.1.0", NOV9 + "-safe", NOV9 + "\n", NOV9 + "\ntag=forged", "nightly-2026-02-30-abcdef0",
                       '$(touch "$INJECTION_MARKER")', None, [], 7):
            with self.subTest(latest=latest):
                result, output, calls, executed = self.run_selection("", latest=latest)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "existing=preserved\n")
                self.assertEqual(calls, [GH_ARGS])
                self.assertFalse(executed)
        result, output, calls, executed = self.run_selection("", raw_output="not JSON")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "existing=preserved\n")
        self.assertEqual(calls, [GH_ARGS])
        self.assertFalse(executed)

    def test_latest_request_failure_cannot_use_valid_partial_output(self):
        result, output, calls, executed = self.run_selection("", gh_code=7)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "existing=preserved\n")
        self.assertEqual(calls, [GH_ARGS])
        self.assertFalse(executed)


class SharedNightlySelectionTests(LatestNightlyChecks, unittest.TestCase):
    workflow = SELECT

    def test_shared_resolver_always_selects_latest_even_with_an_override_in_the_environment(self):
        result, output, calls, executed = self.run_selection(NOV7)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [GH_ARGS])
        self.assertEqual(output, "existing=preserved\ntag=" + NOV9 + "\n")
        self.assertFalse(executed)

    def test_ci_and_fuzz_share_one_selection_per_run(self):
        selector = SELECT.read_text()
        self.assertNotIn("${{", resolver_shell(SELECT))
        self.assertIn("nightly_tag: ${{ steps.nightly.outputs.tag }}", selector)
        self.assertIn("value: ${{ jobs.resolve.outputs.nightly_tag }}", selector)
        self.assertEqual(selector.count("repos/roc-lang/nightlies/releases/latest"), 1)
        for workflow in (CI, FUZZ):
            with self.subTest(workflow=workflow):
                caller = workflow.read_text()
                self.assertNotIn("inputs.nightly-tag", caller)
                self.assertNotIn("repos/roc-lang/nightlies/releases/latest", caller)
                self.assertEqual(caller.count("uses: ./.github/workflows/select-nightly.yml"), 1)

    def test_scheduled_fuzz_jobs_use_the_selection_and_keep_the_branch_guard(self):
        resolve, matrix = FUZZ.read_text().split("\n  routing:\n")
        self.assertIn("github.event.repository.default_branch", resolve)
        self.assertIn("    needs: resolve\n", matrix)
        self.assertIn("if: needs.resolve.outputs.nightly_tag == ''\n        run: exit 1", matrix)
        self.assertEqual(matrix.count("actions/setup-roc-nightly@"), 1)
        self.assertIn("nightly-tag: ${{ needs.resolve.outputs.nightly_tag }}", matrix)

    def test_consumers_require_the_selected_nightly(self):
        ci = CI.read_text()
        self.assertEqual(ci.count("actions/setup-roc-nightly@"), 3)
        self.assertIn("os: [ubuntu-24.04, macos-15]", ci)
        jobs = re.split(r"^  ([a-z0-9-]+):$", ci.split("\njobs:\n", 1)[1], flags=re.M)
        by_name = dict(zip(jobs[1::2], jobs[2::2]))
        for name in ("check", "editor-e2e", "mermaid-oracle"):
            with self.subTest(name=name):
                job = by_name[name]
                self.assertIn("    needs: resolve\n    if: ${{ !cancelled() }}", job)
                self.assertIn(
                    "    steps:\n"
                    "      - name: Require a selected nightly\n"
                    "        if: needs.resolve.result != 'success' || needs.resolve.outputs.nightly_tag == ''\n"
                    "        run: exit 1\n", job)
                self.assertRegex(
                    job, r"actions/setup-roc-nightly@[a-f0-9]{40}\n"
                    r"        with:\n"
                    r"          nightly-tag: \$\{\{ needs\.resolve\.outputs\.nightly_tag \}\}\n")


class ReleaseNightlySelectionTests(LatestNightlyChecks, unittest.TestCase):
    workflow = RELEASE

    def test_explicit_canonical_tags_never_query_latest(self):
        for tag in (NOV7, NOV9, "nightly-2024-02-29-" + "a" * 40):
            with self.subTest(tag=tag):
                result, output, calls, executed = self.run_selection(tag, gh_code=99)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNone(calls)
                self.assertEqual(output, "existing=preserved\ntag=" + tag + "\n")
                self.assertFalse(executed)

    def test_malformed_explicit_tags_leave_outputs_untouched(self):
        invalid = ["latest", " " + NOV7, NOV7 + " ", "nightly-2026-11-07-abcdef",
                   "nightly-2026-11-07-" + "a" * 41, "nightly-2026-11-07-ABCDEF0",
                   "nightly-0000-11-07-abcdef0", "nightly-2026-13-07-abcdef0",
                   "nightly-2026-04-31-abcdef0", "nightly-2025-02-29-abcdef0",
                   "nightly-2026-1-07-abcdef0", "nightly-2026-11-7-abcdef0",
                   NOV7 + "\n", NOV7 + "\r", "\n" + NOV7, NOV7 + "\ntag=forged",
                   '$(touch "$INJECTION_MARKER")', '`touch "$INJECTION_MARKER"`',
                   NOV7 + ';touch "$INJECTION_MARKER"', NOV7 + '";touch "$INJECTION_MARKER";#']
        for tag in invalid:
            with self.subTest(tag=repr(tag)):
                result, output, calls, executed = self.run_selection(tag)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "existing=preserved\n")
                self.assertIsNone(calls)
                self.assertFalse(executed)

    def test_single_selection_is_wired_to_build_archive_test_and_site(self):
        release, docs = RELEASE.read_text(), DOCS.read_text()
        self.assertIn("REQUESTED_NIGHTLY: ${{ inputs.nightly-tag }}", release)
        self.assertNotIn("${{", resolver_shell(RELEASE))
        self.assertIn("nightly_tag: ${{ steps.nightly.outputs.tag }}", release)
        self.assertEqual(release.count("nightly-tag: ${{ steps.nightly.outputs.tag }}"), 1)
        self.assertEqual(release.count("nightly-tag: ${{ needs.build.outputs.nightly_tag }}"), 2)
        self.assertIn("uses: ./.github/workflows/docs.yml\n    with:\n      nightly-tag: ${{ needs.build.outputs.nightly_tag }}", release)
        self.assertIn("nightly-tag: ${{ inputs.nightly-tag }}", docs)
        self.assertIn("type: string\n        default: ''", docs)
        self.assertIn("required: false\n        type: string\n        default: ''", release)


if __name__ == "__main__":
    unittest.main()
