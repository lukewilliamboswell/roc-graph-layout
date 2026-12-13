"""Package the roc-signals build for direct opening and static hosting."""

import base64
import json
import re
import shutil
from functools import lru_cache
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "demo/dist"
GALLERY = {
    "mermaid_svg": "Mermaid flowchart",
    "mermaid_sequence": "Sequence diagram",
    "mermaid_class": "Class diagram",
    "mermaid_state": "State diagram",
    "mermaid_entity": "Entity relationships",
    "uml_component": "UML components",
    "uml_class": "UML classes",
}


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def data_url(mime, content):
    return f"data:{mime};base64," + base64.b64encode(content).decode("ascii")


def gallery():
    examples = ROOT.parent / "examples"
    return {
        name: {
            "title": title,
            "src": data_url("image/svg+xml", (examples / name / "output.svg").read_bytes()),
        }
        for name, title in GALLERY.items()
    }


def javascript(value):
    # Data inside an HTML script element must never close that element.
    return json.dumps(value, separators=(",", ":")).replace("<", r"\u003c")


def replace(text, marker, value):
    if text.count(marker) != 1:
        raise ValueError(f"Expected one {marker} in the playground template")
    return text.replace(marker, value)


@lru_cache(maxsize=None)
def module_url(path):
    # A data URL has no base directory for the runtime's relative imports.
    source = re.sub(
        r'from "\./([\w-]+\.mjs)"',
        lambda match: 'from "' + module_url(path.parent / match[1]) + '"',
        read(path),
    )
    return data_url("text/javascript", source.encode("utf-8"))


def emit(directory, page, runtime, options):
    page = replace(page, "./runtime.mjs", runtime)
    page = replace(page, "/*ENGINE*/", f"const engineOptions = {javascript(options)};")
    directory.mkdir(parents=True, exist_ok=True)
    output = directory / "index.html"
    output.write_text(page, encoding="utf-8")
    print(output.relative_to(ROOT))


def main():
    index = read(BUILD / "index.html")
    token = re.search(r'wasmUrl: "assets/([\w-]+)/app\.wasm', index)
    if not token:
        raise ValueError("Expected a versioned roc-signals build in demo/dist")
    assets = BUILD / "assets" / token[1]

    # Keep the startup frame and its receipt from this exact Wasm build.
    frame = index.split("<body>", 1)[1].split("<script", 1)[0].strip()
    page = replace(read("shell.html"), "<!--MOUNT-->", "<div hidden>" + frame + "</div>")
    page = replace(page, "/*STYLE*/", read("ui.css") + "\n" + read("stress.css"))
    scripts = "\n".join(read(path) for path in ("stress.js", "ui.js", "boot.js"))
    page = replace(page, "/*APP*/", scripts)
    page = replace(page, "/*PRESETS*/", javascript(json.loads(read("presets.json"))))
    page = replace(page, "/*GALLERY*/", javascript(gallery()))

    site = ROOT / "site/playground"
    relative = assets.relative_to(BUILD)
    shutil.copytree(assets, site / relative, dirs_exist_ok=True)
    emit(site, page, f"./{relative}/runtime.mjs", {
        "wasmUrl": f"./{relative}/app.wasm?roc-build={token[1]}",
    })

    emit(ROOT / "dist", page, module_url(assets / "runtime.mjs"), {
        "wasmUrl": data_url("application/wasm", (assets / "app.wasm").read_bytes()),
        "startupBuildToken": token[1],
        "workers": "inline",
        "workerUrl": module_url(assets / "worker.mjs"),
    })


if __name__ == "__main__":
    main()
