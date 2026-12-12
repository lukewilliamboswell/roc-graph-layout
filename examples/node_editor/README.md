# Node editor

Move and resize nodes, edit their ports and compare Layered, Force and
Stress arrangements. Dropping a node keeps its exact position. An
arrangement runs only when you request one. The server saves edits in
SQLite and computes the final routes. Browser code previews connections
during a drag.

## Run the editor

The editor requires a Roc compiler compatible with the web platform and
Datastar modules in [main.roc](main.roc). The normal package checks skip
the editor by default. If you encounter
[Roc inference errors](https://github.com/roc-lang/roc/issues/12677),
record the compiler version and first diagnostic.

From the repository root, run the following commands.

```sh
cd examples/node_editor
roc build main.roc --opt=dev --output=node-editor
./node-editor
```

Open [the editor](http://127.0.0.1:8000/) and drag a node. Reload to check
that the edit persisted. The [routing gallery](http://127.0.0.1:8000/routing-gallery)
shows clearance boxes around obstacles. Each input accepts one connection.
An output can feed several inputs.

| Environment variable | Default | Use |
| --- | --- | --- |
| `ROC_GRAPH_LAYOUT_NODE_EDITOR_DB` | `./node_editor.db` | Choose a different workspace database. |
| `ROC_GRAPH_LAYOUT_NODE_EDITOR_PORT` | `8000` | Change the loopback port. |
| `ROC_GRAPH_LAYOUT_NODE_EDITOR_ASSETS` | `.` | Name the directory containing `assets/` and `style.css` when running elsewhere. |

The server reads browser files directly. Reload after changing CSS or
JavaScript. To select a compiler for the npm build, run
`ROC=/path/to/roc npm run build` from this directory.

## Reproduce an interaction

In the browser console, run `nodeEditorDebug.clear()`, repeat the action
and inspect `nodeEditorDebug.dump()`. The report includes the document,
selection, viewport and up to 300 events. Check the contents before
sharing it. Use `await nodeEditorDebug.copy()` to copy it to the clipboard.

Datastar reconciles the workspace as the server accepts revisions.
[The canvas element](assets/node-editor-canvas.js) tracks drafts and
continuous interactions. The local [Datastar package](datastar/main.roc)
and vendored Datastar v1.0.2 browser bundle come from the basic-webserver
Datastar example under the Universal Permissive License.

## Run tests

From the repository root, run the geometry tests with Node.js or use
Blueprint for the native server and Playwright tests. The latter installs
the locked npm dependencies and Chromium and uses port 18080.

```sh
node examples/node_editor/tests/geometry.test.js
blueprint run editor-e2e
```

Inspect `test-results/` and `playwright-report/` in this example after a
browser failure. Tests cover drag persistence, inspector changes, reloads,
route clearance and the gallery.
