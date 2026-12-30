# Lute API

`Lute` loads modules, runs hosts, and moves reports from a Lute process.

## Reports and transport

### `Lute.encode`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).
`encode(value: unknown) -> string` — encodes a portable value as JSON; cycles and invalid JSON values raise.

### `Lute.parse`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).
`parse(encoded: string) -> unknown` — decodes plain JSON without report validation; invalid JSON raises.

### `Lute.decode`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).
`decode(encoded: string) -> Report` — parses JSON and validates the report schema; invalid JSON or schema raises.

### `Lute.decodeBatch`

Source: [src/lute/batch.luau](../../src/lute/batch.luau).
`decodeBatch(encoded: string) -> PlanBatch` — validates a worker input batch (`id`, `index`, `units`, optional deadline); invalid JSON/fields raise.

## Host adapters

Adapters take injected host operations; consumers own authorization, destinations, artifact custody, and release acceptance.
See [execution](../execution.md): [native Studio](../execution.md#native-studio-execution), [attached Studio](../execution.md#attached-studio), [published Player](../execution.md#published-player-execution), and [Open Cloud](../execution.md#open-cloud-execution).

### Capture coverage

1. Record tool calls with `context:step` and saved outputs with `context:checkpoint`.
2. Call `Evidence.expand(required)` to expand policy coverage into `{ caseId, actor, checkpoint, device, mediaType?, reviews? }` cells.
3. Drive captures from cells, seal with `Evidence.seal`, and verify completeness with `Evidence.validate`.

### `Lute.attachments`

Source: [src/lute/attachments.luau](../../src/lute/attachments.luau).
`materialize(report, options) -> (Report, { string })`; `directorySink(directory) -> Sink` — stores inline attachments and reports refusal/sink issues per attachment.

### `Lute.bounded`

Source: [src/lute/bounded.luau](../../src/lute/bounded.luau).
`run(argv, seconds, runner?, options?) -> Result`; `runWith(argv, seconds, runner, options?, settings?) -> Result`; `capabilities(settings?) -> { string }` — runs a process tree under a hard deadline; invalid bounds or unavailable tree control refuse execution, and timeouts/signals never pass.

### `Lute.chunk`

Source: [src/lute/chunk.luau](../../src/lute/chunk.luau).
`load(source, options?) -> (...unknown) -> ...Value`; `check(source, name?) -> (boolean, string?)` — compiles a chunk (`load` raises on error; `check` syntax-checks without running).

### `Lute.corpus`

Source: [src/lute/corpus.luau](../../src/lute/corpus.luau).
`discover(spec)`; `groupByRequire(files, readFile, aliasPattern)`; `groupBySingleKey(groups, keysOf)`; `capGroups(groups, atomsOf, weights, maxSeconds)`; `producerDeadline(baseSeconds, weight, factor, capSeconds)`; `workers(threadCount, override, fileCount, margin, cap)`; `selection(files, query?)`; `literal(text)`; `lockText(sections)`.
Provides discovery, require-affinity and single-key shared grouping, weight-capped chunking, producer deadline scaling, worker sizing, selection, escaping, and lock text.

### `Lute.evidence`

Source: [src/lute/evidence.luau](../../src/lute/evidence.luau).
`write(report, directory, required?) -> Result`; `finish(report, directory) -> string` — writes report/evidence (missing required evidence becomes a failure); `finish` updates the saved report and summary.

### `Lute.evidenceStore`

Source: [src/lute/evidence-store.luau](../../src/lute/evidence-store.luau).
`localDirectory(directory) -> EvidenceSink`; `readFile(reference) -> (string?, string?)`; `sha256(bytes) -> string`; `seal(report, options) -> Sealed`; `validate(report, options) -> Result`; `DEFAULT_DIRECTORY: string` — filesystem bindings for portable `Evidence` operations.

### `Lute.fixture`

Source: [src/lute/fixture.luau](../../src/lute/fixture.luau).
`load(source?) -> Snapshot`; `bridge(snapshot?, options?) -> Bridge` — loads reflection snapshots and builds fixture bridges (`host` and `files` expose frozen filesystem/compilation helpers).

`bridge` also accepts `content` providers:
- `content.assetVersion(versionId)` returns a live archivable `Model` template (or `nil`) for `InsertService:LoadAssetVersion` (clones and parents to `InsertService`; missing/invalid raises).
- `content.terrainMaterialColor(material)` supplies `Color3` for unset terrain materials (`Terrain:SetMaterialColor` overrides per-terrain; Air/Water/unset without provider raise).

Additional simulated services:
- **LogService:** `placeEngine().record` keeps diagnostics and 512 newest `LogService` entries; `ClearOutput` clears history only; output inside `MessageOut` handlers is not re-logged.
- **Audio:** `Sound` `Play`/`Pause`/`Resume`/`Stop` advance `TimePosition` on virtual time (positive `TimeLength` completes/loops). `AudioPlayer` `Play`/`Stop` and `AudioTextToSpeech` `Play` (when `IsLoaded`)/`Pause` update `IsPlaying` without advancing `TimePosition` or synthesizing media; scheduled timestamps raise.
- **TweenService:** `Create(instance, tweenInfo, goals)` transitions `Begin`/`Delayed`/`Playing`/`Paused`/`Cancelled`/`Completed` (advances after `PreRender` on client, `Heartbeat` on server; writes goals once within 1e-6s of completion, no intermediate values; `RepeatCount ~= 0` or `Reverses` raise).
- **TextChatService:** `OnIncomingMessage` is write-only callback storage (inspectable via `propertyOf`).
- **Text metrics:** Uncaptured faces/weights raise `unsupported_text_metrics` (except captured missing `DoesNotExist.json`: service raises `Temp read failed.`, GUI falls back to SourceSansPro). Override with `ui.measureBounds`, `ui.truncateBounds`, `ui.measureText` (`Gui = true` on GUI calls; `measureBounds` may return `{ whole, ink }`), or [record native facts](../running.md#record-native-facts). See [text layout](roblox-fakes.md#text-layout).

### `Lute.frames`

Source: [src/lute/frames.luau](../../src/lute/frames.luau).
`read(path, decoder, options?) -> { PixelFrame }`; `raw(options) -> FrameDecoder`

Decodes still/clip frames via an external command (`Verify` ships no decoder). `FrameOptions` is `{ fps?, from?, seconds?, crop?, width?, height? }` (with `seconds`, frame count may differ from `fps * seconds` by at most 1). `RawFrameOptions` is `{ argv(request, output), channels (3|4), seconds? (default 60) }`. Missing/empty files, bad dimensions/crops, frame count/size mismatches, or command failures raise.

### `Lute.gate`

Source: [src/lute/gate.luau](../../src/lute/gate.luau).
`run(gate, options?) -> Outcome`; `last(gate, options?) -> (Outcome?, string?)`; `writeReport(path, runId, report) -> ()`; `cli(draft, args, options?) -> number`; `create(runtime) -> Gate`; `DEFAULT_DIRECTORY: string` — executes declarative gates (`cli` returns 0 pass, 1 fail, 2 bad flags).

### `Lute.host`

Source: [src/lute/host.luau](../../src/lute/host.luau).
`host(options, runtime?) -> Host` — starts one bounded worker process per batch; launch/delivery/termination errors become batch outcomes.

### `Lute.loader`

Source: [src/lute/loader.luau](../../src/lute/loader.luau).
`new(options?) -> Loader` — cached module loader with `require(path)` and `reference(path)`; missing modules, unknown aliases, and cycles raise with module path.

### `Lute.memory`

Source: [src/lute/memory.luau](../../src/lute/memory.luau).
`create(host) -> Memory`; `settle(options?) -> Reading`; `measure<T>(spec, options?) -> Result`; `METHOD: string` — bounded Luau heap observations using GC witnesses; invalid bounds or incomplete collection raise, teardown always runs.

### `Lute.model`

Source: [src/lute/model.luau](../../src/lute/model.luau).
`read(text) -> { ModelInstance }`; `descendants(roots) -> { ModelInstance }`; `find(roots, path) -> ModelInstance?` — parses XML Roblox models (`roblox` root required; binary/invalid XML raises; missing path returns `nil`).

### `Lute.multiRunner`

Source: [src/lute/multi-runner.luau](../../src/lute/multi-runner.luau).
`define(scenarios) -> Registry`; `select(registry, id, host?) -> (MultiScenario?, string?)`; `run(options) -> MultiRunOutcome`; `CONTRACT: string`

Runs one registered multi-client case through [`Lute.platform`](#luteplatform) and always leaves a receipt.
- `MultiScenario` is `{ id, entry, hosts ("studio"|"simulator"), actors, steps?, caseId? (id), selectCase?, clientEntry?, serverEntry?, players?, deadlineSeconds }`. `select` returns `scenario_unknown` or `host_unsupported` as its reason.
- `MultiRunOptions` is `{ scenario, host?, root, runId, revision, frameworkDirectory?, basePlace?, verbatim?, roots?, platform? }`. Studio alone receives the client and server entries, `players`, `verbatim` and the place that `basePlace()` builds.
- `run` reserves `root/runId` and writes `receipt.json` before the launch. The outcome passes only when the report holds exactly the case, it passed, and every actor recorded an observation. Otherwise `stage` and `reason` name the first refusal.

### `Lute.cloudChecks`

Source: [cloud-checks](../../src/lute/cloud-checks.luau), [planner](../../src/lute/cloud-plan.luau), [builder](../../src/lute/cloud-bundle.luau). See [cloud checks](../execution.md#cloud-checks) and [bundle host](../execution.md#bundle-host). Types use the `Cloud` prefix on `Lute`.

| Operation | Contract |
| --- | --- |
| `trial(id, spec, journey?, cases?, seconds, bytes)` | Builds a `CloudGroup` with source digest and initial estimates for trial runs. |
| `observe(batch, report)` | Maps group ID → `CloudObservation`; validates executor, commit, run, runner, prefixes, timings. |
| `register(registry, spec, journey?, localReport, first, second, commit)` / `upsert(...)` | `register` adds an entry to `CloudRegistry` after passing local + two matching cloud trials (distinct run IDs); rejects drift/duplicates/empty. `upsert` applies the same validation but replaces an existing entry; a refusal leaves the old entry unchanged. |
| `audit(registry, producers, journeys)` / `prune(registry, live)` | `audit` returns `CloudAudit`: `matched` (same groups as `select`), `stale` and `unenrolled` `CloudCandidate`s (`id`, `paths`, `journey?`, `cases?`, current `source`, `previous` proof when stale), and sorted `orphaned` keys with no eligible producer or journey. Pass complete lists; an omitted item appears orphaned, and a listed file that is missing raises. `prune` removes in place each key not `true` in `live` (`{ [journey or spec path]: boolean }`); returns the sorted removed keys. |
| `serialize(registry)` / `read(text)` | Sorted TSV (`path`, source digest, case digest, max seconds, max bytes); duplicates/malformed rows raise. |
| `source(spec, journey?)` / `signature(report, verdicts)` | Hashes file bytes or sorted source/case IDs (plus status if `verdicts`). |
| `select(registry, producers, journeys)` | Selects eligible single-locator Gate producers and `CloudJourney` records with matching digests (fixture-dependent/silent/filtered/requiring stay local). |
| `balance(groups, localSecondsByPath, slots, limits, secondsPerSlot)` | Selects cloud subset when local execution saves a start window. |
| `pack(groups, commit, limits)` / `plan(groups, commit, limits)` | Packs `CloudBatch`es or builds `CloudPlan` (`paths`, `batches`, `covered` journeys). Invalid budgets/duplicates/oversized raise. |
| `build(paths, directory, options)` | Writes entry, module tree, and binary model in a fresh private absolute directory; returns model path. |
| `resolve(options, file, target)` / `factory(source)` / `archive(bytes)` / `document(path, bytes)` | Resolves imports, binds module factories, chunks large binaries, or builds a project document node (`.rbxm`/`.bin` bytes are base64 with a `Base64` attribute and decode byte-exact in the cloud entry); escaping/unresolved imports raise. |
| `dispatch(host, places, bundleBytes, batches, runId, receive?, options?)` | Runs one `bundleHost` call with optional `receive(index, result)` and `{ timeoutSeconds? }` (default 240, max 300); mismatched run IDs/foreign reports raise. |
| `reports(batch, report, covered?)` / `partitionReports(...)` | `reports` extracts validated per-group reports (preserves failures; covered journeys require passing owner and exact IDs). `partitionReports` validates each group independently, returning `{ valid, invalid }` (`CloudPartition`) so valid groups survive single-group drift or missing metadata while batch-level errors still raise. Direct groups are checked by structure, not by digest. |
| `deliver(workerBatch, group, report, commit)` | Validates a whole-spec or journey report for one `Core.PlanBatch` unit (`group.id .. ":" .. locator`); wrong commit, case digest or journey `cases` (IDs and order) raise. A direct group needs the same structure as in `partitionReports`. Failed cases are preserved. |
| `portable(build, paths)` | Sorts specs into `CloudPortability`: `portable` in input order, and `hostOnly[path]` with the import, read or path error that `build` would raise. Follows literal imports and `extra`; it runs nothing, so it cannot find a runtime-only host dependency. |
| `direct(id, spec, seconds, bytes)` / `selectDirect(producers, timings, defaults, predicate?)` | Builds one whole-spec group without digests, or one for each eligible Gate producer whose spec passes `predicate`, measured by `timings[spec]` or `defaults`. Invalid measurements raise. Its report must hold at least one case, each from that spec, prefixed `spec::` and unique; journeys and `cases` are refused. |
| `readTimings(text)` / `serializeTimings(timings)` / `recordTimings(timings, batch, report)` | `CloudTimings` as sorted TSV (`path`, seconds rounded up to 1 ms, bytes); empty text is an empty cache and malformed or duplicate rows raise. `recordTimings` updates each valid whole-spec group, including failed ones, and returns the count. |

- `CloudLimits`: positive `seconds`, `bytes`, `fixtures` per task; optional `overhead`, `singleSeconds`, `parallel`, `serialSeconds`, `starts`, `windowSeconds`, `windows`.
- `CloudBuild`: `src`, `aliases`, `surfaces` (`Test`, `Fixture`, plus built-in `Task`/`Json`/`Table`), `model(tree, output)`, optional `maxBytes`, `moduleBytes`, `seed`, `sliceSeconds`, `imports`/`resolve`/`extra`/`dynamicPrefix`, `reflection`, `adapters`, and `project(registry, services)` (`CloudProject` enabling `Files`/`Path`/`Compiler` with in-memory group-scoped writes and optional `dataModules`). Trusted code only—no security sandbox.

### `Lute.openCloud`

Source: [src/lute/open-cloud.luau](../../src/lute/open-cloud.luau).
`connect(options) -> OpenCloudSession`; `host(options) -> Host`; `transport(options) -> Transport`; `runTask(options, input) -> OpenCloudTaskOutcome`; `reconcileTask(options, handle) -> OpenCloudTaskOutcome`; `uploadInput(options, bytes) -> string`; `bundleHost(connection, places) -> (OpenCloudBundleInput) -> { OpenCloudBatchResult }`; `describe(outcome) -> string`; `refusedCapabilities(required?) -> { string }`; `UNSUPPORTED: { string }`

Authorized Open Cloud execution ([bundle host](../execution.md#bundle-host), [published task](../execution.md#published-task)). Invalid config raises; refusals, ambiguous submits, and timeouts stay distinct outcomes (reconcile before resubmitting).

### `Lute.place`

Source: [src/lute/place.luau](../../src/lute/place.luau).
`bundle(options) -> string`; `build(options) -> ()`; `moduleExpression(path, rootName?) -> string` — XML module bundling, fixture building, and require expressions; unresolved/dynamic/external imports or conflicting names raise.

### `Lute.platform`

Source: [src/lute/platform.luau](../../src/lute/platform.luau).
`run(options) -> { report, directory, reportPath }` — runs an entry on a chosen host; invalid options raise, host/evidence/attachment errors become failed/unsupported results.

### `Lute.player`

Source: [src/lute/player.luau](../../src/lute/player.luau).
`run(options) -> BatchOutcome`; `url(placeId, runId, selection?) -> string`; `supported() -> (boolean, string?)` — bounded Player runner (supports `options.readReport` for caller [report channels](../execution.md#player-report-channel)).

### `Lute.studio`

Source: [src/lute/studio.luau](../../src/lute/studio.luau).
`run(options) -> BatchOutcome`; `worker(path) -> ()`; `host(options) -> Host`; `attach(options) -> (Session?, Refusal?)`; `checkpoints(session, options) -> CheckpointOutcome`; `launch(options) -> (Launched?, string?)`; `processes(list?) -> StudioProcessInventory`. Handles Studio execution, attachment (requires `authorize`), checkpoint driving (`pollSeconds` defaults to `0.15`), disposable sessions, and process listing.

### `Lute.worker`

Source: [src/lute/worker.luau](../../src/lute/worker.luau).
`worker(operations, options?) -> ()` — reads a batch, loads registrar modules, and writes the wire report.

### `Lute.selfRegisteringWorker`

Source: [src/lute/worker.luau](../../src/lute/worker.luau).
`selfRegisteringWorker(operations, options?) -> ()` — runs modules that self-register cases against a private harness.

### `Lute.sha256`

Source: [src/lute/hash.luau](../../src/lute/hash.luau).
`sha256(bytes: string) -> string` — lowercase hex SHA-256 digest (grants no authenticity).

### `Lute.typePolicy`

Source: [src/lute/type-policy.luau](../../src/lute/type-policy.luau).
`explicitAny(source) -> { number }`; `casts(source) -> { number }`; `nonStrict(source) -> { number }` — source offsets for explicit `any`, casts, or missing/weakened `--!strict` (malformed syntax fails closed). `inspect(source) -> { explicitAny, casts, nonStrict }` returns all three from one parse.

## Scenarios

### `Lute.clipStitcher`

Source: [src/lute/clip-stitcher.luau](../../src/lute/clip-stitcher.luau).
`takes(clips) -> { StitchTake }`; `window(probe, options?) -> (from, to)`; `plan(take, options) -> (StitchPlan, { string })`; `prober(encoder) -> (path) -> (StitchProbe?, string?)`; `arguments(plan, output, encoder) -> { string }`; `stitch(plan, output, encoder) -> ()`

Joins the segments of a take that was longer than one recording. Segments run between checkpoints named `<take>_<NN>_from` and `<take>_<NN>_to`.
- `window` trims still frames from both ends, or keeps `activeSeconds` after the first motion.
- `plan` takes `{ probe, active?, minimumSeconds?, maximumSegmentSeconds?, stillStep? }`. Problems name missing or incomplete segments, unreadable clips, mixed sizes and short takes. Join only a plan without problems.
- Each part records its `seam` in the joined clip and the `pause` that the recorder left out. A stitched clip is not one continuous recording, so say so in the review.
- `StitchEncoder` is `{ command, framesPerSecond? (30), video?, audio?, seconds? }`. `command` must accept FFmpeg arguments. Verify ships no encoder. `stitch` raises on an existing output, a failure or an empty result.

### `Lute.designCompare`

Source: [src/lute/design-compare.luau](../../src/lute/design-compare.luau).
`plan(manifest, options) -> DesignSheetPlan`; `run(plan, runner?) -> DesignSheetOutcome`; `SCHEMA`

Builds one comparison image for each entry of an [`Evidence.design`](evidence.md#evidencedesign) manifest that has a target.
- `DesignCompareOptions` is `{ command, directory, height? (1080), cellWidth? (320), cellHeight? (180), frames? (8) }`. `command` must accept FFmpeg arguments. Verify ships no encoder.
- A still puts actual on the left and target on the right. A clip samples both files at the same times over the actual duration, with actual in the top row and target below. A strip cannot prove motion or sound.
- `skipped` names entries with a target that cannot be compared, such as a clip without a duration. Entries without a target get no sheet.
- `run` calls `runner(sheet) -> (ok, detail?)`. The default runner creates the directory, never overwrites a sheet and allows 120 seconds. `ok` needs at least one sheet, no failure and nothing skipped.

### `Lute.scenario`

Source: [src/lute/studio-scenario.luau](../../src/lute/studio-scenario.luau).
`run<T>(attach, place, prepare) -> (StudioCheckpointOutcome, Cleanup, T, string)`; `record(options) -> ScenarioReceipt`; `batch(options) -> ScenarioBatch`; `sweep(options) -> ScenarioSweep`; `checkLock(lock?) -> ()`; `readRun(path) -> ScenarioRun`; `checkReady(inputs, contract) -> ScenarioReadyResult`; `explainReady(result) -> string`; `matches(place, id?, name?) -> boolean`; `missingImages(expected, checkpoints) -> { string }`; `sources(names, runId, fields, refusalSource?) -> { poll, release, result }`; `viewport: { source, check, scaling, scalingMode, reset, marker, profile, PROFILES }`

- **`run`:** Attaches to Studio matching `ScenarioPlace` (`{ placeId, localFile }`; local places match `placeId == 0` and exact file name), runs `prepare(session)` → `(checkpointOptions, data)`, drives checkpoints, cleans up, and returns `(outcome, cleanup, data, studioId)`.
- **`record`:** Takes `{ attach, place, root, runId, scenarioId, prepare, judge, lock?, actor?, device?, case?, checks?, requiredImages?, requireClips? }`. `prepare(session, directory)` returns checkpoint options and build metadata; `judge(outcome, directory)` returns `{ ok?, fields?, markdown?, measurements?, rows? }` (see [declare the checks](../scenarios.md#declare-the-checks), [`Scenario.metrics`](scenario.md#scenariometrics), [`Scenario.checks`](scenario.md#scenariochecks)). Writes `run.json` (matching [`RunRecord`](scenario.md#scenariorunrecord)) and seals artifacts. Failed drive/judge/cleanup/seal returns `ok = false`; pre-run errors from the lock check onward write [the reason](../scenarios.md#a-run-that-did-not-finish) to `run.json` before raising.
- **`batch`:** Takes `ScenarioBatchOptions` with `{ attach, place, root, install, scenarios, viewport?, lock?, arm?, reset?, reconnect? }`. Each `ScenarioBatchItem` supplies `{ runId, scenarioId, prepare, start, reset, judge, actor?, case?, requiredImages?, requireClips?, checks? }`. Returns `{ ok, entries }` in input order with `{ runId, scenarioId, ok, receipt?, detail? }` per item. See [shared Play](../scenarios.md#share-play-across-scenarios).
- **`sweep`:** Takes `{ attach, place, root, scenarioId, viewports, axes?, runId, prepare, judge, checks?, lock?, actor?, requiredImages?, requireClips?, stopAfterFailure? }`. Records one sealed run per `(viewport, axis values)` case, returning `{ ok, entries, failed, skipped }`. Validates all viewports, axes, run IDs, and check declarations before attaching.
- **`readRun`:** Reads `{ path, runId?, scenarioId?, commit?, tree?, viewport?, case, checkpoints, recordings, missingImages, unobserved, evidence?, run }` from `run.json` and raises if `Scenario.runRecord.refusal` rejects it.
- **`checkReady` / `explainReady`:** Validates saved `run.json` paths or `ScenarioRun` records against a `ScenarioReadyContract` before visual review. Checks revision (`expectedCommit`, `expectedTree`), `expectedScenarioId`, `requiredViewports`, real PNG/JPEG `viewportSizes`, `requiredCheckpoints`, `requiredClips` (`minClipSeconds`), `requiredChecks`, `Scenario.metrics` `limits`, and `requireEvidence`. Returns sorted `ScenarioReadyFinding` records formatted by `explainReady`.
- **`sources`:** Generates Luau `poll`, `release(checkpoint)` (`released|<name>` / `late|<name>`, raises `checkpoint_run_mismatch`/`checkpoint_moved`), and `result(offset, size)` (`scenario_result_missing`) from `ReadbackNames` (`{ folder, run, results, done }`) and `CheckpointFields`. Accepts frozen tables (annotate strict types before `table.freeze`).
- **`viewport`:** `source`, `check`, `scaling`, `scalingMode`, `reset`, `marker` drive [checkpoint viewport](../execution.md#checkpoint-viewport); `profile(name)` builds a viewport from [device profiles](roblox-input.md#robloxdeviceprofiles) (`PROFILES` lists names; all use `ActualResolution`).
