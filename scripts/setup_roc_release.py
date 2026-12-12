"""Install the stable Roc compiler for the Ubuntu x86-64 release jobs.

Select once, then verify both downloads against that selection. The shared
setup-roc-nightly action handles the separate nightly compiler.
"""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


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
    if release["draft"] is not False or release["prerelease"] is not False:
        raise ValueError("Expected a published stable Roc release")
    tag = release["tag_name"]
    name = archive_root(tag) + ".tar.gz"
    asset, = [item for item in release["assets"] if item["name"] == name]
    return validate(tag, asset["size"], asset["digest"])


def verify_and_extract(archive, directory, tag, size, digest):
    if archive.stat().st_size != size:
        raise ValueError("Roc archive size mismatch")
    actual = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            actual.update(chunk)
    if "sha256:" + actual.hexdigest() != digest:
        raise ValueError("Roc archive SHA-256 mismatch")
    # Linux ships a standalone compiler. Never extract auxiliary files,
    # links or paths supplied by the archive.
    compiler = directory / "roc"
    with tarfile.open(archive, "r:gz") as bundle:
        member = bundle.getmember(archive_root(tag) + "/roc")
        if not member.isfile():
            raise ValueError("Expected a regular compiler executable")
        with bundle.extractfile(member) as source, compiler.open("xb") as target:
            shutil.copyfileobj(source, target)
    compiler.chmod(0o700)
    version = subprocess.check_output([compiler, "version"], text=True).strip()
    if version != f"Roc compiler version {tag}":
        raise ValueError(f"Expected Roc {tag}, got {version!r}")
    print(f"Verified {version} ({digest})")
    return compiler.parent


def install(tag, size, digest):
    validate(tag, size, digest)
    name = archive_root(tag) + ".tar.gz"
    directory = Path(tempfile.mkdtemp(prefix="roc-release-", dir=os.environ["RUNNER_TEMP"]))
    archive = directory / name
    subprocess.run([
        "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3",
        "--proto", "=https", "--output", archive,
        f"https://github.com/roc-lang/roc/releases/download/{tag}/{name}",
    ], check=True)
    binary_dir = verify_and_extract(archive, directory, tag, size, digest)
    with open(os.environ["GITHUB_PATH"], "a", encoding="utf-8") as paths:
        print(binary_dir, file=paths)


if __name__ == "__main__":
    if sys.argv[1:] == ["select"]:
        selection = select(json.load(sys.stdin))
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as outputs:
            print("compiler=" + json.dumps(selection), file=outputs)
    elif sys.argv[1:] == ["install"]:
        install(**json.loads(os.environ["ROC_RELEASE"]))
    else:
        raise SystemExit("Expected select or install")
