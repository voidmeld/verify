# Benchmark API

`Benchmark` measures samples and compares them with budgets or baselines ([benchmark guide](../experience.md#benchmarks)). Require the `Benchmark` root (`src/benchmark-{case,check,store,types}.luau` are compatibility shims).

## Benchmarks

### `Benchmark.check`

Source: [src/benchmark/check.luau](../../src/benchmark/check.luau).
`check(spec, owned?) -> ()` — validates a benchmark spec (`owned` permits collection-owned calibration); invalid fields raise.

### `Benchmark.checkCollection`

Source: [src/benchmark/check.luau](../../src/benchmark/check.luau).
`checkCollection(collection) -> ()` — validates a collection and all members; duplicates or invalid calibration raise.

### `Benchmark.run`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).
`run(spec) -> Result` — returns samples, summaries, phases, invalidity, comparisons, and any failure (invalid specs raise; workload errors go to `failure`; calibration/contention refusals go to `invalid`).

### `Benchmark.case`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).
`case(spec) -> CaseOptions` — wraps a benchmark as an ordinary case. Failures/regressions fail the case; invalid measurements or a contended `host` (`host = { load, maximumLoadPerCore? }`; see [host contention](../experience.md#host-contention)) report `unsupported`.

### `Benchmark.collect`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).
`collect(collection) -> CollectionResult` — runs a collection with shared calibration and returns ordered member results and attempt evidence.

### `Benchmark.collection`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).
`collection(collection) -> CaseOptions` — wraps a collection as one case with all member measurements and calibration attempts.

### `Benchmark.limits`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).
`limits(spec) -> Performance.Limits` — derives limits from unit, sample count, and budget (`measureOnly` if no thresholds).

### `Benchmark.store`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).
`store(name, results) -> Stored` — creates a portable stored run record without writing files; empty names or invalid measurements raise.

### `Benchmark.storeReport`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).
`storeReport(name, report) -> Stored` — extracts stored measurements from a report (requires at least one measurement).

### `Benchmark.decode`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).
`decode(value) -> Stored` — validates a decoded stored record; malformed schema/samples/series raise.

### `Benchmark.compare`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).
`compare(baseline, candidate, options) -> Report` — returns a report comparing candidate against baseline rules (invalid rules raise; missing/incompatible/regressed measurements fail).

### `Benchmark.spread`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).
`spread(runs, options?) -> SpreadSummary` — summarizes per-measurement spread and noise across >=2 stored runs.
