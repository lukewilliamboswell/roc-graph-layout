import BenchCases
import BenchFormat
import BenchJson

## What the benchmark runner writes after sampling: the per-case summary as
## CSV and Markdown, the determinism check, and the comparison
## of two sample files.
BenchReport := [].{

	## The contents of `summary.csv` and `summary.md` for the sample rows.
	## Only rows whose status is `ok` are summarised. Within a series, each
	## case after the smallest reports how much its median time grew over the
	## next smaller case, and the exponent that growth implies.
	summarize : List(BenchJson.Value) -> Try({ csv : Str, markdown : Str, allocation_failures : List(Str) }, [InvalidSamples(Str)])
	summarize = |rows| {
		groups = by_case(rows.keep_if(is_ok))
		base = groups.map_try(|group| summary_of(group.id, group.rows))?
		{ summaries, allocation_failures } = with_growth(base)
		header = ["case_id", "family", "operation", "fixture", "n", "m", "samples", "median_ns", "min_ns", "median_peak_extra_bytes", "median_bytes_requested", "growth_ratio", "empirical_exponent"]
		csv = Str.join_with(
			[BenchFormat.csv_record(header)].concat(
				summaries.map(
					|s|
						BenchFormat.csv_record(
							[s.case_id, s.family, s.operation, s.fixture, s.n_text, s.m_text, s.samples.to_str(), s.median_ns.to_str(), s.min_ns.to_str(), s.median_peak.to_str(), s.median_requested.to_str(), s.growth, s.exponent],
						),
				),
			),
			"",
		)
		lines = [
			"# Benchmark summary",
			"",
			"| Case | n | median ms | peak extra MiB | growth | exponent |",
			"|---|---:|---:|---:|---:|---:|",
		].concat(
			summaries.map(
				|s| "| ${s.case_id} | ${s.n_text} | ${BenchFormat.fixed(s.median_ns.to_f64() / 1000000.0, 3)} | ${BenchFormat.fixed(s.median_peak.to_f64() / 1048576.0, 3)} | ${s.growth} | ${s.exponent} |",
			),
		)
		Ok({ csv, allocation_failures, markdown: "${Str.join_with(lines, "\n")}\n" })
	}

	## Each repeat runs the same deterministic work in a fresh process.
	## Elapsed time varies. The result and allocation counters must agree.
	check_samples : BenchCases.Case, List(BenchJson.Value) -> Try({}, [InvalidSamples(Str)])
	check_samples = |case, rows| {
		if rows.len() != case.samples or !rows.all(|r| is_ok(r) and BenchJson.text(r, "case_id") == Ok(case.id)) {
			return Err(InvalidSamples("incomplete samples for ${case.id}"))
		}
		first = rows.first() ?? return Err(InvalidSamples("missing samples for ${case.id}"))
		# Preparation and scalar measurements produce no geometry. If
		# any repeat has a fingerprint, every repeat must have one.
		if rows.any(|r| BenchJson.get(r, "geometry_hash") != Err(Missing)) {
			hash = BenchJson.count(first, "geometry_hash") ?? return Err(InvalidSamples("missing or invalid geometry hash for ${case.id}"))
			if rows.drop_first(1).any(|r| BenchJson.count(r, "geometry_hash") != Ok(hash)) {
				return Err(InvalidSamples("geometry changed between samples for ${case.id}"))
			}
		}
		for key in ["observation", "alloc_calls", "realloc_calls", "dealloc_calls", "bytes_requested", "bytes_released", "peak_extra_bytes"] {
			value = BenchJson.count(first, key) ?? return Err(InvalidSamples("missing or invalid ${key} for ${case.id}"))
			if rows.drop_first(1).any(|r| BenchJson.count(r, key) != Ok(value)) {
				return Err(InvalidSamples("${key} changed between samples for ${case.id}"))
			}
		}
		Ok({})
	}

	## One line per case that both sample files completed: the change in time
	## and in bytes requested from `baseline` to `candidate`, compared by the
	## last successful sample of each. Samples taken on different systems,
	## compilers or optimization levels are reported as incompatible.
	compare : Str, Str -> Try(List(Str), [InvalidSamples(Str)])
	compare = |baseline, candidate| {
		left = successful_samples(baseline)?
		right = successful_samples(candidate)?
		var $out = []
		var $next = 0.U64
		for a in left {
			while $next < right.len() {
				b = right.get($next) ?? crash "missing comparison group"
				match compare_bytes(Str.to_utf8(a.id), Str.to_utf8(b.id)) {
					Before => break
					After => {
						$next = $next + 1
					}
					Same => {
						$out = $out.append(compare_samples(a.id, a.rows.last() ?? Null, b.rows.last() ?? Null))
						$next = $next + 1
						break
					}
				}
			}
		}
		Ok($out)
	}
}

