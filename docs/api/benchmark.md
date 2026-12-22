# Benchmark API

`Benchmark` measures samples and compares them with limits or a baseline.

## Benchmarks

A benchmark warms up work, records samples and evaluates explicit limits or a baseline.
The [benchmark guide](../experience.md#benchmarks) describes setup and measurement limits.

Require the `Benchmark` root. `src/benchmark-case.luau`, `src/benchmark-check.luau`, `src/benchmark-store.luau` and `src/benchmark-types.luau` are compatibility shims.
Each one returns the module of the same name under `src/benchmark` and adds nothing. They stay for callers that pinned those paths before the root existed.

### `Benchmark.check`

Source: [src/benchmark/check.luau](../../src/benchmark/check.luau).

`check(spec: Spec, owned: boolean?) -> ()`

Returns: No value after validating a benchmark specification. `owned` permits collection-owned calibration.

Failures: Invalid samples, budgets, phases, baselines or calibration raise.

```luau
Benchmark.check(benchmarkSpec)
```

### `Benchmark.checkCollection`

Source: [src/benchmark/check.luau](../../src/benchmark/check.luau).

`checkCollection(collection: Collection) -> ()`

Returns: No value after validating the collection and its members.

Failures: Invalid calibration, duplicate member names or invalid member specifications raise.

```luau
Benchmark.checkCollection(benchmarkCollection)
```

### `Benchmark.run`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).

`run(spec: Spec) -> Result`

Returns: Samples, summaries, phases, invalidity, comparisons and any failure.

Failures: Invalid specifications raise. Work failures become `failure`; calibration and host contention refusals remain in `invalid`.

```luau
local measured = Benchmark.run(benchmarkSpec)
```

### `Benchmark.case`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).

`case(spec: Spec) -> CaseOptions`

Returns: A case definition that records benchmark measurements in the standard report.

Failures: Invalid specifications raise at construction. Measurement failures or regressions fail the running case.
An invalid measurement leaves the case unsupported. With `host`, a busy host does too, in place of a budget verdict.

```luau
harness:case("measures work", Benchmark.case(benchmarkSpec))
```

`hostLoad` is a caller-supplied `() -> Benchmark.HostLoad?` that returns `{ average, cores }`, or nil when unknown.
[Host contention](../experience.md#host-contention) gives a Lute probe and the report line.

```luau
local guarded = table.clone(benchmarkSpec)
guarded.host = { load = hostLoad, maximumLoadPerCore = 1 }
harness:case("measures work on a quiet host", Benchmark.case(guarded))
```

### `Benchmark.collect`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).

`collect(collection: Collection) -> CollectionResult`

Returns: Ordered member results with collection calibration and attempt evidence.

Failures: Invalid collections raise. Execution and calibration failures remain in the result.

```luau
local collected = Benchmark.collect(benchmarkCollection)
```

### `Benchmark.collection`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).

`collection(collection: Collection) -> CaseOptions`

Returns: One case definition that records all member measurements and calibration attempts.

Failures: Invalid collections raise. Member failures and invalid measurements remain visible in the case.

```luau
harness:case("measures collection", Benchmark.collection(benchmarkCollection))
```

### `Benchmark.limits`

Source: [src/benchmark/init.luau](../../src/benchmark/init.luau).

`limits(spec: Spec) -> Performance.Limits`

Returns: Limits derived from unit, sample count and budget. With no thresholds, it sets `measureOnly`.

Failures: It expects a valid specification. Validate with `check` first.

```luau
local limits = Benchmark.limits(benchmarkSpec)
```

### `Benchmark.store`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).

`store(name: string, results: { Result }) -> Stored`

Returns: A portable stored measurement record. It writes no file.

Failures: An empty name or invalid encoded measurements raise.

```luau
local stored = Benchmark.store("candidate", { measured })
```

### `Benchmark.storeReport`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).

`storeReport(name: string, report: Report) -> Stored`

Returns: A portable record of the report measurements. The report must contain at least one measurement.

Failures: An empty name or malformed measurements raise.

```luau
local stored = Benchmark.storeReport("candidate", report)
```

### `Benchmark.decode`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).

`decode(value: unknown) -> Stored`

Returns: A validated stored record.

Failures: Invalid schema, names, measurements, samples or series raise.

```luau
local baseline = Benchmark.decode(savedBaseline)
```

### `Benchmark.compare`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).

`compare(baseline: Stored, candidate: Stored, options: CompareOptions) -> Report`

Returns: An ordinary report for declared comparison rules.

Failures: Invalid rules raise. Missing, incompatible or regressed measurements do not pass.

```luau
local comparison = Benchmark.compare(baseline, stored, comparisonOptions)
```

### `Benchmark.spread`

Source: [src/benchmark/store.luau](../../src/benchmark/store.luau).

`spread(runs: { Stored }, options: SpreadOptions?) -> SpreadSummary`

Returns: Per-measurement spread and noise summaries across stored runs.

Failures: Malformed records or invalid spread options raise.

```luau
local spread = Benchmark.spread({ baseline, stored })
```
