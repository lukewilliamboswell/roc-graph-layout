"""Select the latest final Roc release for both Ubuntu x86-64 jobs.

The shared installer verifies the archive for an exact tag. Check its outputs
against the single selection and ensure the installed compiler is first on PATH.
"""

import json
import os
import re
import shutil
import subprocess
import sys


def archive_root(tag):
    if not isinstance(tag, str) or not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", tag):
        raise ValueError("Expected a final Roc version")
    return f"roc-linux_x86_64-{tag}"


def validate(tag, size, digest):
    archive_root(tag)
    if type(size) is not int or size <= 0:
        raise ValueError("Invalid compiler archive size")
    if not isinstance(digest, str) or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError("Missing or invalid compiler SHA-256")
    return {"tag": tag, "size": size, "digest": digest}


def select(release):
    if release["draft"] is not False or release["prerelease"] is not False or release.get("immutable") is not True:
        raise ValueError("Expected a published immutable stable Roc release")
    tag = release["tag_name"]
    name = archive_root(tag) + ".tar.gz"
    asset, = [item for item in release["assets"] if item["name"] == name]
    return validate(tag, asset["size"], asset["digest"])


def verify(selection, tag, sha256, compiler):
    expected = validate(**selection)
    if tag != expected["tag"] or "sha256:" + sha256 != expected["digest"]:
        raise ValueError("The installed Roc archive differs from the selected release")
    if not compiler or shutil.which("roc") != compiler:
        raise ValueError("The installed Roc compiler must be first on PATH")
    version = subprocess.check_output([compiler, "version"], text=True).strip()
    if version != f"Roc compiler version {tag}":
        raise ValueError(f"Expected Roc {tag}, got {version!r}")
    print(f"Verified {version} (sha256:{sha256})")


if __name__ == "__main__":
    if sys.argv[1:] == ["select"]:
        selection = select(json.load(sys.stdin))
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as outputs:
            print("compiler=" + json.dumps(selection), file=outputs)
    elif sys.argv[1:] == ["verify"]:
        verify(json.loads(os.environ["ROC_RELEASE"]), os.environ["INSTALLED_TAG"],
               os.environ["INSTALLED_SHA256"], os.environ["INSTALLED_ROC"])
    else:
        raise SystemExit("Expected select or verify")