Summary : {
	case_id : Str,
	family : Str,
	operation : Str,
	fixture : Str,
	n : U64,
	n_text : Str,
	m_text : Str,
	series : Str,
	samples : U64,
	median_ns : U64,
	min_ns : U64,
	median_peak : U64,
	median_requested : U64,
	growth : Str,
	exponent : Str,
}

is_ok : BenchJson.Value -> Bool
is_ok = |row| BenchJson.get(row, "status") == Ok(Text("ok"))

summary_of : Str, List(BenchJson.Value) -> Try(Summary, [InvalidSamples(Str)])
summary_of = |id, group| {
	first = group.first() ?? Null
	field = |key| BenchJson.get(first, key).map_err(|_| InvalidSamples("${id}: a sample has no ${key}"))
	counts = |key| group.map_try(|row| BenchJson.count(row, key)).map_err(|_| InvalidSamples("${id}: ${key} must be a count in every sample"))
	elapsed = counts("elapsed_ns")?
	n = BenchJson.count(first, "n").map_err(|_| InvalidSamples("${id}: n must be a count"))?
	Ok({
		case_id: id,
		family: python_str(field("family")?),
		operation: python_str(field("operation")?),
		fixture: python_str(field("fixture")?),
		n,
		n_text: python_str(field("n")?),
		m_text: python_str(field("m")?),
		series: BenchJson.text(first, "series") ?? "",
		samples: group.len(),
		median_ns: BenchFormat.median(elapsed),
		min_ns: elapsed.min() ?? 0,
		median_peak: BenchFormat.median(counts("peak_extra_bytes")?),
		median_requested: BenchFormat.median(counts("bytes_requested")?),
		growth: "",
		exponent: "",
	})
}

# Within each series, ordered by n, each case gets its growth over the one before.
with_growth : List(Summary) -> { summaries : List(Summary), allocation_failures : List(Str) }
with_growth = |summaries| {
	# Sort indices once, then write the results in case ID order.
	indices = summaries.map_with_index(|_, i| i)
	ordered = List.sort_with(
		indices,
		|i, j| {
			a = summaries.get(i) ?? crash "missing case"
			b = summaries.get(j) ?? crash "missing case"
			match compare_bytes(Str.to_utf8(a.series), Str.to_utf8(b.series)) {
				Same => if (a.n < b.n) Before else if (a.n > b.n) After else if (i < j) Before else if (i > j) After else Same
				order => order
			}
		},
	)
	var $result = summaries.map(|s| s)
	var $failures = []
	var $first = 0.U64
	var $previous = 0.U64
	for (at, target) in ordered.map_with_index(|i, at| (at, i)) {
		b = summaries.get(target) ?? crash "missing case"
		start = summaries.get($first) ?? crash "missing first case"
		if at == 0 or start.series != b.series {
			$first = target
		} else {
			# Each scale series has a fixed amount of input per unit of
			# size. Repeated copies can pass the instruction check while
			# making requested bytes per unit grow with the input.
			if !(start.family == "layered_grouped" and start.operation == "zero") and start.n > 0 and b.n > start.n and b.median_requested.to_f64() * start.n.to_f64() > 2.0 * start.median_requested.to_f64() * b.n.to_f64() {
				$failures = $failures.append("${b.case_id} requested more than twice the bytes per unit of ${start.case_id}")
			}
			a = summaries.get($previous) ?? crash "missing previous case"
			ratio = b.median_ns.to_f64() / a.median_ns.max(1).to_f64()
			size = b.n.to_f64() / a.n.max(1).to_f64()
			exponent = if (size > 1.0 and ratio > 0.0) BenchFormat.fixed(BenchFormat.ln(ratio) / BenchFormat.ln(size), 3) else ""
			$result = $result.set(target, { ..b, growth: BenchFormat.fixed(ratio, 3), exponent }) ?? []
		}
		$previous = target
	}
	{ summaries: $result, allocation_failures: $failures }
}

# What Python's `str` prints for a JSON value read into Python.
python_str : BenchJson.Value -> Str
python_str = |value|
	match value {
		Text(s) => s
		Num(raw) => raw
		Bool(b) => if (b) "True" else "False"
		Null => ""
		other => BenchJson.render(other)
	}

