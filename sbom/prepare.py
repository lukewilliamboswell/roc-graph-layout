"""Expand reviewed release metadata into one Blueprint composition per subject.

The shared action inventories .tar.zst members and binds each finished file.
Only ZIP member bytes, sibling bundle hashes and compiler pins vary per release.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import stat
import zipfile


def read_metadata(name):
    return json.loads(Path(__file__).with_name(name).read_text(encoding="utf-8"))


def component(key, fields):
    return {
        "id": key, "kind": "library", "origin": "reviewed", "target": "" if "origin" in fields else "source",
        "producer": "NOASSERTION", "copyright": "NOASSERTION", "attribution": "NOASSERTION",
        "license": "NOASSERTION", "license_url": "", "package_url": "", "source_refs": [],
        "modified": "", "identity": fields.get("download", ""), "download": "", "sha256": "",
        **{k: v for k, v in fields.items() if k not in ("gap", "contact")},
    }


def contains(key, basis):
    return {"from": "Subject", "to": key, "relation": "contains", "scope": "", "basis": basis}


def zip_members(path, components, relationships):
    # Mirror Blueprint's source member identities, without extracting any files.
    names = set()
    total = 0
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            name = entry.filename
            if entry.is_dir():
                continue
            if (name in names or name != entry.orig_filename or "\\" in name
                    or any(part in ("", ".", "..") for part in name.split("/"))
                    or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)):
                raise ValueError(f"Invalid ZIP member {name!r}")
            # Use the same member and expanded byte limits as sbom-sidecars.
            total += entry.file_size
            if len(names) >= 4096 or total > 1024**3:
                raise ValueError(f"ZIP inventory exceeds the release limits for {path}")
            names.add(name)
            with archive.open(entry) as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            key = f"member-{len(names)}"
            components.append(component(key, {
                "kind": "file", "name": name, "version": f"sha256-{digest}",
                "identity": f"urn:blueprint:archive-member:{name}:{digest}",
                "download": "NOASSERTION", "sha256": digest,
            }))
            relationships.append(contains(key, "Regular file in the distributed ZIP."))
    if not names:
        raise ValueError(f"Empty ZIP {path}")


def prepare(args, metadata, subjects, role):
    subject = subjects[role]
    dependencies = {
        "Subject": metadata["dependencies"] | subject["dependencies"],
        "basic-cli": metadata["platform_dependencies"],
    }
    if "transitive" in subject:
        sibling = subject["transitive"]
        dependencies[sibling] = {
            key: basis for key, basis in subjects[sibling]["dependencies"].items()
            if key != "nightly"
        }
    relationships = [
        {"from": parent, "to": child, "relation": "dependsOn", "scope": "build", "basis": basis}
        for parent, children in dependencies.items() for child, basis in children.items()
    ]
    relationships.extend(contains(key, "Embedded typeface in the rendered manual.")
                         for key in subject.get("contains", []))
    keys = dict.fromkeys(edge["to"] for edge in relationships)
    records = {key: metadata["components"][key] for key in keys}
    components = [component(key, fields) for key, fields in records.items()]
    programs = {item["origin"]: item["id"] for item in components if item["origin"].startswith("program:")}
    inputs = []
    for name, reason in metadata["inputs"].items():
        key = programs.get(name, "")
        if name.startswith(("roc-package:", "build-source:roc-")):
            key = "basic-cli"
        if key:
            reason = dependencies["Subject"][key]
        inputs.append({"input": name, "component": key, "reason": reason})

    coverage = [{
        "component": "Subject", "aspect": "dependencies", "scope": "release-build",
        "status": "incomplete", "contact": metadata["contact"],
        "reason": "Build dependencies omit host utilities and the full native closure of the build environment.",
    }]
    if "contains" in subject:
        coverage.append({
            "component": "Subject", "aspect": "assembly", "scope": "pdf",
            "status": "incomplete", "contact": metadata["contact"],
            "reason": "The embedded faces were reviewed by name. PDF subset bytes and other resources have no separate inventory.",
        })
    unavailable = []
    for key, fields in records.items():
        if "gap" in fields:
            gap = {"component": key, "reason": fields["gap"], "contact": fields.get("contact", metadata["contact"])}
            coverage.append(dict(gap, aspect="dependencies", scope=key, status="unknown"))
            if key in programs.values():
                unavailable.append(gap)

    if "archive" in subject:
        zip_members(args.dist / subject["archive"].format(version=args.version), components, relationships)
    return {
        "profile": metadata["profile"], "components": components, "relationships": relationships,
        "inputs": inputs, "coverage": coverage, "unavailable_sboms": unavailable, "imported_documents": [],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--compiler-tag", required=True)
    parser.add_argument("--compiler-sha256", required=True)
    args = parser.parse_args()
    metadata = read_metadata("composition.json")
    subjects = read_metadata("subjects.json")

    tag = args.compiler_tag
    if not re.fullmatch(r"nightly-\d{4}-\d{2}-\d{2}-[0-9a-f]+", tag):
        raise ValueError("Expected a dated Roc nightly tag")
    if not re.fullmatch(r"[0-9a-f]{64}", args.compiler_sha256):
        raise ValueError("Expected the downloaded Linux compiler archive SHA-256")
    archive = f"roc_nightly-linux_x86_64-{tag.removeprefix('nightly-')}.tar.gz"
    metadata["components"]["nightly"].update(
        version=tag, download=f"https://github.com/roc-lang/nightlies/releases/download/{tag}/{archive}",
        sha256=args.compiler_sha256,
    )
    for role in ("layout", "mermaid"):
        path, = args.dist.glob(f"{role}-*.tar.zst")
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        metadata["components"][role].update(
            version=args.version, sha256=digest,
            download=f"https://github.com/lukewilliamboswell/roc-graph-layout/releases/download/{args.version}/{path.name}",
        )

    args.output.mkdir(parents=True, exist_ok=True)
    for role in subjects:
        data = prepare(args, metadata, subjects, role)
        (args.output / f"{role}.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
