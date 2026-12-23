# Experience verification

Use one authored case and the ordinary Verify harness for local logic, simulated actors, and native Roblox observations. Consumers provide operations, evidence collectors, reviewers, capabilities, and acceptance criteria.

## One case model

Author every host with `harness:case(name, options)` and `Core.Context` (BDD, sessions, and `Core.runCase` share the same model). Mix direct assertions and typed host operations in the same case.

### Operations

`Core.operation({ kind, name, input, output })` declares a typed action or read-only query with wire decoders; `Core.bindOperation(operation, handler)` binds a host endpoint.
- `context:perform(actor, operation, input)` preserves Luau types over finite plain values (unsupported engine values need an explicit codec).
- `context:await(actor, query, input, predicate, pollSeconds)` polls a query within the case deadline (refuses actions).

### Attachments

`context:attach(name, mediaType, text)` carries UTF-8 text in the report (supported on simulator, Lute workers, launched/attached Studio; Player and Open Cloud report unsupported in `verify:attachments`). See [inline attachments](api/core.md#inline-attachments).

### Binding a host

Bind via `harness:run({ executor, capabilities, environment, bind, cancelled? })` (also supported by sessions, BDD, execution hosts, and Lute workers):
- `bind(context)` runs in setup for selected, supported cases (create a fresh host per case; use the same monotonic clock).
- Register cleanup with `context:defer` before fallible acquisitions; the harness owns `host.close`.
- Declare required capabilities as `action:<name>`, `query:<name>`, `capture`, or `judgment` (missing preflight capability → `unsupported`; unavailable undeclared op → `failed`).

### Deadlines

`timeoutSeconds` covers setup + body; `cleanupTimeoutSeconds` (default 5s) gives each teardown/cleanup callback its own budget. Cleanup always runs and failures stay independent.
`context:perform` and `context:await` accept an optional per-call `deadlineSeconds` bounded by remaining case time; calls failing at/after deadline report `timed_out` naming actor and operation.

### Progress

`Core.runCases` accepts `progress = Core.progress.create(runId, emit)`, emitting monotonic `{ runId, sequence, actor, caseId, step, phase, status? }` events (default actor `case`; listener errors suppressed). `Core.progress.pending(events)` lists unfinished steps; `Roblox.progressChannel` frames/collects them. Progress is never evidence.

### Observations

`context:checkpoint(actor, name)`, `judge(actor, checkpoint, criterion)`, and `measure(actor, name, input, limits)` attach step-bound evidence to `CaseResult.evidence`.
- Judgments require a captured checkpoint and explicit reviewer verdict; unreviewed judgments and insufficient measurements are `unsupported`.
- `context:unsupported(requirement)` marks missing runtime capabilities and still runs cleanup. Report decoding recomputes measurement evaluations.
- `Core.observationParity(leftReport, rightReport)` compares passing reports' action/query observations (does not certify physics, rendering, audio, or performance).

See [typed local operations](../examples/experience.luau), [shared instance case](../examples/instance-case.luau), and [failure/cleanup tests](../tests/semantic-execution.lute.verify.luau).

## Reusable instance adapter

`Roblox.instanceHost` binds `create`, `parent`, `destroy`, `setProperty`, `setAttribute`, and `inspect` (plus typed `property`/`attribute` reads) using caller-chosen IDs.
- Run the same case via `instanceHost.simulated(actor, environment?)` (reusing `Roblox.testEnvironment()` or `Roblox.reflection.create`) or `instanceHost.native(actor, borrowed?, codec?)` (see [native launcher](execution.md#native-studio-execution)).
- `registry({ actor, createInstance, borrowed?, codec? })` builds endpoints for custom hosts.
- Borrowed instances are never destroyed; borrowed descendants moved under owned fixtures are restored before cleanup (failed restoration blocks owner destruction). Owned fixtures always clean up.

## Native Roblox hosts

`Roblox.experienceHost.nativeEngine()` reads Studio/Player, server/client, place, and engine identity from a running Roblox simulation.
- `create(options)` binds engine (`simulated = true` reports `roblox-simulator`), local actor, contexts, registry, and optional transport/capture/judge. Registered ops advertise capabilities automatically. `endpoint(decode, body, requires?)` validates payloads.
- `remoteTransport(context, remote, actors, playerFor?)` wraps a `RemoteFunction`; `remoteResponder(registry, capabilities, now, actor, authorize)` binds authorized callbacks. Wire requests forward `remainingSeconds`.
- Opt in only in authorized dev/staging sessions; callers own authorization and cleanup. See [native visibility](../examples/roblox-experience.luau) and [hierarchy conformance](../examples/hierarchy-experience.luau).

## Headless place boot

`Roblox.bootPlace(config, dependencies)` mounts a Rojo project in the simulated engine and runs bounded stages: `server`, `player`, `client`, `viewport`, `character`, `settled`.
- `config`: `projectPath`, `identity`, `subject`, `aliases`, `firstViewport`, `finalViewport`, `frames`, required `engineProvidedInput` (adds default character actions + custom camera), and optional `observe(stage, view)`.
- `dependencies`: `Lute.fixture.bridge().placeEngine`, `Lute.fixture.host`/`files`, and `Roblox.createPlaceCache`.
- Report exposes `lines` (warnings/errors), `roots` (`PlayerGui` roots), ran script names, and `step()`. Call every `report.runtime.closeHandlers` function and close the bridge (even if boot raises). See [place boot example](../examples/place-boot.luau), [project](../examples/place-boot/default.project.json), and [mounted place sources](api/roblox-place.md#mounted-place-sources).

## Simulated players

`SimulatedPlayers.run` checks multi-client rules in plain Luau against one server authority (see [reference](api/simulated-players.md#simulatedplayersrun) and [relay example](../examples/simulated-players.luau)). Use a [multiplayer place](multiplayer.md) for place scripts, or [coordinated native clients](#coordinated-native-clients) for real clients.

## Performance observations

`Core.performance.summarize({ samples, unit, context, threshold?, percentiles?, series? })` validates finite nonnegative samples, keeping `context` (`observed` or `simulated`) and computing count, mean, extrema, p50/p95/p99, optional `percentiles`, optional threshold exceedances, and raw `series` (`Core.performance.checkSeries`).
- `evaluate(summary, limits)` requires matching units, positive `minimumSamples`, and explicit limits (ratio limits need matching threshold). Exceeded limits fail; missing/insufficient/simulated/mismatched evidence is `unsupported`.
- See [performance tests](../tests/performance.verify.luau). `context:measure` records and checks evaluations in case evidence.

## Coordinated native clients

`Roblox.multiplayer.server(context, options)` binds a server and 1–8 clients (`client-1`..`client-N` in join order) via a `RemoteEvent`, unique `runId`, authorization callback, and `armed` signal; clients call `multiplayer.client` with optional `capture`/`close`. Cleanup waits for client release acks; missing/failed cleanup fails the case. See [multiplayer example](../examples/multiplayer.luau).

`Roblox.inputHost` declares `key`, `pointer`, `text`, `move`, `wheel`, `touch`, `gamepad`, `stick`, and `trigger` ([input drivers](api/roblox-fakes.md#input-drivers)):
- `native()` uses `UserInputService:CreateVirtualInput()` (`nil` if unavailable); `screenCenter(guiObject)` returns screen pixels with top-bar inset; `backend.close()` releases held inputs.
- `simulated(environment, { playerGui, inputService, layout, inset, library, read?, activationWindowSeconds? })` binds `GetGuiObjectsAtPosition`, `CreateVirtualInput`, `GetMouseLocation`, and `GetLastInputType` over rectangular ScreenGui geometry (left/right click, hover, repeated activation, Global/Sibling ordering, clipping, hidden/non-interactable ancestry). `InputObject` positions exclude GUI inset; mouse events include it; starts with warmed `MouseMovement` `Change` state. Closing cancels retained input and disconnects listeners.
- Unmodeled interactions raise outside [input actions](api/roblox-fakes.md#input-actions-from-device-input); do not register a native input capability for simulated input.

## Benchmarks

`Benchmark.case(spec)` (`src/benchmark/init.luau`) wraps a benchmark as an ordinary case; `Benchmark.run(spec)` returns the raw result.
- Spec fields: `name`, `unit` (`seconds`|`milliseconds`|`microseconds`), `warmup`, `samples`, `iterations?`, `workload` or `phases`, `budget?` (`p50`/`p95`/`p99`/`maximum`; omitted → measured-only limitation), `percentiles?`, `environment = { observed, accepted? }`, `maxSpread?`, `yardstick?`, `baseline?`, `acceptedBaselines?`, `judge?`, `setup?`/`teardown?`, `beforeSample?`/`finalize?`/`afterSample?`, `warmupScope?` (`workload`|`sample`), `heap?`, `host?`, `deadlineSeconds?`, `clock?` (default `os.clock`).
- **Yardstick & baseline:** `yardstick = { run, samples, maxSpread, maxDrift, iterations?, warmup?, driftStatistic? (median|p95), driftBase? (first|mean) }` calibrates before/after. Single benchmarks retry up to 3 attempts on yardstick drift (sharing `deadlineSeconds`; recorded in `attempts` and step `benchmark <name> attempts: <count>`). `baseline` (`value` or `samples`, optional `yardstick` and `floor = { limit, metric?, recorded? }`) normalizes cross-machine comparisons and reports `floored` below noise floor.
- **Collections:** `Benchmark.collection({ name, yardstick, benchmarks, calibrationAttempts? (1..4) })` (`Benchmark.collect`) shares one before/after yardstick across members, passing raw/summarized yardsticks to each `judge` and attaching `calibration-attempts.tsv` on retries.

### The sample lifecycle

1. `beforeSample()` (untimed) returns `state`.
2. Timed region runs `workload(state, sampler)` for `iterations` runs, then optional `finalize(state, sampler)` (requires `iterations == 1`).
3. `afterSample(state, sampler)` (untimed) always runs, even on failure.

`warmupScope = "workload"` runs only the timed region (nil state); `"sample"` runs the full lifecycle (required for phased specs with `beforeSample`). Warmup data is discarded.

### Phases

`phases = { { name, run, budget?, maxSpread?, baseline?, judge? }, ... }` replaces `workload` (disallows spec-level `budget`/`baseline`/`judge`/`maxSpread`/`finalize`/`iterations`). Each phase records measurement `<spec>/<phase>`; `Result.samples` holds per-sample sums. Any raising phase fails the sample with no partial record.

### Auxiliary series

`sampler.series(name, values)` appends a finite-number array to raw `view.series` (scoped to current phase, or case/last phase in `afterSample`; warmup discarded; blank names or nonfinite values fail the sample).

### Host contention

`host = { load, maximumLoadPerCore? (default 1) }` guards wall-time benchmarks against busy hosts. `load()` returns `{ average, cores }` or `nil` (consumer-supplied; checked before warmup and after samples/deadline).
- Contended before warmup skips workload; contended after keeps samples as measured-only without judging. Both report `unsupported` with `missing: measurement:host_contended` (never retried; raising workloads and heap limits still fail).

### Compare stored runs

- `Benchmark.store(name, results)` and `Benchmark.storeReport(name, report)` create `{ schemaVersion, name, measurements }` (encode with `Lute.encode`, validate with `Benchmark.decode(Lute.parse(text))`).
- `Benchmark.compare(baseline, candidate, { rule, rules?, minimumSamples?, executor?, now? })` returns a `Core.Report`; a case fails when candidate exceeds both `baseline * ratio` (`>= 1`) and `baseline + floor` for `metric` (`p50`|`p95`|`p99`|`maximum`). Missing measurements or unit/environment mismatches fail.
- `Benchmark.spread(runs, { metric? }?)` summarizes >=2 runs (`minimum`, `maximum`, `median`, `mean`, `deviation`, `relativeRange`, plus `incomplete`).

| Verdict reason (`measurement:<reason>`) | Meaning |
| --- | --- |
| `environment_mismatch`, `baseline_mismatch` | Environment, baseline identity, or unit mismatch (skips workload). |
| `unstable`, `yardstick_unstable` | `(p95 - p50) / p50` exceeds `maxSpread` or `yardstick.maxSpread`. |
| `yardstick_drift` | Before/after yardstick moved more than `maxDrift`. |
| `heap_unsupported` | Consumer `heap` probe returned no reading. |
| `deadline_exceeded` | Benchmark passed `deadlineSeconds`. |
| `host_contended` | `host.load` exceeded `cores * maximumLoadPerCore` (always `unsupported`, even if over budget). |
