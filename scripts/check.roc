#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import src/Archive
import src/Bundle
import src/DocsArchive
import src/Examples
import src/Files
import src/Headers
import src/Release
import src/Script
import src/Site

# TODO: restore the node-editor checks after roc-lang/roc#12677 and the
# remaining Datastar inference errors are resolved; their cause is unconfirmed.
node_editor_skip_reason = "TODO: node editor compiler/Datastar inference failures; restore after https://github.com/roc-lang/roc/issues/12677 and the remaining Datastar errors are resolved"

## Everything CI checks, in one command.
##
##     blueprint run check
##
## Every Roc build and test uses `--opt=dev`, and benchmarks and fuzz targets
## get smoke runs that only show they still work.
##
## Two compilers take part. `roc-stable`, pinned by Blueprint.roc, runs this
## script and checks the other scripts. The package, the examples, the site,
## the benchmarks and what a release would publish are checked with the `roc`
## on PATH, which is meant to be the latest nightly.
##
## RUN_NODE_EDITOR_CHECKS=1 retries the temporarily excluded node-editor checks.
main! = |args| {
	if args.map(OsStr.display) == ["policy"] {
		return check_policy!()
	}
	roc_stable = Script.roc_stable!()?
	roc = Script.roc!()?
	node_editor_checks_enabled = Script.env_or!("RUN_NODE_EDITOR_CHECKS", "0")? == "1"

	Script.section!("Compilers")?
	roc_stable.run!(["version"])?
	roc.run!(["version"])?

	check_policy!()?
	check_scripts!(roc_stable)?
	check_package!(roc)?
	# Finish checking the layout package before loading the optional
	# diagram package and its font dependency.
	Script.command("scripts/star.roc").run!(["layout"])?
	check_benchmarks!()?
	check_mermaid_package!(roc)?
	Script.command("scripts/star.roc").run!(["mermaid"])?
	check_examples!(roc, node_editor_checks_enabled)?
	if node_editor_checks_enabled {
		check_node_editor!(roc)?
	} else {
		Script.info!("SKIP node editor native smoke", node_editor_skip_reason)?
	}
	check_release_artifacts!(roc)?
	check_site!(roc)?

	Script.section!("Whitespace")?
	Script.command("git").run!(["diff", "--check"])
}

check_policy! = || {
	# A local compiler symlink named roc is outside the source tree.
	Script.command("roc-policy").run!(["check-pins", "--root", ".", "--exclude", "roc"])?
	Script.command("roc-policy").run!(["check", "--root", "."])?
	Script.command("roc-policy").run!(["check", "--root", ".", "--definition", "prose_policy"])
}

check_scripts! = |roc_stable| {
	Script.section!("Scripts, with the tooling compiler")?
	Script.command("python3").run!(["-B", "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"])?
	# The modules without effects carry the tests of the scripts' logic.
	for module_name in ["BenchCases", "BenchFormat", "BenchJson", "BenchReport", "Headers", "Notes", "Release", "Report", "Spec", "Text"] {
		roc_stable.run!(["test", OsStr.from_str("scripts/src/${module_name}.roc")])?
	}
	# These need the cli platform of an app for their pure parts.
	# TODO: https://github.com/roc-lang/roc/issues/13215
	# Remove --no-cache from these two commands once both modules pass twice
	# with a fresh cache and then a warm cache. Other cache policy stays intact.
	for (module_name, entry) in [("Preview", "serve"), ("Site", "site")] {
		roc_stable.run!(["test", "--no-cache", OsStr.from_str("scripts/src/${module_name}.roc"), OsStr.from_str("--main=scripts/${entry}.roc")])?
	}
	for script in Files.direct_roc_files!("scripts")? {
		roc_stable.run!(["check", Path.to_os_str(script)])?
	}
	roc_stable.run!(["fmt", "--check", "scripts"])
}

check_package! = |roc| {
	Script.section!("Package")?
	roc.run!(["fmt", "--check", "package", "examples", "benchmarks"])?
	roc.run!(["check", "package/main.roc"])?
	roc.run!(["test", "package/main.roc", "--opt=dev"])?
	# Each fuzz target's expects hold its contract and its distilled corpus
	# regressions. The cache keeps the package's own tests from running again.
	for target in Files.direct_roc_files!("package")? {
		name = Script.file_name(target)?
		if name.starts_with("fuzz_") or name.starts_with("bench_") or name.starts_with("measure_") {
			roc.run!(["test", Path.to_os_str(target), "--opt=dev"])?
		}
	}
	Ok({})
}

