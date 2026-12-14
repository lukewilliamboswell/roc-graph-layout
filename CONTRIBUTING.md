# Contributing to roc-graph-layout

Use the [contributor guide](docs/contributing.adoc) for setup, package
tests, fuzzing and documentation previews. Run `blueprint run check` before
opening a pull request. For design discussions and bug reports, use
[GitHub issues](https://github.com/lukewilliamboswell/roc-graph-layout/issues).

Read the [Roc style guide](https://gist.github.com/lukewilliamboswell/241a4e8adb7c89c7e0e02f1d303a8fa1)
and [layout design](design.md) before changing the API. For performance
work, compare [native benchmarks](benchmarks/README.md). For Mermaid
changes, run the [browser comparisons](tools/mermaid-oracle/README.md).

## Write documentation

Follow the [writing guide](https://gist.github.com/lukewilliamboswell/d233264c1285f907d3442e5a923a9888)
and [shared documentation guidance](https://lukewilliamboswell.github.io/roc-automation/documentation.html#write-project-documentation).
Keep the examples in sync with the public API and remove obsolete instructions.

## Release versions

Use a three-part version such as `0.5.0` or `0.5.0-rc1`. Omit leading zeroes
in numeric components. For a breaking change, increase the minor version
before 1.0 or the major version afterward. Review *both* packages. The
automated API comparison covers only the layout package.

Adapt the [release template](docs/releases/template.adoc) to Markdown.
Write `docs/releases/<version>.md` with the heading
`# roc-graph-layout <version>`. Use `{package-url}` for the layout bundle
and `{mermaid-url}` for Mermaid. The release script fills in both URLs.

To check a proposed version locally, authenticate `gh`, set
`RELEASE_VERSION` to the candidate and run these commands in order.
Both use `OUTPUT_DIR`, which defaults to `dist`.

```sh
blueprint run bundle
blueprint run check-version
```

The check validates the latest final release and its bundle URLs. Within
a single compatibility range, `roc bump` must accept the layout change.
For a packaging-only patch, the check can instead verify that the layout
bundle is byte-identical and that only the layout dependency URL changed
in the Mermaid bundle. A failed integrity check stops publication.

## Test release archives

Pull requests run the release workflow without publishing. Check the
candidate bundles, native examples and archived example commands before
publishing from the default branch. The shared runner starts each app in
its own directory. The archive's Python launcher changes to the suite root
so example paths resolve there. Keep `tests/examples.json`, the launcher's
arguments and the application's working directory consistent.

Leave `nightly-tag` empty to build with the latest nightly or supply an
exact `nightly-YYYY-MM-DD-<hash>` tag. The release workflow also resolves
the [latest stable Roc release](https://github.com/roc-lang/roc/releases/latest)
once per run. It verifies the compiler archive and checks both packages
with that version independently of the nightly build. The `roc-stable`
version in `Blueprint.roc` runs the build scripts and the Mermaid corpus
inspector. Updating that pin leaves release compatibility checks on the
latest stable compiler.

Before publishing, the workflow tests the same candidate bundles and
archived examples with both compilers. A failure on either compiler
blocks publication. The scheduled compatibility workflow separately
checks the published archive on the latest nightly.

## Admit fixed build inputs

When changing a fixed dependency, review its release metadata, archive
digest and file inventory in [the source admission script](scripts/admit_release_sources.py).
The script checks Font, basic-cli and the HTTP dependency declared by the
verified basic-cli archive. Roc verifies bundle names and paths when
unpacking. A changed archive or inventory fails the check.

## Check release inventories

Each bundle, ZIP and PDF has its own software bill of materials. Update
[the components](sbom/composition.json) when dependencies change and
[each file's relationships](sbom/subjects.json) when packaging changes.
Run `python3 -m unittest discover -s tests -p test_release_sbom.py` with
Python 3.11 or later, Bash and jq. In a release dry run, inspect the candidate's
`.sbom-manifest.json` files and the coverage gaps in its inventories.
Compiler and platform internals and embedded PDF subsets have incomplete
coverage.

The shared actions bind each inventory to the finished file. The archive
test and publisher verify the same files against the producing commit and
build attempt. Only publication requests GitHub attestations. The transfer
record `dist/sbom-evidence.json` stays in the workflow artifact.

## Reuse verified tooling

Hosted jobs verify the compiler archive and Blueprint tools before reuse.
Update tool declarations in `Blueprint.roc`, run `blueprint update` and
review `Blueprint.lock` with the source change. Keep shared workflow and
action references pinned to the reviewed roc-automation commit.
