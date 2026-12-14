#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import src/Files
import src/Script

## Run native targets in isolation. Growth reports survive the build.
## Run smoke checks for both packages by default. Select `layout` or
## `mermaid` to run just that package. Pass `full` for 200 seeded inputs
## per target or `growth` to measure the optimized benchmark suites.
## Use `routing` for coverage-guided testing of the six routing targets.
main! = |args| {
	layout = ["package", "benchmarks"]
	mermaid = ["package-mermaid"]
	{ mode, roots } = match args.map(OsStr.display) {
		[] => { mode: Smoke, roots: layout.concat(mermaid) }
		["layout"] => { mode: Smoke, roots: layout }
		["mermaid"] => { mode: Smoke, roots: mermaid }
		["full"] => { mode: Full, roots: layout.concat(mermaid) }
		["growth"] => { mode: Growth, roots: layout }
		["routing"] => { mode: Routing("9", "3000"), roots: [] }
		["routing", seed, runs] => {
			match (U64.from_str(seed), U64.from_str(runs)) {
				(Ok(key), Ok(n)) if n > 0 => { mode: Routing(key.to_str(), n.to_str()), roots: [] }
				_ => return Script.fail!("routing needs an unsigned seed and a positive run count")
			}
		}
		_ => return Script.fail!("usage: blueprint run star [-- layout|mermaid|full|growth|routing [SEED RUNS]]")
	}
	roc = Script.roc!()?
	Script.section!("Native roc-star checks")?
	system = Script.command("uname").capture_utf8!(["-sm"], ".")?.trim()
	if system != "Linux x86_64" and system != "Darwin arm64" {
		if mode == Smoke {
			return Script.info!("SKIP", "the Unix smoke runner does not support ${system}")
		}
		return Script.fail!("roc-star cannot run this task on ${system}")
	}
	Env.with_temp_dir!(
		|build| {
			match mode {
				Routing(key, count) => return routing!(roc, build, key, count)
				_ => {}
			}
			for root in roots {
				for target in Files.direct_roc_files!(Path.utf8(root))? {
					name = Script.file_name(target)?
					is_bench = name.starts_with("bench_")
					is_fuzz = name.starts_with("fuzz_")
					# Mermaid's measure_* programs are standalone CLI tools.
					is_measure = root == "package" and name.starts_with("measure_")
					if mode == Growth and is_bench {
						measure!(roc, target, build, name)?
					} else if mode != Growth and (is_bench or is_fuzz or is_measure) {
						Script.section!(Path.display(target))?
						executable = Path.join(build, name.drop_suffix(".roc"))
						roc.run!(["build", "--opt=dev", Path.to_os_str(target), OsStr.from_str("--output=${Path.display(executable)}")])?
						run = Script.command(Path.to_os_str(executable))
						output = Path.display(Path.join(build, name))
						if is_bench {
							# Use the real setup and operation once at a small size. Full
							# sweeps and allocation profiles belong in optimized builds.
							run.cmd([
								"bench",
								"--sizes=8",
								"--min-runs=1",
								"--max-runs=1",
								"--no-cpu",
								"--no-allocs",
								OsStr.from_str("--output=${output}"),
							]).timeout(Duration.seconds(30)).call!()?
						} else if is_fuzz {
							# Never pick up a corpus from a previous run.
							corpus = Path.join(Path.join(build, "corpus"), name)
							Path.create_all!(corpus)?
							# A phase case measures multiple sizes and checks ownership.
							# Run every named example in both modes.
							runs = match mode {
								Full | Growth | Routing(_, _) => "--runs=200"
								Smoke if name.starts_with("fuzz_layered_phase_") or name.ends_with("_scaling.roc") => "--runs=4"
								Smoke => "--runs=32"
							}
							deadline = match mode {
								Full | Growth | Routing(_, _) => 600
								Smoke => 30
							}
							run.cmd([
								"run",
								Path.to_os_str(corpus),
								runs,
								"--seed=1",
								OsStr.from_str("--report-dir=${output}"),
							]).timeout(Duration.seconds(deadline)).call!()?
							Path.delete_all!(corpus)?
						} else {
							run.cmd(["check", OsStr.from_str("--report-dir=${output}")]).timeout(Duration.seconds(30)).call!()?
						}
						# Only one target runs at a time. Release its binary and
						# reports before the next build. The enclosing temporary
						# directory also cleans up when a target fails.
						Path.delete!(executable)?
						reports = Path.join(build, name)
						if Path.exists!(reports)? {
							Path.delete_all!(reports)?
						}
					}
				}
			}
			Ok({})
		},
	)
}

measure! = |roc, target, build, name| {
	Script.section!(Path.display(target))?
	executable = Path.join(build, name.drop_suffix(".roc"))
	roc.run!([
		"build",
		"--opt=speed",
		Path.to_os_str(target),
		OsStr.from_str("--output=${Path.display(executable)}"),
	])?
	# Keep counters, skip stack sampling. Each case runs in its own child
	# with a hard deadline. roc-star checks the workload's growth ceiling.
	Script.command(Path.to_os_str(executable)).run!([
		"bench",
		"--min-runs=3",
		"--max-runs=5",
		"--no-cpu",
		"--no-allocs",
		"--timeout=120",
		OsStr.from_str("--output=.roc-star/growth/${name.drop_suffix(".roc")}"),
	])
}

# Start each target with a fresh corpus. Preserve reports and failing
# inputs after the temporary build directory goes away.
routing! = |roc, build, key, count| {
	for name in ["fuzz_route_quality", "fuzz_route", "fuzz_route_index", "fuzz_route_lanes", "fuzz_route_ports", "fuzz_route_search"] {
		target = "package/${name}.roc"
		executable = Path.join(build, name)
		report = ".roc-star/routing/${key}-${count}/${name}"
		Script.section!("${target} (seed ${key}, ${count} runs)")?
		roc.run!(["build", "--fuzz", OsStr.from_str(target), OsStr.from_str("--output=${Path.display(executable)}")])?
		corpus = Path.join(Path.join(build, "corpus"), name)
		Path.create_all!(corpus)?
		Script.command(Path.to_os_str(executable)).cmd([
			"run",
			Path.to_os_str(corpus),
			OsStr.from_str("--seed=${key}"),
			OsStr.from_str("--runs=${count}"),
			"--timeout=10",
			"--memory-limit=2048",
			"--max-input-size=4096",
			OsStr.from_str("--report-dir=${report}"),
		]).timeout(Duration.seconds(1200)).call!()?
		Path.delete!(executable)?
	}
	Ok({})
}