check_mermaid_package! = |roc| {
	Script.section!("Mermaid package")?
	Script.command("node").run!(["--test", "tools/mermaid-oracle/boundaries.test.mjs"])?
	roc.run!(["fmt", "--check", "package-mermaid", "tools/mermaid-oracle"])?
	roc.run!(["check", "package-mermaid/main.roc"])?
	roc.run!(["test", "package-mermaid/main.roc", "--opt=dev"])?
	# Fuzz targets hold their contracts; the generated Oracle modules hold what
	# Mermaid did with each recorded case.
	# The Oracle modules reach roc-font through the package's `font`
	# dependency, which only `main.roc` declares.
	for target in Files.direct_roc_files!("package-mermaid")? {
		name = Script.file_name(target)?
		if name.starts_with("fuzz_") {
			roc.run!(["test", Path.to_os_str(target), "--opt=dev"])?
		} else if name.starts_with("Oracle") {
			roc.run!(["test", Path.to_os_str(target), "--main=package-mermaid/main.roc", "--opt=dev"])?
		}
	}
	for tool in Files.direct_roc_files!("tools/mermaid-oracle")? {
		roc.run!(["check", Path.to_os_str(tool)])?
	}
	Ok({})
}

check_examples! = |roc, node_editor_checks_enabled| {
	Script.section!("Examples, against the working tree")?
	# Committed examples must exercise the working tree, never a published bundle.
	working_tree = { layout: "../../package/main.roc", mermaid: "../../package-mermaid/main.roc" }
	for directory in Files.sort_paths(Path.list!("examples")?) {
		if Path.is_dir!(directory)? {
			main = Path.join(directory, "main.roc")
			if Path.is_file!(main)? {
				source = Path.read_utf8!(main)?
				if Headers.is_app(source) and !Archive.depends_on(source, working_tree) {
					return Script.fail!("${Path.display(main)}: the app header must declare ${Release.shorthand}: \"${working_tree.layout}\" or ${Release.mermaid_shorthand}: \"${working_tree.mermaid}\"")
				}
				# An interactive service is not run, but must still build.
				if source.contains("## scripts: service") {
					if Path.display(main) == "examples/node_editor/main.roc" and !node_editor_checks_enabled {
						Script.info!("SKIP node editor service check", node_editor_skip_reason)?
					} else {
						roc.run!(["check", Path.to_os_str(main)])?
					}
				}
			}
		}
	}
	# Measure the paths before rendering. A regenerated SVG alone cannot
	# tell us whether a connection gained a crossing or an avoidable jog.
	for example in ["build_pipeline", "cloud_deployment", "uml_component"] {
		roc.run!(["test", OsStr.from_str("examples/${example}/main.roc"), "--opt=dev"])?
	}
	Examples.run!(roc, { root: ".", source: Direct, spec: Archive.cases, mode: Compare, roc_args: |_| [] })?
	# Each example rewrote its drawing; the committed one must be what it drew.
	Script.command("git").run!(["diff", "--exit-code", "--", ":(glob)examples/**/output.svg"])
}

check_benchmarks! = || {
	Script.section!("Benchmarks, smoke rung")?
	roc = Script.roc!()?
	roc.run!(["test", "benchmarks/bench_families.roc", "--opt=dev"])?
	match Headers.dependency(Path.read_utf8!("benchmarks/main.roc")?, Release.shorthand) {
		Ok("../package/main.roc") => {}
		_ => return Script.fail!("benchmarks/main.roc: the app header must declare ${Release.shorthand}: \"../package/main.roc\"")
	}
	zig_test = Script.command("zig").cmd(["build", "test", "-Doptimize=Debug"]).cwd("benchmarks/platform").run!()?
	if zig_test.status != Exited(0) {
		return Script.fail!("${zig_test.stdout_utf8_lossy()}${zig_test.stderr_utf8_lossy()}")
	}
	Env.with_temp_dir!(|output| Script.command("scripts/bench.roc").run!(["smoke", "--output", Path.to_os_str(output)]))
}