number : BenchJson.Value, Str -> F64
number = |row, key|
	match BenchJson.get(row, key) {
		Ok(Num(raw)) => F64.from_str(raw) ?? F64.nan
		_ => F64.nan
	}

compare_samples : Str, BenchJson.Value, BenchJson.Value -> Str
compare_samples = |id, x, y| {
	compatible = ["os", "arch", "roc_version", "opt"].all(|key| BenchJson.get(x, key) == BenchJson.get(y, key))
	if compatible {
		time = 100.0 * (number(y, "elapsed_ns") / number(x, "elapsed_ns") - 1.0)
		requested = 100.0 * (number(y, "bytes_requested") / number(x, "bytes_requested").max(1.0) - 1.0)
		change = match (BenchJson.count(x, "geometry_hash"), BenchJson.count(y, "geometry_hash")) {
			(Ok(a), Ok(b)) if a != b => ", geometry changed"
			(Ok(_), Err(_)) | (Err(_), Ok(_)) => ", geometry unavailable for one revision"
			_ => ""
		}
		"${id}: time ${BenchFormat.signed(time, 1)}%, requested ${BenchFormat.signed(requested, 1)}%${change}"
	} else {
		"${id}: incompatible environments"
	}
}

Samples : { id : Str, rows : List(BenchJson.Value) }

successful_samples : Str -> Try(List(Samples), [InvalidSamples(Str)])
successful_samples = |text| {
	lines = Str.split_on(text, "\n")
	content = match lines.last() {
		Ok("") => lines.drop_last(1)
		_ => lines
	}
	rows = content.map_try(|line| BenchJson.parse(line.drop_suffix("\r")).map_err(|InvalidJson(problem)| InvalidSamples("invalid sample: ${problem}")))?
	Ok(by_case(rows.keep_if(is_ok)))
}

# Sort once by case ID and retain file order inside each case. A
# comparison uses the last success, even for interleaved rows.
by_case : List(BenchJson.Value) -> List(Samples)
by_case = |rows| {
	keyed = rows.map_with_index(|row, index| { row, index }).keep_oks(|entry| BenchJson.text(entry.row, "case_id").map_ok(|id| { id, row: entry.row, index: entry.index }))
	ordered = List.sort_with(
		keyed,
		|a, b| {
			match compare_bytes(Str.to_utf8(a.id), Str.to_utf8(b.id)) {
				Same => if a.index < b.index {
					Before
				} else if a.index > b.index {
					After
				} else {
					Same
				}
				order => order
			}
		},
	)
	var $groups = []
	var $id = ""
	var $current = []
	for sample in ordered {
		if !$current.is_empty() and sample.id != $id {
			$groups = $groups.append({ id: $id, rows: $current })
			$current = []
		}
		$id = sample.id
		$current = $current.append(sample.row)
	}
	if !$current.is_empty() {
		$groups = $groups.append({ id: $id, rows: $current })
	}
	$groups
}

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |left, right|
	match (left, right) {
		([a, .. as left_rest], [b, .. as right_rest]) =>
			if (a < b) Before else if (a > b) After else compare_bytes(left_rest, right_rest)
		([], []) => Same
		([], _) => Before
		(_, []) => After
	}

row = |id, series, n, elapsed| Obj([("case_id", Text(id)), ("series", Text(series)), ("status", Text("ok")), ("family", Text("tree_tidy")), ("operation", Text("one_call")), ("fixture", Text("star")), ("n", Num(n)), ("m", Num("0")), ("elapsed_ns", Num(elapsed)), ("peak_extra_bytes", Num("1048576")), ("bytes_requested", Num("10"))])

expect {
	rows = [row("b", "s", "200", "4000"), row("a", "s", "100", "1000"), row("a", "s", "100", "3000"), Obj([("case_id", Text("c")), ("status", Text("timeout"))])]
	BenchReport.summarize(rows)
		== Ok({
			allocation_failures: [],
			csv: "case_id,family,operation,fixture,n,m,samples,median_ns,min_ns,median_peak_extra_bytes,median_bytes_requested,growth_ratio,empirical_exponent\r\na,tree_tidy,one_call,star,100,0,2,2000,1000,1048576,10,,\r\nb,tree_tidy,one_call,star,200,0,1,4000,4000,1048576,10,2.000,1.000\r\n",
			markdown: "# Benchmark summary\n\n| Case | n | median ms | peak extra MiB | growth | exponent |\n|---|---:|---:|---:|---:|---:|\n| a | 100 | 0.002 | 1.000 |  |  |\n| b | 200 | 0.004 | 1.000 | 2.000 | 1.000 |\n",
		})
}

