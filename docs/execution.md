# Execution contract

A plan is a finite set of units, declared capabilities, and policy. Verify executes it; consumers own locators, discovery, changed-file reachability, and authorized hosts.

`Core.execute` validates the plan draft, normalizes IDs/locators/groups/tags/requirements/weights/policy (duplicates and invalid fields fail), selects by IDs/tags/capabilities/groups/predicate, and partitions deterministically while keeping fixture groups whole. The plan digest binds meaning, not timing.

## Host boundary

`Core.execute(plan, host, options?)` drives capability negotiation, fixture setup/cleanup, batching, run deadlines, failure accounting, and report composition.

- Hosts implement `runBatch`; optional `runQueue(parallel, take, deliver)` provides rolling dispatch (Lute host implements it; others use `runBatches`). Executor checks cancellation, deadlines, and fail-fast before each dispatch and keeps attempts in batch order.
- Batch outcomes are `returned`, `faulted`, `timed_out`, or `cancelled`. Only a returned valid report carries verdicts; a clean exit without a report is a fault. Hosts must stop timed-out/cancelled work and account for every batch.
- Completeness derives from the original plan: narrowing, missing results, faults, and contradictory retries stay explicit. A narrowed pass is not the complete gate.
- Retries apply only to declared infrastructure outcomes and keep every attempt; ordinary assertion failures are never retried. Fixture/cleanup failures stay independent. Artifact references do not prove durability or authenticity.
- `src/core` exports `Host`, `BatchOutcome`, `ExecutionOptions`, `PlanPolicy`, `ExecutionReport`. [Behavioral tests](../tests/execution.verify.luau) cover dropped, reordered, duplicate, forged, and disagreeing deliveries.

## Case lifecycle and waits