# The node editor is a service, so the examples harness only builds it. This
# starts the native binary, waits for it to serve its page, and reads the first
# event of its update stream, which renders the document through the layout
# and routing code.
check_node_editor! = |roc| {
	Script.section!("Node editor, native smoke run")?
	Env.with_temp_dir!(
		|temporary| {
			executable = Path.join(temporary, "node-editor")
			roc.run!(["build", "examples/node_editor/main.roc", "--opt=dev", OsStr.from_str("--output=${Path.display(executable)}")])?
			port = "18187"
			child = Cmd.new(Path.to_os_str(executable))
				.cwd("examples/node_editor")
				.env("ROC_GRAPH_LAYOUT_NODE_EDITOR_DB", Path.to_os_str(Path.join(temporary, "node_editor.db")))
				.env("ROC_GRAPH_LAYOUT_NODE_EDITOR_PORT", OsStr.from_str(port))
				.stdout(Null)
				.spawn!()?
			probed = probe_node_editor!(port)
			child.kill!()?
			probed
		},
	)
}

probe_node_editor! = |port| {
	base = "http://127.0.0.1:${port}"
	var $ready = Bool.False
	var $attempts = 0
	while !$ready and $attempts < 100 {
		output = Cmd.new("curl").args(["-sf", "-o", "/dev/null", OsStr.from_str("${base}/")]).run!()?
		if output.status == Exited(0) {
			$ready = Bool.True
		} else {
			$attempts = $attempts + 1
			Duration.sleep!(Duration.millis(200))?
		}
	}
	if !$ready {
		return Script.fail!("the node editor did not serve ${base}/ within 20 seconds")
	}
	# The update stream stays open, so curl stops it after its first event.
	stream = Cmd.new("curl").args(["-s", "-m", "3", OsStr.from_str("${base}/updates")]).run!()?
	if !Str.from_utf8_lossy(stream.stdout_bytes).contains("event: datastar-patch-elements") {
		return Script.fail!("the node editor's update stream did not render the document")
	}
	Script.pass!("the node editor serves its page and renders the document")
}

# Build what a release would publish, and test those files instead of the
# source tree.
check_release_artifacts! = |roc| {
	Script.section!("Release bundles and examples archive")?
	Env.with_temp_dir!(
		|temporary| {
			output = Path.join(temporary, "dist")
			bundles = Bundle.build!(roc, Release.dry_run_version, output)?
			# The release steps after bundling find the bundles by what they hold.
			found = Bundle.classify!(Path.list!(output)?, Path.display(output))?
			if Path.display(found.layout) != Path.display(bundles.layout) or Path.display(found.mermaid) != Path.display(bundles.mermaid) {
				return Script.fail!("the bundles in ${Path.display(output)} are not told apart as built")
			}
			urls = Bundle.urls!(bundles, Release.dry_run_version)?
			archive = Archive.pack!(Release.dry_run_version, urls, output)?
			Bundle.test!(roc, bundles, archive)?

			unpacked = Archive.unpack!(archive, Path.join(temporary, "unpacked"))?
			for directory in Archive.directories!()? {
				for file in Files.direct_roc_files!(directory)? {
					relative = "examples/${Script.file_name(directory)?}/${Script.file_name(file)?}"
					source = Path.read_utf8!(file)?
					if Path.read_utf8!(Path.join(unpacked.root, relative))? != Archive.published(source, unpacked.urls)? {
						return Script.fail!("the archived ${relative} differs by more than its package dependencies")
					}
				}
			}
			Script.pass!("archived examples differ from the repository's only in their package dependencies")
		},
	)
}

check_site! = |roc| {
	Script.section!("Documentation site and docs archive")?
	Env.with_temp_dir!(
		|temporary| {
			Site.assemble!(roc, Path.join(temporary, "site"), "main", SkipReleaseDocs)?

			docs_root = Path.join(temporary, "docs")
			Site.docs!(roc, Path.join(docs_root, Release.dry_run_version))?
			first = DocsArchive.pack!(docs_root, Release.dry_run_version, Path.join(temporary, "first"))?
			second = DocsArchive.pack!(docs_root, Release.dry_run_version, Path.join(temporary, "second"))?
			if Path.read_bytes!(first)? != Path.read_bytes!(second)? {
				return Script.fail!("packing the same documentation twice gave different archives")
			}
			restored = Path.join(temporary, "restored")
			DocsArchive.restore!(first, Release.dry_run_version, restored)?
			Script.require_file!(Path.join(Path.join(restored, Release.dry_run_version), "index.html"))?
			Script.pass!("documentation archive is reproducible and restores")
		},
	)
}