expect {
	case = { id: "a", series: "s", tier: "smoke", family: "tree_tidy", operation: "one_call", source: "generated", fixture: "star", size: "1", seed: "0", warmups: 0, samples: 2, timeout_ms: 1 }
	same = ["observation", "alloc_calls", "realloc_calls", "dealloc_calls", "bytes_released"].fold(row("a", "s", "1", "5"), |r, k| BenchJson.set(r, k, Num("1")))
	drawing = BenchJson.set(same, "geometry_hash", Num("18446744073709551615"))
	moved = BenchJson.set(same, "geometry_hash", Num("1"))
	BenchReport.check_samples(case, [same, BenchJson.set(same, "elapsed_ns", Num("100"))]) == Ok({})
		and BenchReport.check_samples(case, [drawing, drawing]) == Ok({})
		and BenchReport.check_samples(case, [drawing, moved]) == Err(InvalidSamples("geometry changed between samples for a"))
		and BenchReport.check_samples(case, [same, drawing]) == Err(InvalidSamples("missing or invalid geometry hash for a"))
		and compare_samples("a", drawing, moved).ends_with(", geometry changed")
		and compare_samples("a", same, moved).ends_with(", geometry unavailable for one revision")
		and BenchReport.check_samples(case, [same, BenchJson.set(same, "bytes_requested", Num("11"))]) == Err(InvalidSamples("bytes_requested changed between samples for a"))
		and BenchReport.check_samples({ ..case, tier: "scale" }, [same, BenchJson.set(same, "observation", Num("9"))]) == Err(InvalidSamples("observation changed between samples for a"))
		and BenchReport.check_samples(case, [same]) == Err(InvalidSamples("incomplete samples for a"))
		and BenchReport.check_samples(case, [same, BenchJson.set(same, "status", Text("timeout"))]) == Err(InvalidSamples("incomplete samples for a"))
}

expect {
	# Only the last successful observation for b belongs in the comparison.
	line = |id, ns| "${BenchJson.render(row(id, "s", "2", ns))}\n"
	baseline = Str.join_with([line("b", "1"), line("a", "1"), line("b", "4"), line("d", "1")], "")
	candidate = Str.join_with([line("c", "3"), line("b", "6"), line("e", "2"), BenchJson.render(BenchJson.set(row("b", "s", "2", "10"), "status", Text("timeout")))], "")
	BenchReport.compare(baseline, candidate) == Ok(["b: time +50.0%, requested +0.0%"])
}

expect {
	baseline = "{\"case_id\": \"a\", \"status\": \"ok\", \"elapsed_ns\": 100, \"bytes_requested\": 0, \"os\": \"linux\"}\n{\"case_id\": \"b\", \"status\": \"ok\", \"elapsed_ns\": 100, \"bytes_requested\": 10, \"os\": \"linux\"}\n"
	candidate = "{\"case_id\": \"b\", \"status\": \"ok\", \"elapsed_ns\": 150, \"bytes_requested\": 5, \"os\": \"linux\"}\n{\"case_id\": \"a\", \"status\": \"ok\", \"elapsed_ns\": 90, \"bytes_requested\": 0, \"os\": \"darwin\"}\n"
	BenchReport.compare(baseline, candidate) == Ok(["a: incompatible environments", "b: time +50.0%, requested -50.0%"])
}

expect {
	grouped = |id, n, bytes| BenchJson.set(BenchJson.set(row(id, "nested", n, "1"), "family", Text("layered_grouped")), "bytes_requested", Num(bytes))
	small = grouped("small", "24", "10")
	limit = grouped("large", "96", "80")
	over = grouped("large", "96", "81")
	match (BenchReport.summarize([over, small, limit, limit]), BenchReport.summarize([over, small, limit, over])) {
		(Ok(a), Ok(b)) => a.allocation_failures.is_empty() and b.allocation_failures == ["large requested more than twice the bytes per unit of small"]
		_ => False
	}
}

expect {
	# Size order differs from case ID order. Each series has its own baseline.
	small = row("z", "first", "2", "10")
	big = BenchJson.set(row("a", "first", "8", "30"), "bytes_requested", Num("81"))
	control = row("b", "second", "4", "50")
	match BenchReport.summarize([big, control, small]) {
		Ok(report) => report.allocation_failures == ["a requested more than twice the bytes per unit of z"]
		Err(_) => False
	}
}
