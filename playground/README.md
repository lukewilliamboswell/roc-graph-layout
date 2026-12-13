# Layout playground

Explore nine editable graphs and seven diagrams from the [examples](../examples).
The browser runs [the layout engine](demo/main.roc) against the local package
through roc-signals 0.10.1. Edit [presets.json](presets.json) to change the
starting graphs.

## Build the playground

Use Roc 0.1.0 and Python 3.8 or later. From the repository root, run

```sh
cd playground
(cd demo && roc signals.roc build)
python3 pack.py
```

Open `dist/index.html` directly for a self-contained copy. To preview the
hosted version, run `python3 -m http.server 8000 --directory site` from
`playground/` and visit [the local playground](http://localhost:8000/playground/).
For GitHub Pages, copy `site/playground/` with its assets into the site root.
Relative URLs keep the app working under the project path.

Rebuild the engine after changing Roc code. For changes to the interface,
presets or example SVGs, rerun only `python3 pack.py`.

## Legacy app

[app.roc](app.roc) targets roc-signals 0.2.0-rc3 and has a separate
[layout adapter](LayoutDemo.roc) and [browser test](test_site.mjs).
The commands above build the current playground.

From the repository root, use a Roc compiler that supports the platform
in [app.roc](app.roc). The native commands below target x86-64 Linux.

```sh
roc check playground/app.roc
roc test playground/app.roc --opt=interpreter
roc build playground/app.roc --target=x64musl --opt=size --output=playground-native
./playground-native playground/specs/initial.scm
./playground-native playground/specs/edits.scm
```

For the browser, build with `--opt=size` and verify that the browser can
load the module. A dev build can fail Wasm validation.

```sh
roc build playground/app.roc --opt=size --output=playground.wasm
```

[The mount page](playground.html) needs the matching
`signals.mjs`, `wasm_memory_views.mjs` and `controlled_input_policy.mjs`
from the roc-signals examples archive. See the [browser test](test_site.mjs)
for the expected interactions.
