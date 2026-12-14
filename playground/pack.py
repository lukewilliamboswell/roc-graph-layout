"""Package the roc-signals build for direct opening and static hosting."""

import base64
import json
import re
import shutil
from pathlib import Path
from tempfile import TemporaryDirectory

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


def module_url(path, modules):
    if path in modules:
        return modules[path]
    # A data URL has no base directory for the runtime's relative imports.
    source = re.sub(
        r'from "\./([\w-]+\.mjs)"',
        lambda match: 'from "' + module_url(path.parent / match[1], modules) + '"',
        read(path),
    )
    modules[path] = data_url("text/javascript", source.encode("utf-8"))
    return modules[path]


def render(page, runtime, options):
    page = replace(page, "./runtime.mjs", runtime)
    return replace(page, "/*ENGINE*/", f"const engineOptions = {javascript(options)};")


def publish(directory, html, assets=()):
    # Build first so a missing dependency leaves the last working page intact.
    # Replace the complete output to retire older versions of the Wasm engine.
    directory.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=directory.parent) as temporary:
        staged = Path(temporary) / "new"
        staged.mkdir()
        for asset in assets:
            dest = staged / asset.relative_to(BUILD)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(asset, dest)
        (staged / "index.html").write_text(html, encoding="utf-8")
        previous = Path(temporary) / "old"
        if directory.exists():
            directory.rename(previous)
        try:
            staged.rename(directory)
        except OSError:
            if previous.exists():
                previous.rename(directory)
            raise
    print((directory / "index.html").relative_to(ROOT))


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
    page = replace(page, "__PRESETS__", javascript(json.loads(read("presets.json"))))
    page = replace(page, "__GALLERY__", javascript(gallery()))

    relative = assets.relative_to(BUILD)
    hosted = render(page, f"./{relative}/runtime.mjs", {
        "wasmUrl": f"./{relative}/app.wasm?roc-build={token[1]}",
    })

    # Publish the same module graph the standalone page embeds.
    modules = {}
    wasm = assets / "app.wasm"
    standalone = render(page, module_url(assets / "runtime.mjs", modules), {
        "wasmUrl": data_url("application/wasm", wasm.read_bytes()),
        "startupBuildToken": token[1],
        "workers": "inline",
        "workerUrl": module_url(assets / "worker.mjs", modules),
    })
    publish(ROOT / "site/playground", hosted, [wasm, *modules])
    publish(ROOT / "dist", standalone)


if __name__ == "__main__":
    main()
