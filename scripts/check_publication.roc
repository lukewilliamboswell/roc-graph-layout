#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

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

## Check the examples, packages and documentation that a release ships.
## Run as a separate program so compiling the main check runner doesn't
## also lower the bundling and site generators.
main! = |_args| {
	roc = Script.roc!()?
	check_examples!(roc)?
	check_release_artifacts!(roc)?
	check_site!(roc)
}

check_examples! = |roc| {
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
				if source.contains("## scripts: service") {
					roc.run!(["check", Path.to_os_str(main)])?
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
