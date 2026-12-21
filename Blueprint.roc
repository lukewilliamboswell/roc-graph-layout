# Development environment and tasks for roc-graph-layout, realised by
# roc-blueprint without Nix.
#
#     blueprint run check    # everything CI checks
#     blueprint run site     # build the documentation site into dist/site
#     blueprint run serve    # build the site and preview it locally
#     blueprint shell        # the environment, to run scripts/*.roc directly
#     blueprint update       # refresh Blueprint.lock
#
# The release named below pins `roc-stable` (0.1.0) for the build scripts
# and the playground. Put Roc 0.1.0 on PATH as `roc` for packages, examples,
# API references, and benchmarks. Nightly compatibility against Roc `main`
# runs separately in `.github/workflows/nightly.yml`.
app [config] { pf: platform "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0/5giAmGTfXJEHeG1gewGLv1fCGsF8cWowLJLkk7qij9di.tar.zst" }

import pf.Config
import pf.Recipes
import pf.System

config = [
	Name("roc-graph-layout"),
	Systems(["x86_64-linux", "aarch64-linux", "aarch64-darwin"]),
	Environment(
		"dev",
		[
			Programs([
				Fetch("roc-stable", Recipes.roc_release("0.1.0")),
				# Builds the benchmark platform's host library.
				Fetch("zig", zig),
				# The shared documentation renderer: the guides as a site and a PDF.
				Fetch("roc-docs", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-docs-{system}")),
				Fetch("roc-policy", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.14.0/roc-policy-{system}")),
			]),
			# Every bundle the scripts depend on, including dependencies of
			# dependencies: `roc-stable deps scripts/check.roc` lists them.
			RocPackages([
				"https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
			]),
			# Programs the scripts start, beside the package compiler `roc`.
			Expect(["bash", "chmod", "curl", "gh", "git", "jq", "node", "python3", "roc", "sh", "shasum", "tar", "test", "touch", "uname", "unzip", "zip", "zstd"]),
		],
	),
	# The node editor's browser tests, beside the dev tools: Node.js installs
	# Playwright and its Chromium from examples/node_editor/package-lock.json.
	Environment("browser", [Extend("dev"), Expect(["npm", "npx"])]),
	Shell("default", [Use("dev")]),
	# Everything CI checks: compiler pins, scripts, package tests, fuzz
	# targets, examples, benchmark smoke, release artifacts and the site.
	# Roc 0.1.0 can crash with SIGSEGV on Linux while compiling script runners
	# without specialization. Specialize the script runners and keep the
	# package checks unchanged.
	Task("check", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/check.roc"])]),
	Task("policy", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/check.roc", "policy"])]),
	Task("star", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/star.roc"])]),
	# Run the examples and compare them with tests/examples.json. Pass
	# `-- --update` to record their current output instead.
	Task("examples", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/examples.roc"])]),
	# Release steps: each reads RELEASE_VERSION, and writes into dist/.
	Task("check-version", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/check_version.roc"])]),
	Task("bundle", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/bundle.roc"])]),
	Task("package-examples", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/package_examples.roc"])]),
	Task("test-bundle", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/test_bundle.roc"])]),
	Task("package-docs", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/package_docs.roc"])]),
	Task("release-notes", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/release_notes.roc"])]),
	# The guides, playground and API reference, into SITE_OUTPUT or dist/site.
	Task("site", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/site.roc"])]),
	Task("serve", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/serve.roc"])]),
	# Native optimized benchmarks: `-- smoke`, `-- scale` or
	# `-- compare <baseline-dir> <candidate-dir>`, each with `--output <dir>`.
	# Roc forwards arguments after the app path, including option names.
	Task("bench", [Use("dev"), Run(["roc-stable", "--specialize=yes", "scripts/bench.roc"])]),
	# Build the node editor and run its browser tests. Set
	# PLAYWRIGHT_WITH_DEPS=1 to let Playwright install Chromium's system
	# libraries too, as CI does.
	Task("editor-e2e", [Use("browser"), Run(["roc-stable", "--specialize=yes", "scripts/editor_e2e.roc"])]),
	Task("tooling-version", [Use("dev"), Run(["roc-stable", "version"])]),
]

# Zig 0.16.0, kept whole because `zig` finds its standard library beside it.
zig : System -> Config.Download
zig = |system| {
	{ arch, os } = match system {
		"x86_64-linux" => { arch: "x86_64", os: "linux" }
		"aarch64-linux" => { arch: "aarch64", os: "linux" }
		"aarch64-darwin" => { arch: "aarch64", os: "macos" }
		_ => return Unavailable
	}
	top = "zig-${arch}-${os}-0.16.0"
	Archive("https://ziglang.org/download/0.16.0/${top}.tar.xz", TarXz, "${top}/zig")
}

# Pin every native target to the same release, including new suites.
repository_policy = {
	schema_version: 2,
	roots: ["package", "package-mermaid", "benchmarks", "docs", "scripts", "README.md", "CONTRIBUTING.md"],
	exclude: ["benchmarks/platform/runtime-licenses/**", "benchmarks/platform/.zig-cache/**", "benchmarks/platform/zig-out/**", "benchmarks/results/**", "benchmarks/.cache/**"],
	test_roots: ["package", "package-mermaid"],
	rules: [
		{ id: "targets/star", kind: Dependency, include: ["package/fuzz_*.roc", "package-mermaid/fuzz_*.roc", "package/bench_*.roc", "benchmarks/bench_*.roc", "package/measure_*.roc"], name: "star", value: "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" },
	],
}

prose_policy = {
	schema_version: 2,
	roots: repository_policy.roots,
	exclude: repository_policy.exclude,
	rules: [
		{ id: "docs/spelling", kind: Spelling, channels: [Comments, Prose] },
	],
}
