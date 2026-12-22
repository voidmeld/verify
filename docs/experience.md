# Experience verification

Use the same authored case and the ordinary Verify harness to check application logic, simulated actors and native Roblox observations. The consumer provides operations, evidence collectors, reviewers, capabilities and acceptance criteria.

## One case model

Author every host with `harness:case(name, options)` and the ordinary `Core.Context`. BDD and sessions use that same context. `Core.runCase(namedCase, host)` runs one case through the harness and returns the ordinary `Report`. No separate experience case, context, runner or evidence map exists. Use direct assertions for local functions and typed operations for host interactions in the same case.

### Operations

`Core.operation({kind, name, input, output})` declares an action or a query with input and output decoders.

- `context:perform(actor, operation, input)` keeps the declared Luau input and result types.
- The decoders validate both sides of the wire boundary.
- `Core.bindOperation(operation, handler)` binds a typed handler to a host endpoint.
- Actions and queries use finite plain values. An unsupported engine value needs an explicit codec.
- A query must only read.
- `context:await(actor, query, input, predicate, pollSeconds)` polls a query with the clock and sleep of the host, within the case deadline. It refuses actions.

### Attachments

A case can attach text that it produced in the engine with `context:attach(name, mediaType, text)`. The text travels with the report. The report transport is the same on each host, and Studio returns it in digest-checked segments. These hosts carry attachments: the simulator, Lute workers, launched Studio and attached Studio. Player and Open Cloud runs report each attachment as unsupported in the `verify:attachments` case. They do not drop it silently. See [inline attachments](api/core.md#inline-attachments) for names, limits and the host step.

### Binding a host

A host binds through `harness:run({executor, capabilities, environment, bind, cancelled?})`.

- `bind(context)` runs in setup, only for selected and supported cases. Create a fresh host for each case.
- Register cleanup for a partial resource with `context:defer` before a fallible acquisition or a readiness operation.
- The harness owns the `close` of the returned host.
  Suite setup, body, teardown and cleanup then run through one failure classifier.
- Sessions, BDD surfaces, injected execution hosts and Lute worker options accept the same `bind` and `cancelled` options.
- Use the same monotonic clock for the harness and the host.

Declare required operation capabilities as `action:<name>` or `query:<name>`. Declare `capture` and `judgment` when the case needs them. A missing capability that preflight finds is `unsupported`. An undeclared operation that is unavailable during execution fails.

### Deadlines

Case options include `timeoutSeconds` and `cleanupTimeoutSeconds`. A deadline covers setup and body. Each teardown and cleanup callback gets a separate cleanup budget, five seconds by default. The budget includes recovery operations after a failed or cancelled body. Timeout and cancellation keep their own report statuses. Checks are cooperative. A blocking call must enforce the deadline that it receives, or the outer worker must interrupt it. Cleanup runs even after a failure. Its failures stay visible independently. `context:perform(actor, operation, input, deadlineSeconds?)` and `context:await(actor, query, input, predicate, pollSeconds, deadlineSeconds?)` accept a per-call deadline. The deadline is positive, finite and bounded by the remaining case time. For `await`, it bounds the whole wait. The request that reaches the host carries that deadline. A host must stop at it. If the call fails at or after its deadline, the step is `timed_out` and its message names the actor and operation. The case then runs its cleanup. A call that fails before its deadline keeps its ordinary failure.

### Progress

`Core.runCases` accepts `progress = Core.progress.create(runId, emit)`. The harness emits `{ runId, sequence, actor, caseId, step, phase, status? }` when each step starts and finishes. `sequence` is monotonic in the run. A step with no actor reports the actor `case`. A failing listener does not change the run. `Core.progress.pending(events)` lists the started steps that have not finished. `Roblox.progressChannel` frames events on the output channel and collects them in order without repeats. A run with no progress behaves as before. Progress is not evidence and no report field depends on it.

### Observations

`context:checkpoint(actor, name)`, `judge(actor, checkpoint, criterion)` and `measure(actor, name, input, limits)` attach observations to `CaseResult.evidence`. Each observation binds to the recorded step indices. Evidence survives standard report decoding, merging and transport.

- A judgment needs the captured checkpoint of that actor and an explicit reviewer verdict with reasoning.
- Capturing media alone proves no quality judgment.
- An unreviewed judgment and an insufficient measurement are unsupported. An observed defect fails.
- `context:unsupported(requirement)` records a missing runtime capability and still runs cleanup.
- A measurement keeps its inputs and limits. Report decoding recomputes the evaluation and checks it.

`Core.observationParity(leftReport, rightReport)` compares case verdicts and the inputs and observations of actions and queries. Both reports must pass. It does not certify native physics, replication timing, visual quality, sound or performance. Those claims need their own observations and assertions.

Start with [typed local operations](../examples/experience.luau), the [shared instance case](../examples/instance-case.luau) and the [failure and cleanup tests](../tests/semantic-execution.lute.verify.luau).

## Reusable instance adapter

`Roblox.instanceHost` owns instance-operation binding and fixture cleanup. Its operations `create`, `parent`, `destroy`, `setProperty`, `setAttribute` and `inspect` use stable instance IDs that the caller selects. `property(decoder)` and `attribute(decoder)` provide typed reads.

The exact same case runs with `instanceHost.simulated(actor).host` or `instanceHost.native(actor).host`. Native execution needs an already running, authorized Studio or Player context. The [native launcher](execution.md#native-studio-execution) provides isolated Studio startup and report retrieval.

`simulated(actor, environment?)` accepts a configured `Roblox.testEnvironment()`. Reuse its class, default, validation, explicit fake, virtual time and hierarchy behavior. Do not build a second engine. `Roblox.reflection.create` provides class definitions and defaults from an injected database. It implies no reflection database and no UI or physics behavior that is not implemented. Give explicit fakes for unsupported methods.

`registry({actor, createInstance, borrowed?, codec?})` exposes the same endpoints for a custom native or simulated host, including `experienceHost` remote routing. `native(actor, borrowed?, codec?)` provides the native factory and clock. A codec translates property and attribute values that are not portable. The default transport accepts only finite plain values.

Rules for instances:

- Verify does not destroy borrowed instances.
- Verify restores borrowed descendants that you moved under owned fixtures to their original parent before cleanup.
  A failed restoration prevents the destruction of their owner.
- Other changes to borrowed instances need explicit caller cleanup.
- Verify releases owned fixtures on success and on failure.
- Unknown IDs, wrong actors and invalid values fail.

## Native Roblox hosts

`Roblox.experienceHost.nativeEngine()` needs a running Roblox simulation. It reads the Studio or Player, server or client, place and engine identity.

`create(options)` binds that engine, a local actor, actor contexts, an operation registry and an optional transport, capture and judge. Injected engine records remain fixture evidence. Set `simulated = true` on the engine record of a simulated place, so that the host reports itself as `roblox-simulator`. Registered operations and given collectors and reviewers advertise their capabilities automatically. Declare extra capabilities in `options.capabilities`. `endpoint(decode, body, requires?)` validates payloads before the handler runs. Local registry operations and remote responses keep their actor and operation bindings.

`remoteTransport(context, remote, actors, playerFor?)` wraps a RemoteFunction that the caller provides. Server routing needs a player resolver. Bind native callbacks with `remoteResponder(registry, capabilities, now, actor, authorize)`. The required authorization callback checks the caller before dispatch.

Opt in to these test endpoints only in an authorized development or staging session. The caller owns endpoint installation, actor membership, authorization policy and cleanup. Capability names and response correlation do not authenticate a remote caller. Wire requests carry `remainingSeconds`. The receiving actor applies that budget to its own clock. The originating deadline still bounds the returned completion cooperatively.

The [native visibility example](../examples/roblox-experience.luau) binds an injected target and optional collectors. The [hierarchy conformance example](../examples/hierarchy-experience.luau) accepts a native Folder factory or the simulated environment and checks the same authored observations.

## Headless place boot

`Roblox.bootPlace(config, dependencies)` mounts a Rojo project in the simulated engine and runs its scripts through bounded stages: `server`, `player`, `client`, `viewport`, `character` and `settled`.
Use it to check that a place starts without diagnostics, that its client mounts the expected interface roots and that server and client scripts reach each other.

- `config` gives `projectPath`, the place `identity`, the joining `subject`, the require `aliases`, and `firstViewport` and `finalViewport`. `frames` sets how many frames run before the `settled` stage. `engineProvidedInput` is required. When true, the boot adds the default character input actions under the player and a custom camera type, as the engine does.
- `dependencies` gives the engine factory from `Lute.fixture.bridge().placeEngine`, the file host and files from `Lute.fixture`, and a cache from `Roblox.createPlaceCache`.
- `config.observe(stage, view)` runs at each stage with the engine, the runtime and the player once it exists.
- The report holds `lines` for warnings and errors, `roots` for the interface roots under PlayerGui, the script names that ran, and `step()` to advance one more frame.

Call every function in `report.runtime.closeHandlers`, then close the bridge. Close the bridge when the boot raises too, because a raised boot returns no report.
The [place boot example](../examples/place-boot.luau) boots a small [project](../examples/place-boot/default.project.json), reads the interface that its client script built and checks that the server received the client event.
[Mounted place sources](api/roblox-place.md#mounted-place-sources) lists what the simulated services model. A headless boot shows that the scripts run to a settled state in that model. Rendering, input delivery and replication need a native host.

## Simulated players

Use `SimulatedPlayers.run` to check a multi-client rule in a plain Luau process, through the same server authority that the place uses. The [reference entry](api/simulated-players.md#simulatedplayersrun) owns the authority contract and the lifecycle rules.
The [relay example](../examples/simulated-players.luau) shares one goal across three clients and takes one of them through disconnect and rejoin.
Use a [multiplayer place](multiplayer.md) when the rule lives in the scripts of a place rather than in one authority. Use [coordinated native clients](#coordinated-native-clients) when the claim needs real clients, input or replication.

## Performance observations

`Core.performance.summarize({ samples, unit, context, threshold?, percentiles?, series? })` validates dense samples that are finite and nonnegative. It keeps the environment, the signal and the timing label (`observed` or `simulated`). It computes count, mean, extrema and nearest-rank p50, p95 and p99 in the given unit. An empty observation keeps absent metrics. An optional threshold counts the samples that are strictly above it.

- `percentiles` lists more nearest-rank percentiles, for example `{ 75, 90 }`. Each is above 0 and at most 100. None repeats.
  The summary lists them in ascending order as `{ percentile, value }`. The report decoder recomputes them.
- `series` is `{ [name]: { { number } } }`. Each name holds arrays of finite numbers.
  The input keeps them raw. Verify does not interpret them. `Core.performance.checkSeries(series)` validates the shape.

`evaluate(summary, limits)` requires matching units, a positive `minimumSamples` and explicit caller limits. Ratio limits also require the matching threshold.

- An exceeded limit fails.
- Missing, insufficient, simulated or mismatched evidence is unsupported.
- Verify has no built-in budget and no built-in environment attribution.
- Caller labels do not authenticate timing. A real frame-performance claim needs samples from the actual consumer surface.

[Performance tests](../tests/performance.verify.luau) prove the calculations and refusals. `context.measure(actor, name, input, limits)` records the evaluation in the case evidence and requires a passed result through the shared harness.

## Coordinated native clients

`Roblox.multiplayer.server(context, options)` binds a server and one to eight clients to one ordinary case.

- The options give the `RemoteEvent`, a unique `runId`, the client count, an authorization callback, the server registry, the native engine, sleep and the readiness deadline.
- `armed` can announce that the server listener is connected.
- Clients wait for that announcement. Each then calls `multiplayer.client` with the same remote and run ID, its registry, capabilities, clock and spawn function.
- The optional `capture` and `close` callbacks collect client evidence and release client resources.

The server assigns `client-1` through `client-N` in join order. These are run-local identities, not account IDs. Cases use `context:perform`, `await` and `checkpoint` against these actors or against `server`. The coordinator checks the actual sender identity, the run and request identity, deadlines and disconnects. Cleanup waits for connected clients to acknowledge the release. Missing or failed cleanup fails the case.

The [runnable example](../examples/multiplayer.luau) clicks UI in one client and observes the replicated counter on the server and on the second client. Its native client images are temporary and explicitly limited evidence. Use a durable capture callback to keep per-client images.

`Roblox.inputHost` declares the operations `key`, `pointer`, `text`, `move`, `wheel`, `touch`, `gamepad`, `stick` and `trigger`. [Input drivers](api/roblox-fakes.md#input-drivers) owns their payloads and limits.

- `native()` uses `UserInputService:CreateVirtualInput()`. It returns nil when that is unavailable.
- Register only the available capabilities. Unavailable input is not a pass.
- `registry(backend)` binds the operations. `backend.close()` releases held keys and mouse buttons.
- `screenCenter(guiObject)` converts the rendered GUI bounds to screen coordinates, including the top-bar inset.
- Pointer coordinates are screen pixels.
- Roblox still rejects reserved keys and interactions with protected CoreGui.

The native backend uses real virtual input.

`simulated(environment, { playerGui, inputService, layout, inset, library, read? })` returns the same driver interface over the existing simulated environment. It also binds `GetGuiObjectsAtPosition`, `CreateVirtualInput`, `GetMouseLocation` and `GetLastInputType` on the given instances. `layout` is the fixture's layout controller. `inset()` provides the current captured profile inset; there is no built-in top-bar constant. `library` provides the reflection-bound datatypes. `activationWindowSeconds` is a finite positive interval given by the caller. Repeated activation counts use release-to-release time and separate history for each target. A Windows Studio Client capture, version `0.744.0.7441077`, counted releases 0.495 seconds apart together and reset after 0.518 seconds. Its tests use a 0.5-second modeled interval. This capture does not establish a universal platform interval. Styled scenes require the same effective-property reader for layout and input.

The current modeled subset is rectangular ScreenGui geometry, left-button press/release, right-button press/release with click events on buttons, hover events and repeated activation. Global and Sibling ordering, clipping, hidden ancestry and non-interactable ancestry are modeled. InputObject and VirtualInput use engine-owned objects in the same environment. InputObject positions exclude the GUI inset; mouse event coordinates include it. Virtual mouse movement has zero Delta, including explicit moves to the same coordinates. Button Delta is the screen displacement since the previous button event. Held button objects keep their position until the next button event. This subset starts with a warmed MouseMovement Change state. It does not model the initial Begin state observed in a fresh Studio process. Closing cancels retained input without activating a target and releases owned input Objects. It also disconnects heartbeat reconciliation and disposes its scoped method overrides. Later method owners remain installed. This is modeled cleanup, not a native input cancellation claim.

Explicit activation counts, cross-target releases, equal DisplayOrder across ScreenGuis, keyboard, text, touch, gamepad, drag detectors, input contexts and unsupported layout mechanisms raise outside the rules in the [input host reference](api/roblox-fakes.md#input-actions-from-device-input). GuiState-driven visual feedback and native rendering are not established. Scene changes update hit testing and silently invalidate retained hover on a modeled frame. They do not emit hover or input events without explicit pointer input. Record these limitations; do not register a native input capability.

## Benchmarks

`Benchmark.case(spec)` (`src/benchmark/init.luau`, host side) is an ordinary case. `Benchmark.run(spec)` returns the raw result.

A spec provides these fields:

- `name`, `unit` (`seconds`, `milliseconds` or `microseconds`), `warmup`, `samples` and `iterations?`.
- Either `workload` or `phases`. See [phases](#phases).
- `budget?` with `p50`, `p95`, `p99` and `maximum`.
  Without a budget, the case passes as measured only. It carries that limitation and the evaluation reason `measured`. Acceptance policy then decides.
- `percentiles?`: more nearest-rank percentiles for every summary, for example `{ 75, 90 }`.
- `environment = { observed, accepted?}`.
- `maxSpread`, `yardstick` and `baseline`, all optional.
  A `baseline` is a `value` or recorded `samples`. It can include the `yardstick` that was recorded with it, which normalizes the comparison across machines.
  `yardstickStatistic` selects the current yardstick reading.
  `median` is the default. It uses the median of readings before and after.
  `p95` uses the mean of the two p95 readings.
  Record the baseline yardstick with the same statistic.
  `yardstick = { run, samples, maxSpread, maxDrift, iterations?, warmup?, driftStatistic?, driftBase? }` sets calibration.
  Each sample runs `iterations` calls and records duration per call. The default is 1.
  Before each endpoint, `warmup` batches run outside the samples. The default is 0.
  Longer batches reduce short interruptions. They do not validate a changing CPU rate.
  Drift is the change between the readings before and after, divided by a base.
  `driftStatistic` selects `median` or `p95`. The default is `median`.
  `driftBase` selects `first` or `mean`. The default is `first`.
  `first` uses the earlier reading. `mean` uses the mean of both readings.
  `floor = { limit, metric?, recorded? }` identifies results below the noise level.
  `regressed` is false when both the observed floor metric and recorded baseline are at or below `limit`.
  `limit` uses the spec unit. `metric` defaults to the baseline metric.
  `recorded` is the baseline value for the floor metric.
  It is required when the metrics differ and the baseline has no samples.
  The comparison reports `floored`.
- `acceptedBaselines`.
- `judge`: a callback over the raw samples, the series and the summary. It returns a refusal message.
- `setup` and `teardown`: run once, untimed.
- `beforeSample`, `finalize` and `afterSample`: see [the sample lifecycle](#the-sample-lifecycle).
- `warmupScope?`: `workload` (default) or `sample`.
- `heap`: `{ probe, unit, maximumGrowth?}`.
- `host`: `{ load, maximumLoadPerCore? }`. See [host contention](#host-contention).
- `deadlineSeconds`: the deadline for all attempts together.
- `clock`: an injectable clock. The default is `os.clock`. A gate provides its own.

When a single timing has yardstick drift, Verify measures it again, up to three attempts in total. Each attempt repeats warmup, measures the yardstick before and after, and takes new workload samples. The drift threshold and budgets stay the same. The deadline applies to all attempts together. Setup and teardown run once. A workload failure or another invalid measurement stops retries. A yardstick spread rejection can retry only when drift is also present. Persistent drift remains unsupported. A valid run never triggers a retry.

The raw timing result has an `attempts` count. It is 1 without a retry, 2 or 3 after retries, and 0 if setup fails. The samples, yardstick readings, summaries and verdicts describe the final attempt. `elapsedSeconds` includes all attempts, setup and teardown. The case report records the count in a step named `benchmark <name> attempts: <count>`. Collection members use the separate collection policy below.

The consumer owns identities, budgets and units. No machine is a universal baseline.

`Benchmark.collection({ name, yardstick, benchmarks, calibrationAttempts? })` is one case whose members share a yardstick. A gate declares it as `{ kind = "benchmark", collection = collection }`. The collection measures the yardstick before and after the whole collection. `Benchmark.collect` returns the raw result.

- After the second reading, each member runs its baseline comparison, including `baseline.yardstick` normalization, and its `judge`.
  They use the yardstick samples from before and after the collection.
- The judge view carries these samples raw (`yardstickBefore`, `yardstickAfter`) and summarized (`yardstickBeforeSummary`, `yardstickAfterSummary`).
  A caller can apply its own normalization and rules.
- A drifting yardstick marks the members unsupported and skips their judges.
- `calibrationAttempts` defaults to 1. It accepts whole numbers through 4.
  Higher values permit collection retries after yardstick drift or spread failure.
  Retries require completed workloads without failures or other invalid measurements.
  Valid measurements and workload failures never trigger retries.
  Invalid calibration on the last attempt stays unsupported.
  `Benchmark.collect` keeps raw attempts in `attempts`.
  The case attaches calibration, member and phase samples in `calibration-attempts.tsv`.

Warmup runs are untimed. Exactly `samples` timed samples follow, and each sample averages `iterations` runs. Verify never retries a valid run to obtain a passing verdict. The measurement evidence of the case keeps all raw samples.

### The sample lifecycle

One sample runs these steps in order:

1. `beforeSample()` runs untimed. Its first return value is the sample state. Build a fresh environment here.
2. The timed region runs the `workload` for `iterations` runs. Then it runs `finalize(state, sampler)` once, for example a drain.
   `finalize` needs `iterations` of 1. A drain that you want timed belongs here, not in `afterSample`.
3. `afterSample(state, sampler)` runs untimed. Release the environment here.
   It runs after a failed sample too. The first failure stays the reported failure.

`workload` and phases receive `(state, sampler)`. `state` is nil when no `beforeSample` ran. `warmupScope = "workload"` runs only the timed steps in each warmup run, with no hooks and a nil state. `warmupScope = "sample"` runs the whole lifecycle in each warmup run. Nothing from a warmup run is recorded. A spec with phases and a `beforeSample` needs `warmupScope = "sample"` when it warms up.

### Phases

`phases = { { name, run, budget?, maxSpread?, baseline?, judge? }, ... }` replaces `workload`. One sample runs the phases in order on the state from `beforeSample`. Each phase has its own timing. Declare the list with its type, `local phases: { Benchmark.Phase } = { first, second }`. Then each `run` takes only the parameters that it uses.

- Each phase has its own raw samples, summary, budget, baseline comparison, `maxSpread` and judge.
  The judge view names the phase in `phase`.
- Each phase is one measurement of the one case. Its name is `<spec name>/<phase name>`.
  The same holds for each member of a collection.
- The spec-level `budget`, `baseline`, `judge`, `maxSpread`, `finalize` and `iterations` are not allowed with phases.
- `Result.samples` holds the sum of the phases of each sample. `Result.phases` holds one `PhaseResult` for each phase.
- A phase that raises fails the sample. Verify records no partial sample.
- An unbudgeted phase carries the limitation `measured only: no budget declared for phase <name>`.

### Auxiliary series

`sampler.series(name, values)` keeps an array of finite numbers for the sample, for example per-frame durations or counters. Each call adds one array to the series `name`. The series stays raw in the measurement input and in `judge` (`view.series`). Verify does not interpret it. A series recorded in a phase belongs to that phase. A series recorded in `afterSample` belongs to the case, or to the last phase of a phased case. A series from a warmup run is discarded. A series with a blank name or a value that is not finite fails the sample.

### Host contention

The clock reads wall time. Under Lute, `os.clock` is wall time too, and Lute has no process CPU clock.
On a busy host a sample waits for a core, so unchanged code measures slower. A budget cannot tell that from a regression.

`host = { load, maximumLoadPerCore? }` guards a benchmark against a busy host.
`load()` returns `{ average, cores }`: the load average of the host and its logical core count.
It returns nil when the host cannot tell. The consumer provides the probe, and Verify reads no host state itself.
This probe works under Lute on macOS and Linux:

```luau
local process = require "@std/process"
local system = require "@std/system"

local function hostLoad(): Benchmark.HostLoad?
	local options: process.ProcessRunOptions = { env = { LC_ALL = "C" } }
	local ran, uptime = pcall(process.run, { "uptime" }, options)
	if not ran or not uptime.ok then
		return nil
	end
	local average = tonumber(string.match(uptime.stdout, "load averages?:%s*([%d.]+)") or "")
	return if average ~= nil then { average = average, cores = system.threadCount() } else nil
end

benchmarkSpec.host = { load = hostLoad }
```

Verify reads the probe before the warmup and after the last sample. It also reads it when the deadline stops the samples.

- The host is contended when `average` is above `cores * maximumLoadPerCore`. `maximumLoadPerCore` defaults to 1.
- A contended reading before the warmup skips the workload.
- A contended reading after the samples keeps the raw samples as measured only.
  Verify applies no budget and no baseline to them, and asks no judge.
- The case is unsupported. It is not passed, and it is not an over-budget failure.
  A run with such a case does not satisfy `passed == total`.
- The missing requirement names the load, the core count, the limit and the next step.
- Verify does not retry. Run the benchmark again when the host is quiet.
- A raising workload and a heap limit still fail.
- A nil reading, a raising probe or a reading that is not a finite load on a positive core count applies no guard.
  A spec without `host` behaves as before.
- A member of a collection declares its own `host`.

The report prints the reason in place of a verdict:

```text
  unsupported sort 2000 numbers
              missing: measurement:host_contended (load 24.10 on 12 cores before the samples, above the allowed 12.00; rerun when the host is quiet)
```

### Compare stored runs

`Benchmark.store(name, results)` returns a stored run: `{ schemaVersion, name, measurements }`. Each measurement is `{ name, unit, environment, samples }`. A phase is its own measurement. `Benchmark.storeReport(name, report)` returns the same stored run from a report. Use it for a benchmark that a gate ran. It reads the measurement evidence of every case, so phases are included. It stores the samples, the unit and the environment. It raises when the report has no measurement evidence. Write it with `Lute.encode`. Read it with `Benchmark.decode(Lute.parse(text))`, which validates it.

`Benchmark.compare(baseline, candidate, { rule, rules?, minimumSamples?, executor?, now? })` returns an ordinary `Core.Report`. Each measurement of the baseline is one case. A rule is `{ ratio, floor, metric?}`. `metric` is `p50` (default), `p95`, `p99` or `maximum`. `rules[name]` replaces `rule` for one measurement.

- A case fails when the candidate metric is above both `baseline * ratio` and `baseline + floor`.
  `ratio` is at least 1. `floor` is in the unit of the measurement.
- A measurement that only one run has fails. So does a different unit or environment.
- The measurement evidence holds the candidate samples and the limit.

`Benchmark.spread(runs, { metric? }?)` summarizes N stored runs of the same benchmarks. It needs at least two runs. For each measurement in every run, it lists the metric value of each run and their `minimum`, `maximum`, `median`, `mean`, `deviation` and `relativeRange` (`(maximum - minimum) / median`). A measurement that some run lacks is in `incomplete`. A different unit or environment fails.

The verdict follows these rules:

- A run within budget passes.
- A run over budget, or a baseline regression beyond `tolerance`, fails.
- Anything that makes the numbers untrustworthy is reported as the missing `measurement:<reason>`.
  The status is unsupported unless the budget also failed.
- A [contended host](#host-contention) is unsupported even when the samples are over budget.
- Environment or baseline mismatch skips the workload. So does a host that is contended before the warmup.
- A raising workload or an invalid clock fails.

| Reason | Meaning |
| --- | --- |
| `environment_mismatch` | The observed environment is not an accepted environment. |
| `baseline_mismatch` | The baseline identity, environment or unit does not match. |
| `unstable` | `(p95 - p50) / p50` exceeds `maxSpread`. |
| `yardstick_unstable` | The yardstick spread exceeds `yardstick.maxSpread`. |
| `yardstick_drift` | A fixed CPU workload sampled before and after moves more than `maxDrift`, by the declared `driftStatistic` and `driftBase`. |
| `heap_unsupported` | The probe returned no reading. |
| `deadline_exceeded` | The benchmark passed its deadline. |
| `host_contended` | The `host.load` probe read a load above `cores * maximumLoadPerCore` before or after the samples. |

A heap probe is the `heap` option that the consumer provides. Verify never forces a collection. A summary also carries `total` and `deviation`.