Every host uses the [ordinary harness context](experience.md#one-case-model):
1. Acquire actors/resources in `bind(context)`.
2. Register cleanup via `context:defer` before each fallible acquisition.
3. Wait for readiness via `context:await`.
4. Put actions, assertions, and checkpoints in the case.

Body and cleanup failures stay separate. Use `Lute.host` to bound worker process trees externally.

## Lute workers

`Lute.host({ worker, command?, directory?, capabilities?, arguments?, deadlineSeconds?, ... })` runs `<command> <worker> <batch.json> <result.json> [-- <arguments>]` per batch (default deadline 60s; use distinct directories per concurrent run). Workers derive selection from `--case=`, `--tag=`, `--tier=`, `--name=`, and `--source=`.

- Two styles (same session/classifier, no global registry): `worker` calls each module's returned registrar; `selfRegisteringWorker` calls `load(locator, harness)` for BDD-style suites ([example](../examples/self-registering-worker.luau)).
- `classifyLoadFailure` may map known prerequisites to skipped/unsupported; unrecognized/throwing classifiers and broken registrations fail. Missing sources stay named cases.
- Host reads the written report (ignoring exit status); missing/unreadable reports fault, timeouts are `timed_out`.
- `Lute.corpus` provides `discover({ listDir, rules, order?, compare? })` (`"sorted"` or `"walk"`), require-affinity grouping, literal subset matching, worker bounds, and lock text. `Lute.decodeBatch` reads worker batch files.

### Limits

Deadlines kill the entire worker process tree (including grandchildren) and also terminate orphaned commands within seconds if the parent dies:
- **POSIX:** `sh` kills the worker's process group (created via job control, `setsid`, or `perl` `setsid` and verified before launch).
- **Windows:** `src/lute/tree-watchdog.luau` runs a reporter and kills its tree with `taskkill /T /F`, returning exit code/stdout/stderr in one length-framed record (specs use a `taskkill` stand-in).
- Signal-killed commands exit `128 + signal`; reports from killed workers are refused. If no mechanism works, the command does not start (`unsupported = true`, `ok = false`). `src/lute/runtime.luau` selects the platform mechanism.

## Retained heap estimates on Lute

`Lute.memory.measure({ setup, run, teardown, iterations, warmup?, afterRun?, rehearsals? }, options?)` reads baseline heap, runs setup + iterations, reads mounted heap, runs teardown, and reads final heap (teardown runs even on failure; call outside timed measurements).
- `rehearsals` (default 0) runs full lifecycles before baseline to warm one-time caches.
- `measure` pre-grows string-table headroom to avoid step-resize noise. Returns raw readings plus `mountedKb` (mounted − baseline), `releasedKb` (mounted − teardown), and `teardownRetainedKb` (teardown − baseline).
- `Lute.memory.settle(options?)` (`gc-witness-low-water/5`) drives GC with 8 KiB buffers and weak-reference witnesses, sampling lowest heap after cycle 1. Options: `cycles` (default 4, >=2), `maxAllocations` (default 1,000,000), `deadlineSeconds` (default 5). Incomplete collection raises.
- `Lute.memory.create({ now, heap, witness, pressure })` injects host operations. Estimates Luau heap only (not RSS or engine memory); consumer owns noise thresholds.

## Declarative gates

`Gate.define({ id, producers, policy? })` declares required producers; `Lute.gate.run(gate, options?)` executes via `Core.execute` into one `Core.Report`. Other hosts call `Gate.run(gate, executor, { runId, ... })`.
- `options.processLimit` caps concurrent command + test worker process trees (commands get priority over queued test batches; wait counts toward producer deadline, source deadline starts on slot acquisition).

| Producer | Fields | Runs |
| --- | --- | --- |
| `tests` | `worker`, `locators`, `command?`, `silent?`, `isolate?`, `workers?`, `sourceDeadlineSeconds?`, `args?`, `cases?` | Runs in [Lute workers](#lute-workers). `workers` splits across processes; `isolate` runs one process per locator (`sourceDeadlineSeconds` bounds each). Unlisted silent modules and missing/extra `cases` census entries fail. |
| `command`, `build`, `native` | `argv`, `env?`, `cwd?`, `exit?`, `report?` | Bounded process tree (no shell). `native` must declare its host in `requires`. |
| `benchmark` | `benchmark` or `collection` | Runs a [benchmark](experience.md#benchmarks) or collection in-process (exclusive by default). |

### Producer and policy fields

Producers require unique `id` and accept `why`, `after`, `tier`, `tags`, `requires`, `exclusive`, and `deadlineSeconds` (default `policy.commandDeadlineSeconds` = 300). Policy sets `concurrency` (default 1), `deadlineSeconds`, `failFast`, `deferrals`, and `reuse`.

### Run rules

- **Order & concurrency:** Producers start in declaration order after `after` dependencies pass, up to `concurrency` (`exclusive` runs alone). Dependents of non-passing producers are `blocked`.
- **Deadlines:** Process trees are killed at rounded-up whole seconds; run deadline clamps starts and marks unstarted producers `timed_out`.
- **Exit & reports:** Exit 0 passes unless `exit` maps codes to `passed`/`failed`/`deferred`/`unsupported`. Producers with `report` receive `{report}`, `{run}`, `{tier}`, `{cases}` placeholders, write `Lute.gate.writeReport(path, run, report)`, and must match run ID, `report.minimum`, `report.cases` (`report.exact` rejects extras), and exit status. Adopted cases are `<producer>:<case>`.
- **Selection:** `{ ids, tiers, tags, cases, nameContains, sources }` pulls in dependencies (unknown/empty raises; incomplete runs yield `selected`, never `release`). `outcome.scope` records `complete`, `label`, filters, `selected`, `notSelected`, `skippedByTier`, and `deselected`. Workers map `tier:<name>` tags and mark others `skipped` (`deselected:`). Missing named `cases` or zero-match filters fail.
- **Entry points:** `Gate.rerun(outcome)` narrows to failed producers/cases; `Gate.explain(outcome, id)` explains status; `Gate.list(gate)` lists producers; `Lute.gate.run` writes `outcome.json`/`latest.json` (`last(gate)` checks digest). `--file` narrows `tests` census by `<spec>::`; `Lute.gate.cli` parses CLI flags ([gate command line](running.md#gate-command-line)).
- **Acceptance:** `outcome.acceptance.verdict` is `release` (only `releasable` verdict), `deferred`, `selected`, or `failed`. Missing capabilities fail unless `policy.deferrals[id] = reason` marks them `deferred`.
- **Reuse & build binding:** `options.reuse[id] = { report, reference, validatedBy }` (allowed only for IDs in `policy.reuse`) marks `reused` with a limitation. `options.build` (`EvidenceBuild`, see [evidence provenance](api/evidence.md#evidence-provenance)) binds build digest; reused reports must match it.
- **Outcome:** `{ runId, digest, build?, scope, execution, producers, acceptance }` with bounded log tails; full logs live under `<directory>/<runId>/`.
- **Limits:** Benchmarks stop cooperatively between samples; gate digest does not bind benchmark closures; output is not streamed (use `observe`).

## Native Studio execution

`Lute.studio.run({ place, code, runner?, worker, context?, deadlineSeconds?, directory?, studioExecutable?, mcpExecutable?, players?, finalCapture?, identity?, device?, attach?, progressFile? })` runs code in a disposable Studio (use `tools/studio-worker.luau`, default deadline 90s; macOS reference, Windows supported, see [platform support](running.md#platform-support)).

1. Copies the binary/XML place into an isolated run directory.
2. Launches disposable Studio and selects it via official Studio MCP (requires installed, authenticated Studio).
3. Starts Play and executes `code` in `Server` (default) or `Client` (receives `runId`, returns `HttpService:JSONEncode(Roblox.reportChannel.envelope(runId, report))`).

- `identity = { placeId, universeId }` (`studioIdentity` on `Lute.platform.run`) sets positive safe integer IDs in Edit and verifies readback; refused with `attach`.
- `device = "hd_1080"` (`studioDevice` on `Lute.platform.run`) sets the Studio device simulator in Edit and verifies readback; refused with `attach`.
- **Capabilities & mounted runners:** Since Studio 0.745.449, MCP `execute_luau` lacks `Network` capability and cannot require unrestricted mounted modules. `Lute.platform.run` writes `VerifyRequest` + `VerifyRunner` scripts and sets a `VerifyRequest` `StringValue` in `ReplicatedStorage` before Play (10s wait). `players` runs add `VerifyDelivery` `RemoteEvent` to report `request_missing` immediately. Conformance probes narrow capabilities minus `Unassigned` without modifying consumer modules.
- **Studio input:** Single-client code receives `studioInput()` (`SendKey`, `PressKey(code, seconds)` for 0–10s timed taps, `SendTextInput`, `SendMousePosition`, `SendMouseButton`, `close`) routed through MCP `user_keyboard_input`/`user_mouse_input` (screen coords adjusted for GUI inset; authorized per call; register `close` in cleanup). Repeat/middle-button raise; touch probes use `CreateVirtualInput`. For gamepad, enable Controller Emulator and send mapped keys; close it for keyboard cases.
- `Lute.studio.host({ place, worker, codeForBatch, capabilities, ... })` implements `Core.Host` for `Core.execute`.
- **Detached execution & reconnection:** Runs start detached and store results in `ReplicatedStorage/VerifyRun<digest>_` (`StringValue` segments <=24,000 bytes with index, count, and SHA-256 digests). Verify polls until done, fetches/verifies every segment, and destroys the folder. On MCP process loss, unsent/idempotent calls (start checking receipt, poll, segment read, release) retry up to 3 times (0.25s, 0.5s backoff) with `reconnect-N` diagnostics; missing receipts fault `session_lost`.
- Poll states: `Running` (wait), `Done` (fetch segments), `Raised` (fault with error), `Gone` (`session_lost`), or deadline (`timed_out`).
- **Process cleanup:** Worker records pre-existing processes, calls `StudioTestService:EndTest` for multiplayer, and sends TERM/KILL (`taskkill` on Windows) only to owned PIDs/unique place markers; survivors appear as report limitations. External watchdog bounds the worker tree.
- `lute run tools/native-conformance.luau` (included in `--native` gate) verifies simulator/server parity, native mutation detection, client jump/landing, and wedged-engine termination.
- `basePlace` mounts modules into your own XML place ([mounting](running.md#mounting-and-custom-hosts)). Progress uses `VerifyProgress` Logger events polled into `progressFile` ([watch a run](running.md#watch-a-run)).
- `players = 1..8` runs multiplayer via `StudioTestService:ExecuteMultiplayerTestAsync` ([example](../examples/multiplayer.luau)). `finalCapture = true` (single-client only) saves the final active viewport via MCP capture.

## Attached Studio

`Lute.studio.attach({ authorize, studioId?, match?, transport?, mcpExecutable?, directory?, mode?, callSeconds?, runSeconds?, cleanupSeconds?, now? })` attaches to an open Studio via MCP, returning `session, refusal`.

- **Selection:** `studioId` and/or `match({ id, name, file })`. Missing selector, no match (`absent`), or multiple matches (`ambiguous`) refuses; never picks implicitly.
- **Authorization:** Required `authorize({ tool, argumentsJson, fields, studioId, bytes, digest }) -> { ok, reason? }` runs before any bytes leave (`digest` is SHA-256 of `bytes`). Refusals/raises send nothing.
- **Session members:** `call(tool, argumentsJson)`, `execute(datamodel, code)` (`Edit`/`Server`/`Client`), `play(start)`, `capture({ argumentsJson?, directory?, stem? })` (targets `Edit` or `Client` when mode is known), `video(start, save?)` (copies `.mp4` to `<directory>/<stem>.mp4`, status `completed`/`partial`), `console()`, `report(datamodel, code, runId, onPoll?)` (detached/segmented), and `close()`.
- **Delivery states:** `unsent` (safe to retry), `possibly_sent` (timeout/drop/cut write—never auto-retried), or `answered`. Child exit before write reopens once; exit during write/call sets `sessionLost = true` (`session_lost`).
- **Deadlines & cleanup:** `callSeconds` (60s) abandons hung calls and resets MCP; `runSeconds` (300s) bounds the session. `close()` (`cleanupSeconds` = 30s) toggles Play back to declared `mode` (`edit` default, or `play`) if changed/unknown, closes transport, and returns `{ acknowledged, restored, mode, detail? }`. Never kills Studio.
- `transport` injects `{ call(tool, argumentsJson, deadline), close() }`; `now` replaces deadline clock (requires `transport`).
- Passing `attach` to `Lute.studio.run`/`host`/`Lute.platform.run` runs in the open place (no build/copy/isolation; `players = 1..8` runs from Edit without `finalCapture`/progress; Studio >=0.745.449 cannot require mounted modules under `ReplicatedStorage` via MCP). Supports `progressFile`/`onProgress` via authorized `execute_luau` polls.

## Scenario frame budgets

Unfocused Studio can throttle to ~15 fps (~67 ms wall-clock). Gate frame budgets on measured render work per frame, report wall-clock interval separately, and mark unmeasured when render timing is unavailable.

## Checkpoint captures

`Lute.studio.checkpoints(session, { directory, poll, release, arm?, result?, reset?, context?, expected?, deadlineSeconds?, pollSeconds?, pageBytes?, clips?, observers?, viewport?, now?, wait? })` drives a pausing scenario and saves a capture at each checkpoint.

1. Runs `arm` in `Edit`, then starts Play (failed arm skips Play).
2. Polls `context` (`Client` default) every `pollSeconds` (0.5s) until `deadlineSeconds` (600s) for JSON `{ checkpoint?, held?, done?, holds?, failure?, refused? }`. `failure` faults; `refused` ends immediately (`status = "refused"`); lost session faults.
3. On each new `held = true` checkpoint, saves `<directory>/<index>-<checkpoint>.png` and runs `release(checkpoint)` (`late|<checkpoint>` marks `late = true`; failed release faults). Uncaptured named checkpoints get imageless entries.
4. On `done = true`, reads `result(offset, size)` in `pageBytes` (60,000) pages until short page.
5. Reads console once, stops Play, and runs `reset` in `Edit` (even after fault/refusal/timeout).

Returns `{ status, detail?, checkpoints, missing, result?, console?, stopped, reset, clips, observations, warnings }` (`status`: `done`, `faulted`, `refused`, `timed_out`). Failed stop/reset turns `done` into `faulted`.

### Checkpoint viewport

`viewport = { name, device, width, height, requestWidth?, requestHeight?, orientation?, scalingMode?, deviceResolution?, create?, callSeconds?, settleSeconds?, hint? }` configures the device simulator in Edit before arming (default 6s/call, 10s settle; Portrait swaps default request dims; `create` creates a custom device).
- `deviceResolution = true` keeps native device size without requesting resolution (used by `Lute.scenario.viewport.profile(name)` for phone/tablet [device profiles](api/roblox-input.md#robloxdeviceprofiles)).
- Verifies active device and camera size before arming; restores prior `scalingMode` and stops simulation after Play stops. `ActualResolution` captures at camera size up to Studio's capture limit (e.g. `tablet_portrait` 750x1080). For sealed receipts, see [recorded scenarios](scenarios.md#record-a-run).

### Checkpoint clips

`clips` records `.mp4` videos around checkpoints via `session.video`. Each entry is `{ from, to?, name?, leadSeconds?, tailSeconds? }` (defaults: `to = from`, `name = from` or `<from>-<to>`, `leadSeconds = 1`, `tailSeconds = 2`).
- Captures `from` frame, starts video, holds `leadSeconds`, releases `from`, stops `tailSeconds` after releasing `to`, and copies to `<directory>/clips/<name>.mp4`.
- One recording at a time (overlapping starts are `skipped`; duplicate `from`/`name` faults before Play). Active recordings stop before console/Play stop as `partial`.
- Outcomes list `{ name, from, to, leadSeconds, tailSeconds, status, path?, recordingId?, startedAt?, stoppedAt?, seconds?, warnings, detail? }`. Clip failures add `clip <name>:` to `warnings` without changing run `status`.

### Checkpoint observers

`observers` runs custom Luau alongside the scenario: `{ name, read, context?, install?, at? }` (case-insensitive unique names).
1. After the first readable poll, waits for all observer data models and runs each `install` once in `context` (`Client`/`Server`, default poll context) while holding the first checkpoint. Return `not_ready` or `not_ready|<reason>` to retry on subsequent polls.
2. Reads `at` observers when that checkpoint pauses (after capture, before release); reads others after `result` and before Play stops (unless session lost).
3. `read` returns non-empty text, or a `(offset, size)` paging function for >=`pageBytes` payloads. Store state in distinct client/server attributes so replication does not overwrite client monitors.

Entries in `observations` are `{ name, context, at?, status, installedAt?, readAt?, text?, detail? }` (`read`, `failed`, `skipped`). Failures never repeat installs, add `observer <name>:` to `warnings`, leave drive `status` unchanged, and fail [recorded scenarios](scenarios.md#record-a-run).

## Launched Studio session

`Lute.studio.launch({ place, device?, directory?, studioExecutable?, mcpExecutable?, launchSeconds?, callSeconds?, runSeconds?, cleanupSeconds?, authorize? })` launches disposable Studio on a place copy (`Verify-<pid>-<run>.rbxl[x]`), waits up to `launchSeconds` (180s), attaches in `edit` mode (`authorize` defaults to allow-all), optionally applies/verifies `device`, and returns `launched, problem`.

`launched` is `{ session, directory, place, name, pid, close }`. `close()` returns Studio to Edit, terminates owned Studio processes, and returns `{ session, terminated, survivors }` (idempotent; never touches pre-existing Studios).

## Studio processes

`Lute.studio.processes(list?)` returns `{ status = "ok", studios }` (sorted by `pid`) or `{ status = "error", reason }`. Each entry is `{ pid, ppid, command, executable, arguments, flags, place }` (`place` decodes `localPlaceFile:` URI if present). `list` injects a process lister for tests.

## Open Cloud execution

`Lute.openCloud.connect({ universeId, placeId, versionId, request, authorize, requestSeconds?, pollSeconds?, pollIntervalSeconds?, logPages?, logBytes?, now?, sleep? })` runs Luau execution tasks on a published place version (no Studio or Player needed). Also available via `Lute.platform.run({ host = "open-cloud", cloud = ... })`, `tools/run.luau --host open-cloud`, and `Lute.openCloud.host`.

- **Zero credentials in Verify:** Caller provides `request(call, deadline) -> exchange` (`answered`/`unsent`/`unanswered`) and `authorize(call) -> { ok, reason? }`. `call` has `purpose` (`submit`/`poll`/`logs`/`input`/`upload`/`download`), `method`, `url`, `body?`, `digest`, `universeId`, `placeId`, `versionId`, `taskPath?`. `requestSeconds` defaults to 30s.
- `session.run({ code, runId, requires?, binding? })` submits once and polls up to `pollSeconds` (330s), returning `{ status, passed, delivery, state?, handle?, report?, results?, task?, detail?, logs, diagnostics, timing, runId }`.
- `passed` requires `COMPLETE` + valid run-bound report with all cases passed. 4xx/unsent/refused are `unsent`; 5xx/408/unanswered/deadline are `possibly_sent` (never auto-retried). Local poll timeout returns `timed_out` with `handle`; `session.reconcile(handle)` resumes polling without re-submitting.
- Granular methods: `submit(input)`, `poll(handle)`, `logs(handle)`, `reconcile(handle)`. `binding = "caller"` sends `code` raw (never `passed`, exposes `results`/`task`).
- Declares `open-cloud-server`; rejects native/client/physics/rendering/audio/input/capture/judgment requirements. Proves server task execution on that version only (run ID is correlation, not authenticity). Service limits: 5 min/task, 10 incomplete tasks/place.

### Bundle host

`Lute.openCloud.bundleHost(connection, places)` tests unpublished modules via a single-root RBXM (one host per API key owner, reused across runs).

```luau
local run = Lute.openCloud.bundleHost(connection, { { placeId = placeId, versionId = "1" } })
local results = run { bundle = modelBytes, entry = "Checks", batches = { { runId = "a", payload = {} } } }
```

- Deserializes a fresh copy under `ServerScriptService`; `entry` (root or direct child `ModuleScript`) exports `(payload, runId, root) -> Core.Report`. Returns `{ outcome, attempts }` per batch in order (optional `onBatch(index, result)` callback). Only terminal/report failures fetch logs.
- Uploads once per run, rotates places (10 slots/place, 240s default task timeout, optional `timeoutSeconds <= 300`), and enforces rolling minute limits (5 inputs, 5 submits, 200 polls, 45 log reads).
- Retries 429/503 (plus 408/500/502/504 on read-only `poll`/`logs`/`download`) with 1/2/4/8/16s backoff, and replaces only terminal `INTERNAL_ERROR` up to 3 total attempts.
- Direct sessions accept `binaryInput = Lute.openCloud.uploadInput(options, bytes)` (<=100 MiB, 15 min TTL) and `enableBinaryOutput = true` (<=256 MiB downloaded into `outcome.binaryOutput`). Authorize API origin for `input`/`submit`/`poll`/`logs` and storage HTTPS origins for `upload`/`download` (omit auth headers on signed storage URLs; keep raw tasks private). See [service reference](https://create.roblox.com/docs/cloud/reference/features/luau-execution).

### Cloud checks

Use [Lute.cloudChecks](api/lute.md#lutecloudchecks) to pack and run server-compatible specs/journeys on `bundleHost` (caller owns discovery, clean-tree checks, model build, places, auth, acceptance).
- **Parity registration:** Build trial with `checks.trial("probe", spec, journey, cases, seconds, bytes)` + `checks.pack`, run two independent cloud trials on a clean revision, observe via `checks.observe(batch, report).probe`, register with `checks.register(registry, spec, journey, localReport, first, second, commit)`, and save `checks.serialize(registry)`. To refresh, `checks.audit` lists entries that `select` would silently leave local. Trial only `stale` and `unenrolled` candidates and save them with `checks.upsert`. Drop orphans with `checks.prune`, passing every `matched`, `stale` and other key to keep in `live`.
- **Admitted run:** `checks.select` → `checks.plan` → `checks.build` → `checks.dispatch(host, places, bytes, plan.batches, runId, onBatch?)` → `checks.reports(batch, report, plan.covered)`. For worker delivery of a whole spec or a journey, validate with `checks.deliver` (the unit ID is `group.id .. ":" .. spec`) and write `Lute.encode(report)`. Journey rows carry no source, so a `tests` producer that delivers one lists the spec in `silent` and its case IDs in `cases`. Keep unregistered/missing selectors local and never replace assertion failures with retries.
- **Direct run:** To skip per-edit registration, pass `checks.portable(build, paths).portable` as the filter for `checks.selectDirect(producers, checks.readTimings(text), defaults, predicate)`, then continue as for an admitted run from `checks.plan`. After each batch call `checks.recordTimings` and save `checks.serializeTimings`. An edit never makes a timing stale. A direct run does not compare the engine double with Roblox and cannot detect a case that disappeared, so keep a scheduled parity audit.

### Published task

`Lute.openCloud.runTask(options, { code, runId })` runs raw caller code (`binding = "caller"`) once on a published place version, returning `{ status, delivery, runId, state?, handle?, results, values, detail?, logs, diagnostics, timing }` (`values` JSON-decodes string results where valid). `reconcileTask(options, handle)` resumes after `timed_out`.
`Lute.openCloud.transport({ headers, fetch? })` builds `request` using `headers(call)` per call (adds `Accept`/`Content-Type`, defaults to `@std/net` `request`, never retains headers or leaks them in `detail`; see [example transport](../examples/open-cloud-transport.luau)).

## Published Player execution

Consumer publishes a test place that authorizes the joined player and runs `Roblox.playerEntry` ([running guide](running.md#published-player)).

`Lute.player.run { placeId, runId, entry?, caseIds?, logPath?, deadlineSeconds?, readReport?, reportIntervalSeconds?, backend? }` opens the Roblox deep link (default 90s):
- **macOS reference:** requires `Roblox.app` and no running Player (adopts idle `-launchToTray` Player after 5s and closes it afterward). **Windows:** unsupported ([platform support](running.md#platform-support)).
- Reads Player logs opened since launch (or `readReport`), validates framed report and run ID, optionally saves raw log to `logPath`, and stops the owned process. Missing/stale/invalid reports, early exit, ambiguous ownership, or cleanup failure cannot pass.
- `backend` injects `{ now, sleep, launch }` for other platforms ([launcher tests](../tests/player-launcher.lute.verify.luau)). Drives one authenticated client per machine; no durable screenshots.

### Player report channel

Pass `readReport(runId, deadline)` (and optional `reportIntervalSeconds`, default 0.1) to read the JSON/table `Roblox.reportChannel.envelope(runId, report)` from a caller-owned store instead of Player logs (mutually exclusive with `logPath`). Return `nil` on transient miss; raising faults the run. Run ID is correlation, not authentication.

## Report transport

`Roblox.reportChannel.envelope(runId, report)` binds run identity; `receive(envelope, runId)` validates it; `publish(runId, report, encode, emit)` emits framed `VERIFY_REPORT` lines; `collect(bytes, runId, decode)` reassembles and validates them. Rejects missing, mixed, conflicting, or duplicate reports. Matching IDs are correlation, not authentication.
