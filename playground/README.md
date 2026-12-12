# Signals playground

The published site excludes this playground. Its roc-signals 0.2.0-rc3
platform needs a compatible compiler. To try the layouts on the current
nightly, use the [native examples](../examples/README.md).

[LayoutDemo.roc](LayoutDemo.roc) translates graph data into layout inputs
and matches tree results to their source nodes. Each of the nine presets
keeps its own draft and settings. The preview, error display and geometry
inspector share one result for the active preset.

## Verify the application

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
