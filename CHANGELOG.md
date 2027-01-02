# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

## 0.35.1

- Made the environment metatable registry (`registeredMeta`) weak-keyed so discarded Roblox test environments are garbage-collected instead of retained for the life of the process (508 KiB → 1 KiB retained per `bootPlace`).
- Replaced the global child-name index epoch with per-parent invalidation at child-list mutation and rename points, preventing cross-tree rescans (28×–75× faster on 1,024-child parents), stale lookups during `DescendantRemoving` callbacks, and removed-child retention below the 16-child threshold. Public APIs are unchanged.

## 0.35.0

- Added cloud-direct routing to `Lute.cloudChecks`: `portable` sorts specs by their static imports, `direct` and `selectDirect` build whole-spec groups without a parity registry, and `readTimings`, `serializeTimings` and `recordTimings` keep a timing cache that edits never make stale. New types: `Lute.CloudTiming`, `Lute.CloudTimings` and `Lute.CloudPortability`.
- `partitionReports`, `reports` and `deliver` check a group with an empty case digest by structure: a whole spec with at least one case, each from that spec, correctly prefixed and unique. Groups with a digest keep the exact check.
- Merged repeated type declarations and test fixtures; public type shapes are unchanged. New shared types: `Core.CaseSettings`, `Gate.RunSettings` and `Evidence.Terms`.

## 0.34.0

- Added `Lute.cloudChecks.audit`, which sorts a cloud registry into `matched`, `stale`, `unenrolled` and `orphaned`, so an edited spec no longer falls back to local runs unnoticed.
- Added `Lute.cloudChecks.upsert`, which replaces a stale entry after the same two-run parity validation as `register`, and `Lute.cloudChecks.prune`, which removes entries that are no longer live. `register` still refuses duplicates. New types: `Lute.CloudAudit` and `Lute.CloudCandidate`.

## 0.33.0

- Faster and lighter simulated UI layout, font loading, text measurement, spatial queries, `Checks.noAny` and `Checks.comments`, with unchanged results. Added `manualFrames` frame-by-frame layout snapshots, `Lute.typePolicy.inspect` and environment `storedOf`, `authoredOf` and `listenersOf`.
- Split `docs/api/core.md` and `docs/api/roblox-fakes.md` into topic pages (0 bloat ratchets repo-wide); old anchors remain.

## 0.32.1

- Annotated `positions` in `src/evidence/design-audits.luau` so consumers pinned to `luau-lsp 1.70.1` analyze `src/` with zero type errors. Public APIs and runtime behavior are unchanged.

## 0.32.0

- Added `Checks.bloat.auditCached` and `Checks.bloat.fingerprint` for cached per-file bloat audits, plus explicit HTML anchor resolution (`<a id/name>`, `id=`) in `Checks.markdownDestination`.
- Eliminated all 25 source `.luau` ratchets (0 `.luau` ratchets repo-wide) and consolidated shared test fixtures across `tests/` (-2,898 net lines post-#73, -6,069 since `0.31.0`) with zero public API loss.

## 0.31.0

- Added `Lute.cloudChecks.partitionReports` to validate multi-group cloud batch reports per group without discarding valid groups when one group drifts or misses metadata, keeping `Lute.cloudChecks.reports` strict.
- Added optional `settleEarly` to `Roblox.bootPlace` config to stop stepping once warmup and consecutive quiescent frames pass with no pending tasks, timers, render steps, or frame-event listeners.
- Lowered default `pollSeconds` in `Lute.studio.checkpoints` from `0.5` to `0.15` while keeping explicit overrides.
- Added optional `bandExempt` on `Evidence.prejudge` policy to exempt matching frame paths from `flat-frame` checks while preserving readability, size, receipt, count, and clip enforcement.
- Added canary sibling pruning (`Step.group`, `Deps.pruneGroup`) to `AgentEval.sweep` and `AgentEval.ledger.cachedVerify` to memoize passing `Evidence` keyed by run, commit, report SHA-256, and caller media digest.

## 0.30.0

- Added `auditScene3D`, `auditMotion`, `auditAudio` and `auditReadability` to `Evidence.design`. They check geometry and render budgets, animation, sound and luminance on plain Luau tables.
- `Evidence.design.buildPacket` accepts `scene3d`, `motion`, `audio` and `readability` on an artifact and adds their results to the same `verify.design-packet.v1` manifest and brief. Artifacts without these fields give the same output as before.

## 0.29.0

- Added `Evidence.design`, which audits captured 2D layouts and binds still, clip and audio captures to their design targets in one JSON manifest and Markdown brief.
- Added `Lute.designCompare`, which plans and renders side-by-side sheets for stills and time-aligned strips for clips through a caller encoder.

## 0.28.0

- Added `Lute.scenario.batch`, which runs multiple same-view Roblox Studio scenarios inside a single Play session with run-scoped harness cleanup, camera restoration, automatic recovery on drive or reset failures, and independent compliant receipts per scenario. All existing single-scenario APIs and receipt formats remain unchanged.

## 0.27.1

- Fixed three type errors that luau-lsp 1.70.1 reported in the library source under the new solver, so a consumer pinned to that version now analyzes `src` with no errors. No public path, signature or result changes.

## 0.27.0

- Added `Checks.bloat` and `Checks.bloatCli`, which refuse oversized files, growing legacy files and directory trees, dumped table literals and dated entries in timeless documents, all from one policy file.
- Added the `bloat` check and its `tools/bloat.policy` to the repository gate.

## 0.26.1

- Reduced repeated code with no change to a public path, signature, result or behavior. Specifications that boot a simulated client now share one test helper, and the generated device facts hold one compact row per device orientation.

## 0.26.0

- Added `AgentEval.sweep` (resumable acceptance-row captures), `AgentEval.blindPacket` (coded lineups, a separate key and quorum grading) and `AgentEval.ledger` (judge records compiled into row standings, a dashboard and a ledger diff).
- Added `Evidence.rowPins` (acceptance rows must cite proof that exists) and `Evidence.prejudge` (a gate over views, flat frames, clip cuts, build commits and declared counts before a judge sees a capture).
- Added `Codec.frameLuminance`, `Codec.pixelMetrics` (value band, tonal signature, patch and text contrast, lit to shadow ratio, silhouette fit and flashes) and `Codec.audioAlignment`.
- Added `Lute.clipStitcher` (joins segmented takes through a caller encoder) and `Lute.multiRunner` (registered multi-client cases with a receipt for every outcome).
- Added `Roblox.groundSampler` for ground height, slope and area surveys in a booted place.
- Added `Checks.harnessBoundary`, which reports modules that a build ships only for its test harness.
- Added `Scenario.hudMeasure`, `Scenario.cameraClearance`, `Scenario.frameTrace`, `Scenario.footingContact`, `Scenario.rosterAudit`, `Scenario.screenDriver` and `Scenario.worldStage`.

## 0.25.5

- `Lute.cloudChecks.deliver` now accepts journey groups as well as whole specs. It binds the worker unit, commit and registered case digest, and requires the report to hold exactly the journey's selected cases in order.

## 0.25.4

- Updated `Lute.openCloud.bundleHost` to retry transient HTTP `408`/`500`/`502`/`504` responses on idempotent `poll`, `logs`, and `download` calls (keeping non-idempotent `submit` strictly retrying `429`/`503`) so transient Open Cloud poll errors no longer drop healthy running batches.
- Added optional `timeoutSeconds` (default `240`, up to `300`) to `OpenCloudBundleInput` and `Lute.cloudChecks.dispatch` options.

## 0.25.3

- Added `Lute.corpus.groupBySingleKey`, `Lute.corpus.capGroups`, and `Lute.corpus.producerDeadline` to group specs by single shared fixture keys without transitive cross-fixture chaining, bin-pack heavy shared groups into balanced parallel chunks while preserving require-linked atoms, and scale producer deadlines for legitimately heavy specs within strict floor/cap bounds.

## 0.25.2

- Completed the simulated `DateTime` surface with `ToLocalTime`, `FormatLocalTime`, `fromUniversalTime`, and `fromLocalTime` so adopters calling local-time or component constructors on simulated `DateTime` values succeed deterministically.

## 0.25.1

- Added the simulated `DateTime` datatype (`DateTime.now`, `fromUnixTimestamp`, `fromUnixTimestampMillis`, `fromIsoDate`, `UnixTimestamp`, `UnixTimestampMillis`, `ToIsoDate`, `ToUniversalTime`, `FormatUniversalTime`, and ordering/equality) and exposed `DateTime` in headless Roblox place runtimes backed by the runtime clock.
- Updated `Lute.studioProcesses` to extract `placeId`, `universeId`, and `task` from macOS `-protocolString roblox-studio:...` command lines while preserving explicit CLI flag precedence.
- Added regression coverage for `Attachment` world coordinates (`WorldPosition`, `WorldCFrame`) when parented to `Workspace.Terrain`.

## 0.25.0

- Added `Codec.image.jpegSize` and `Codec.image.size` (PNG and JPEG header dimensions) and wired `Lute.frames.read` to infer JPEG dimensions automatically.
- Enriched `Lute.scenario.readRun` (`ScenarioRun`) with `runId`, `commit`, `tree`, `checkpoints`, `recordings`, `missingImages`, `unobserved`, and `evidence` while preserving full compatibility.
- Added pre-judge scenario readiness checks (`Lute.scenario.checkReady`, `Lute.scenario.explainReady`) to validate saved `run.json` receipts against revision, viewport coverage, actual PNG/JPEG image sizes on disk, motion clips, declared checks, `Scenario.metrics` limits, and evidence presence before visual review.

## 0.24.0

- The [player-visible review contract](docs/api/evidence.md#player-visible-review) covers target renders, sequential clip review and model replacement. Consumers can apply it with existing evidence policies.

## 0.23.0

- Cloud bundles now base64-encode `.bin` project documents (such as `fixtures/text/metrics.bin`) as well as `.rbxm`, and mark encoded documents with a `Base64` attribute so the cloud entry restores identical bytes; `Lute.cloudChecks.document` exposes the encoder.
- Simulated `Vector2`, `Vector3`, `Color3`, `UDim` and `CFrame` values keep genuine `userdata` but index their fields through a direct table, so component reads skip two Luau calls (named fields cost `Vector3`/`Color3` +80 B per value); `CFrame` and `Vector*int16` drop four and one per-value weak side tables (CFrame heap −12%).
- Spatial queries run separating-axis tests and orthonormal checks on f32-rounded numbers instead of temporary `Vector3` values, with bit-identical results (the spatial index spec runs 3.8× faster).
- `FindFirstChild`, `WaitForChild` and child member reads use an epoch-checked name index for parents with at least 16 children (`FindFirstChild` over 3,000 children is 130× faster).
- Reflection property validation checks numeric, boolean and string types before it resolves a type name and caches `Enum.` prefixes; signal connections share one dispatcher; property announcements cache `prop:` keys.
- Shared one generic `Names.lens` cast across datatypes, the engine adapter, signals and instance minting.
- Fixed `src/scenario/frame-timing.luau` typechecking under `luau-lsp@1.70.1`.

## 0.22.3

- Replaced `string:format` with string interpolation in `src/lute/studio-scenario.luau` for clean `luau-lsp@1.70.1`
  typechecking.

## 0.22.2

- Restored genuine `userdata` (`newproxy(true)`) representation for simulated Roblox datatypes in `datatypes/names.luau`
  while keeping compact array storage and lazy `UDim` sub-objects, ensuring `type(v) == "userdata"` everywhere outside
  `place-runtime`.
- Fixed `environment.luau` `move()` to preserve `parentOrder` in `ancestryOrders` when reparenting under a descendant of
  the previous parent.

## 0.22.1

- Made `environment` layout invalidation (`stampDown`) O(depth) via `downStamp` instead of O(subtree), eliminating
  redundant full-tree walks on StyleSheet/attribute/tag mutations and accelerating `move` on fresh mounts.
- Narrowed optional table/string/callback types across `execution`, `environment`, `multiplayer-replication`,
  `multiplayer-remotes`, `progress-channel`, `gate-outcome`, `studio-scenario`, `temporary-directory`, and `provenance`
  for clean strict typechecking under both `luau-lsp` 1.70.1 and 1.71.0.

## 0.22.0

- Simulated Roblox datatypes now share immutable metatables and compact array storage (12–14× lower heap footprint and
  3–5× faster construction/math) while keeping `place-runtime` `type()` as `"userdata"` and protected metatables.
- Simulated `Instance` state allocates property overrides, children, attributes, tags, signals, and doubles lazily with
  bit-packed hot signal fire counts and inline parent order/layout stamps (~2.8× lower instance heap).
- Text metrics archive now uses compact `VTM1` binary + delta-i8 encoding (`metrics.bin`, 726 KB vs 1.9 MB) with lazy
  per-face vector decoding (~4.5× faster preload and measurement).
- Eliminated O(N²) scans and hot-loop allocations across UI layout/audit/style, input host, multiplayer replication,
  spatial queries, core runner, gate scheduler, benchmark harness, agent-eval judges, checks, and scenarios.
- Compressed documentation (-56% lines, -54% bytes) and consolidated duplicated helpers and table-driven specs without
  changing public contracts.

## 0.21.1

- A layout pass writes every size and position [before the first signal fires](docs/api/roblox-fakes.md). Before, a
  handler could read the new size of a parent with the old size of its child. If it wrote a size from both, the layout
  could change on every pass and never end.
- A layout that a handler changes on every pass stops after 64 passes and goes on in the next frame.

## 0.21.0

- A command that a signal killed no longer counts as passed. From 0.1.0 to 0.20.0, `Lute.bounded` and the gate read exit
  code 0 on macOS and Linux when their watchdog was killed, so a gate could pass although a command never finished. Such
  a command now fails with [exit code 128 plus the signal](docs/execution.md#limits), and the report of a killed worker
  is refused. Rerun a gate whose machine killed processes, for example for lack of memory.
- The workers of a killed gate end [within seconds](docs/execution.md#limits), not at their time limit or never.

Scenarios and receipts:

- `Scenario.checks` [declares what a run must prove](docs/scenarios.md#declare-the-checks): metric limits and names that
  host code reports. A declared check that nothing reported fails.
- [`Scenario.metrics`](docs/api/scenario.md#scenariometrics) also limits a value from below and by its number of
  samples. A limit fails an empty series and names every part that it breaks.
- A receipt fails for [every checkpoint without a frame](docs/scenarios.md#record-a-run), and for a hold that ended
  before its release or between two polls. It lists every reason in `detail` and every check row in `checks`.
- A run that stops early [leaves a receipt](docs/scenarios.md#a-run-that-did-not-finish) with the reason and the step.
  [`Scenario.runRecord.refusal`](docs/api/scenario.md#scenariorunrecord) says why a receipt is no evidence, and
  `Lute.scenario.readRun` reads a saved one.
- [Observers](docs/execution.md#checkpoint-observers) run Luau on the client or the server. The receipt seals the text.
- `Lute.scenario.sweep` takes [`axes`](docs/scenarios.md#sweep-viewports-and-other-axes), such as an hour or a
  character, and records every combination with the viewports.
- [`Scenario.checkpoints`](docs/api/scenario.md#scenariocheckpoints) calls `onHold` before a driver can capture the
  scene. `activeNow()` is a clock that stands still during holds.
- [`Scenario.pathWalk`](docs/api/scenario.md#scenariopathwalk) walks a path that you compute, also to a moving target.
  [`Scenario.control`](docs/api/scenario.md#scenariocontrol) presses a control only where a player could.
- [`Scenario.readback.instances`](docs/api/scenario.md#scenarioreadback) publishes a result without functions of your
  own. [`Lute.frames`](docs/api/lute.md#luteframes) reads saved stills and clips as pixels.
- The [scenario types](docs/api/lute.md#lutescenario) fit strict place code, with frozen tables and a real `Folder`.

Studio devices:

- A [device profile](docs/api/roblox-fakes.md#robloxdeviceprofiles) has the true size of its device on both hosts, and a
  frame no longer depends on the size of the Studio window. `tablet_portrait` and `tablet_landscape` are new.
- A drive puts back the [scaling mode](docs/execution.md#checkpoint-viewport) that Studio had, also after a failed run.
- The simulated [`StudioDeviceSimulatorService`](docs/api/roblox-place.md#mounted-place-sources) holds 41 Studio devices
  instead of four, and starts, turns, resizes and stops them as Studio does.
- A Studio call that was cut off while it was sent is [`possibly_sent`](docs/execution.md#attached-studio) instead of
  `unsent`, and the next call starts a new child. `Lute.studio.attach` accepts a clock of your own in `now`.

Text:

- Simulated [text layout](docs/api/roblox-fakes.md#text-layout) follows engine 0.751 for 28 faces, with kerning,
  wrapping, truncation, TextScaled and automatic sizes. Most measured sizes change.
- A frame that gets its width from flex in a row [grows with the wrapped text in it](docs/api/roblox-fakes.md#text-layout)
  at that width. Before, it could stay as high as one line.
- Text whose size in Studio is not known [raises an error](docs/api/roblox-fakes.md#text-layout) where a check reads it.
  The rest of the screen keeps its layout. Heavy weights and all combinations of recorded characters have a size.
- `ui.measureBounds` can also tell TextScaled [whether a word broke](docs/api/lute.md#lutefixture). `ui.truncateBounds`
  also answers for rich text with TextWrapped.

Several clients:

- `Roblox.bootMultiplayerPlace` boots one Rojo project as a server with [isolated clients](docs/multiplayer.md) that
  join late, leave, rejoin and respawn. Before, this needed a hand-written authority or a real Studio.
- One seed repeats a run with [delays, reordering and lost events](docs/multiplayer.md#network-conditions). Behaviour
  without a model [raises an error](docs/multiplayer.md#refused-behaviour), also when place code catches it.
- `examples/multiplayer-place.luau` compares the simulated place [with
  Studio](docs/multiplayer.md#run-one-case-on-both-hosts), row by row.

Input:

- The [input drivers](docs/api/roblox-fakes.md#input-drivers) send mouse moves, the wheel, the middle button, sticks,
  triggers and several touches, with one interface for the simulated engine and Studio.
- [`Scenario.player`](docs/api/scenario.md#scenarioplayer) gains `click`, `drag`, `scroll`, `stick`, `trigger`, `swipe`
  and `pinch`. [`Scenario.inputLog`](docs/api/scenario.md#scenarioinputlog) version 2 records them.
- [Simulated mouse and finger events](docs/api/roblox-fakes.md#input-drivers) follow Studio, also on covered buttons.
- [Input queries](docs/api/roblox-fakes.md#robloxinputhost) such as `IsKeyDown` take every code, kind and name.
  `IsGamepadButtonDown` sees held buttons, and `Scale` applies to a thumbstick.
- The [Studio driver](docs/api/roblox-fakes.md#input-drivers) loads without the simulated engine and without `getfenv`.

Simulated place:

- [A frame](docs/api/roblox-place.md#mounted-place-sources) runs its signals, tasks and tweens in engine order.
- Events follow [the order measured in Studio](docs/api/roblox-environment.md#instance-behavior): the newest handler
  runs first. `environment.connectFirst` puts a handler before the others.
- Errors of event handlers and delayed callbacks reach
  [`engine.diagnostics`](docs/api/roblox-place.md#mounted-place-sources) with their script. Before, they were lost.
- [`task.cancel`](docs/api/roblox-place.md#mounted-place-sources) cancels the thread. Render steps run by priority, and
  callbacks and coroutines keep the context of their script.
- A place that runs away [stops with an error](docs/api/roblox-place.md#mounted-place-sources) instead of filling the
  memory. A `LogService.MessageOut` handler that prints [no longer calls itself](docs/api/lute.md#lutefixture).
- A place waits for a [`host.load`](docs/api/roblox-place.md#mounted-place-sources) that suspends, and raises for
  modules that require each other. An old character goes one second after a respawn.
- [`DataStoreService`](docs/api/roblox-place.md#mounted-place-sources) keeps what the code saves until the place closes.
- [`task.wait`](docs/api/roblox-place.md#mounted-place-sources) returns the simulated time that passed.
- The [datatype constructors](docs/api/roblox-environment.md#datatypes), such as `Vector3`, are read-only.
- [`GetFullName` and `tostring`](docs/api/roblox-environment.md#instance-behavior) answer as the engine does.
  `Orientation` and `Rotation` follow `CFrame`.
- A host with [`simulated = true`](docs/experience.md#native-roblox-hosts) reports itself as `roblox-simulator`. The
  type of [`Roblox.environmentEngine`](docs/api/roblox-fakes.md#robloxenvironmentengine) names its optional members.

Tools and documentation:

- The gate runs on Lute `1.0.1-nightly.20261219`, luau-lsp 1.71.0, StyLua 2.7.0 and Rojo 7.8.1. Lute
  `1.0.1-nightly.20261120` stays the oldest supported version. Sources and examples also pass with luau-lsp 1.70.1.
- One capture [records native facts](docs/running.md#record-native-facts) about text, labels and devices. The native
  gate compares them all with Studio, and also checks [input, frame and event order](docs/running.md#multiplayer).
- [`Checks.publicSurface`](docs/api/checks.md#checkspublicsurface) takes a list of documents.
  [`badStringEscape`](docs/checks.md#configuration) accepts `\{` in an interpolated string.
- The API reference has [one page per root](docs/api.md#shared-setup). The benchmark example prints the same result on
  every machine, or measured times with [`--wall`](docs/running.md#gates-and-benchmarks).

Migration:

Most suites need few changes. What most adopters meet comes first. Each later group concerns only the users of the part
that it names.

Any suite:

- luau-lsp 1.71.0 asks for the type of a table in a variable when the table leaves out optional fields. Write
  `local clock: Scenario.Clock = { ... }` or `local device: Scenario.Device = { ... }`.
- The newest handler of a signal runs first, also for `newSignal()` in a plain `testEnvironment` and in the joined
  messages of `handlerErrors = "raise"`. Put steps that need an order into one handler, and connect a fake that must run
  first with `environment.connectFirst(signal, handler)`.
- `Signal:Wait()` resumes inside the fire, so `PreRender:Wait()` followed by `Heartbeat:Wait()` ends in the same frame.
  Wait for the same signal twice to reach the next frame.
- A `Changed` handler of an `IntValue`, `StringValue` or other value object gets the new value. Use it as
  `function(value)`, and drop a comparison with `"Value"`.
- The datatype constructors are read-only. Keep a field of your own, such as `Vector3.half`, in a table of your own.

Frames and tasks of a simulated place:

- The signals of a frame run in the order of the engine, so a value that a bound render step writes is ready in
  `RenderStepped`, `Stepped` and `Heartbeat` of that frame. A test that moves positions by hand must do it in the frame
  that scrolls, not one frame later.
- In a loop, `task.wait()` returns about 0.017 at 60 frames per second, not 0. Allow for one frame when you compare it.
- `task.wait` and `task.delay` resume just before `Heartbeat`. A test that expects them before the render signals must
  call `runtime.step(1 / 60)` once more.
- `engine.diagnostics` and `report.lines` now hold the errors of handlers and delayed callbacks. Fix the script, or
  expect the line.
- `task.cancel` now cancels the thread. Remove the call when a test needs the thread to go on.
- One write of `CFrame`, `Position`, `Orientation` or `Rotation` of a part fires `Changed` for all four. Check the name.
- `DataStoreService` remembers, `OnUpdate` raises and `runtime.dataStore` is gone. Use a new name, or fake the service.
- `GetFullName` and the script name in a diagnostic lose the prefix `DataModel.`. Expect `Workspace.Part`.
- A hand-written engine that declares the events of `RunService` must add `PreAnimation`. A hand-written `GuiObject`
  class must add `MouseMoved` and `InputChanged`.
- More than 10,000 lines in one frame raise `runaway_output`. Step the place between the lines.

Studio devices and viewports:

- A drive with a profile viewport first reads the scaling mode of Studio. A fake transport must answer
  `Lute.scenario.viewport.scaling(view)` with `viewport-scaling:FitToWindow`, and `reset(view, "FitToWindow")` with
  `viewport-reset`. Without the first answer, the run stops with `viewport scaling mode is unknown`.
- A profile has the true size of its device: 1920 for 1919, 390 by 763 for 389 by 762 and 750 by 390 for 749 by 389.
  Change a pinned size, and record a phone frame again before you compare it with a new one.
- A frame from a profile viewport is as large as the device, not as the Studio window. Measure limits in pixels again,
  such as positions, crop boxes and areas; shares of the frame and colours keep their meaning.
- To keep the old frames, copy the profile viewport and set `scalingMode = "FitToWindow"`. Set `width` and `height` as
  Studio then reports them.
- `iphone_14` without an orientation gives 390 by 763. Set `LandscapeLeft` for 750 by 390.
- `SetResolutionAsync` in Portrait takes the long side first. Write `(844, 390)` instead of `(390, 844)`.
- `GetDeviceAsync()` answers `default` without a device. Compare with that instead of expecting an error.

Simulated input:

- `VirtualInput` mouse input arrives after the `Heartbeat` handlers of the frame. Call `runtime.step(1 / 60)` before you
  read its result.
- A press at a new position arrives before the pointer moves, so no `MouseMoved` or `MouseEnter` comes before it. Call
  `SendMousePosition` first when the code under test needs the hover.
- An Active Frame no longer blocks the mouse from a button behind it in the same ScreenGui. Cover it with a
  button, or with a ScreenGui that has a higher `DisplayOrder`.
- `Scenario.inputLog.VERSION` is 2. A comparison with the header of a log must accept version 1 too.

Checkpoints, holds and receipts:

- A hold fails the receipt when it ends before its release or between two polls. Raise `timeoutSeconds` of
  `Scenario.checkpoints.new` or call `hold(name, seconds)`, and hold only where you need a frame.
- `onHold` runs before the hold is published. Move code out of it that reads the checkpoint attributes or waits for the
  driver.
- A metric limit fails a series without samples. Write `count = 0` for a series that may be empty.
- A limit on `over` needs the threshold that `reduce` or `reduceAll` received. Pass it there, and update the place and
  the host together.
- A judge returns `markdown` instead of `metrics`, and `MetricBar` is `MetricLimit`; the earlier names still work. A
  test of the failure text must expect `over the limit` instead of `over the bar`.
- The receipt reserves the field names `stage`, `checks`, `unreported`, `unusable`, `case`, `observations` and
  `measurements`. Rename a judge field that has one of them.
- A refused lock uses up the run id. Wait until `Lute.scenario.checkLock(lock)` passes before you call `record`, or
  choose a new run id for each attempt.
- A driver of your own must take `late|<checkpoint>` from `release` as a hold that ended too early. A poll of your own
  must report its holds in `holds`.
- `Scenario.metrics.line` and `report` end with the minimum, and the table of `format` has a `min` column. Only a
  comparison of the whole text must change.
- Strict code that builds a `MetricSummary`, `CheckpointEmitter`, `StudioCheckpointOutcome` or `ScenarioReceipt` by hand
  must add `min`, `activeNow`, `observations` or `status`.
- The fields of `Clock`, `ReadbackNames`, `ReadbackSink`, `ScenarioPlace`, `ScenarioLock` and clips are read-only in
  strict code. Build a new table, and do not rely on `sleep` of a `Clock` to return nothing.
- Clip names must differ by more than case. Each one names a file.

Text and labels:

- Simulated text has the sizes of engine 0.751. A check that pins `TextBounds`, `GetTextBoundsAsync`, `GetTextSize`, an
  automatic size or a scaled text size must take the new value from its failure, or from Studio on a display at 100%
  scale.
- A label that now raises `unsupported_text_metrics` or `unsupported_ui_layout` had a size that did not come from
  Studio. Assert `TextFits` for the longest text that must show in full, and check the cut-off text in Studio.
- `layout.step()` no longer raises for a refused label or an unmodelled grid. Read the value to expect the error.
- `AbsoluteSize` can be negative. `CanvasPosition` keeps its authored value while the size of the canvas is unknown.
- A cut-off label can be a few pixels wider, because it keeps the space at the end of a line. Take the new width, or
  give a `ui.truncateBounds` provider to keep a fixed one.
- A Heavy face, and a recorded symbol next to a letter, now have a size. Expect the size instead of
  `unsupported_text_metrics`.

Players and several clients:

- After a respawn, the old character stays for one second without a parent. Step one second before you expect it
  destroyed.
- `Roblox.bootMultiplayerPlace` is an addition. `createPlaceRuntime`, `bootPlace` and the input backends keep their
  signatures, so a place with one client needs no change for it.

Links to the documentation:

- A section of `docs/api.md` is now on the page of its root, with the same anchor: `docs/api.md#cases-and-sessions` is
  `docs/api/core.md#cases-and-sessions`. The [table of roots](docs/api.md#shared-setup) names each page.

## 0.20.0

- A missing GUI font family at Heavy weight now follows engine 0.751, which draws it with SourceSansPro Heavy. Before,
  the simulated engine used SourceSansPro Bold, which the engine no longer does. Verify holds no captured metrics for
  SourceSansPro Heavy, so the simulated engine raises
  `unsupported_text_metrics: font rbxasset://fonts/families/SourceSansPro.json/Heavy/Normal` for that label, including
  a RichText Heavy weight on it. Regular and Bold fall back to SourceSansPro Regular and Bold as before.
- The native rich text raster case names what a missing GUI family resolves to. A failure gives the first weight,
  size, width and wrapping that differ, both measurements, and every probed SourceSansPro, BuilderSans and Arimo
  weight that agreed within the probe window. Before, it reported only that the metrics differed.
- The recorded symbol measurements are from engine 0.751. On that engine, a symbol that a family lacks takes its width
  from SourceSansPro at the requested weight. Before, the simulated engine used the Regular width at every weight. The
  SemiBold and Bold faces of BuilderSans, Fondamento, Michroma and Nunito and the Bold face of GothamSSm now measure
  `◉` one or two pixels narrower at most sizes. Fondamento, Michroma and Nunito also change for `→`, `■`, `▲`, `▶` and
  `◆`. Heights are unchanged.
- The native text metrics check compares every recorded symbol measurement of a face before it fails. The failure
  gives the count, the first string and size with both readings, and each string that differs. Before, it stopped at
  the first differing number and named neither the string nor the size.
- `lute run tools/capture-text-measurements.luau <capture-directory>` measures the recorded symbol strings again in
  Studio and writes every face with the native widths, heights and engine version, ready for
  `tools/pack-text-metrics.luau`.
- Migration: a simulated GUI check that measures a missing font family at Heavy weight now fails with
  `unsupported_text_metrics`. Give the label a family that exists, or a weight other than Heavy. A simulated check
  that pins the width of one of the symbols above at SemiBold or Bold must take the new width.

## 0.19.0

- `Scenario` (`src/scenario`) and `SimulatedPlayers` (`src/simulated-players.luau`) are package exports. `Lute.scenario`
  holds `run`, `record`, `sweep`, `checkLock`, `matches`, `missingImages`, `sources` and `viewport`.
  `Core.scenarioResult` and `Core.captureStream` hold the report review and the console capture collector. Before,
  the guides named module paths that the package did not export.
- `Scenario.checkpoints` is the place half of the checkpoint handshake that `Lute.scenario.sources` polls. `hold(name)`
  pauses until the driver acknowledges that name, releases on a timeout or an error, and refuses a repeated name.
  `released()` and `unacknowledged()` report each outcome, so a hold that timed out is never taken for a capture.
  `FIELDS` gives both halves one set of attribute names. Before, each place wrote this handshake by hand.
- `Roblox.deviceProfiles` names simulator devices: `phone_portrait`, `phone_landscape`, `desktop` and `console`.
  `apply` sets one on the simulated device service, `fakes` builds `Roblox.deviceFakes` options, and
  `Lute.scenario.viewport.profile(name)` gives the Studio viewport, so one name selects one device on every host. The
  `desktop` and `console` viewports send `SetResolutionAsync` with 1920 by 1080 and expect the camera to report
  exactly that size. Studio keeps its own camera size for the phone device, so `phone_landscape` and `phone_portrait`
  send no request: their viewports take the new `deviceResolution = true` and expect 749 by 389 and 389 by 762. The
  simulated engine reports 1919 by 1080 for the desktop and console profiles, one pixel under Studio. The simulated
  `StudioDeviceSimulatorService` answers `GetDeviceAsync`. The native conformance run reads back every profile twice
  in sorted order and reports every result.
- `Lute.scenario.sweep` records one scenario across a list of viewports and returns every receipt with the names that
  failed.
- `Scenario.route` runs named waypoints in order over a caller-supplied leg, holds each waypoint checkpoint after
  arrival and lists the checkpoints that were not acknowledged. `traversal` builds the leg from
  `Scenario.walkTraversal`.
- `Scenario.pixels` measures luminance, contrast, chroma and saturation of a decoded frame and the difference between
  two frames. `Scenario.motion` measures range, speed, acceleration, jerk and planted-foot slide over sampled poses.
  They return measurements; the caller sets every limit.
- `Scenario.inputLog` defines version 1 of a line-delimited JSON input log for keys, controller buttons and one touch
  point, and reads, writes, records and replays it. A replay releases every input that the log left held.
- New examples run in the gate: `examples/place-boot.luau`, `examples/simulated-players.luau` and
  `examples/studio-scenario.luau`, which rehearses both halves of a recorded scenario against a scripted Studio
  session. The documentation index lists every guide and example. The laws, the agent evaluation guide and the checks
  guide gain worked material.

Migration:

- `src/scenario/walk-traversal` changed shape as it became public. It was a function, called as
  `require(path)(precisionRadius).run(context, maxSeconds, tickWait, tolerance, arrivalPersistsAfterRelease)`. It is
  now a table: call `Scenario.walkTraversal.run(context, { precisionRadius, maxSeconds, tickWait, tolerance,
  arrivalPersistsAfterRelease })` and `Scenario.walkTraversal.travelSeconds(studs, speed, precisionRadius)`. The walk
  itself is unchanged. This affects only code that required that module path directly.
- Nothing else is removed or renamed. The module paths `src/lute/studio-scenario`, `src/lute/scenario-readback`, the
  other `src/scenario/*` modules, `src/core/scenario-result` and `src/core/capture-stream` still load with unchanged
  functions; prefer the roots above. The `Names` and `Fields` types of `src/lute/scenario-readback` are now the
  `Scenario` root types and accept the same tables.
- `src/benchmark-case.luau`, `-check`, `-store` and `-types` stay as compatibility shims for `src/benchmark`; require
  the `Benchmark` root in new code.
- A simulated place that called `StudioDeviceSimulatorService:GetDeviceAsync()` got `unsupported_method` before and
  now gets the device id while a device is set.

## 0.18.2

- On macOS and Linux, Verify now stops the timeout timer when a bounded command finishes early. Large test runs no longer leave idle timer processes running until their deadlines.

## 0.18.1

- Attached Studio captures now specify the edit or client data model so hosts that require it can return images.

## 0.18.0

- `studio-scenario.record` records an attached Studio scenario as sealed checkpoint evidence: it checks the caller-held lock, prepares the build and commands, sets up a bounded device viewport with separate requested and observed sizes, and judges the run with its frames, clips and verdict together. `run` keeps its return values, and with no viewport configured the simulator stays untouched.

## 0.17.0

- `Lute.cloudChecks` runs an explicit set of side-effect-free specs and journeys from one Open Cloud model.
  `trial`, `observe` and `register` record a parity registry from a local run and two matching cloud runs;
  `select` admits only registered files whose digests still match. `plan` packs the groups into batches within
  per-task limits, `build` writes the entry, module tree and binary model, `dispatch` sends them through one
  bundle host call, and `reports` returns validated reports by group with failing verdicts kept. `deliver` checks
  one whole-spec report for a worker batch. Before, a caller that offloaded gate specs to the
  [bundle host](docs/execution.md#bundle-host) wrote its own bundler, packer and report checks.
  See [cloud checks](docs/execution.md#cloud-checks).
- The bundle host input takes optional `onBatch(index, result)`, called as each batch settles, including faults.
  A callback error raises after in-flight batches settle and never resubmits a task.
- `Checks.countBaseline` reports totals and rejects new or increased counts per file.
  `Checks.exemptions` requires a reason of a caller-selected length for each allowance.
  `Checks.sourceHost` connects the portable source scanner to the Lute filesystem.

## 0.16.0

- `Lute.studio.launch` takes `device`. It sets the Studio device simulator in Edit and checks the readback, as
  `Lute.studio.run` does, so a checkpoint scenario can run on a phone or console profile. A device that does not read
  back stops the launch.

## 0.15.0

- `Checks.agentic` counts skill descriptions per skills folder and charges the cold-context budget only the largest
  folder. A skills folder is the directory that holds the `<name>/SKILL.md` folders, such as `.agents/skills` and
  `.claude/skills`. Before, a skill advertised from two folders was charged twice, although a harness discovers
  skills in one folder. A policy with one skills folder gets the same total as before. Every other skill rule still
  applies to each listed skill in every folder.
- The `cold-context` line names the charged folder and its bytes, as in
  `cold-context 2039/4096 bytes with .agents/skills descriptions 75`. A `cold-budget` finding lists each skills
  folder as `<folder> descriptions <bytes> charged` or `not charged` in place of one entry per skill. The returned
  cold context gains `skills = { folder, bytes }`.
- This repository adds `CLAUDE.md`, which imports `AGENTS.md`, and a `.claude/skills/verify/SKILL.md` pointer to the
  consumer skill. The package does not ship either file.

## 0.14.0

- A benchmark spec accepts `host = { load, maximumLoadPerCore? }`, a guard against a busy host. `load()` returns
  `{ average, cores }`, or nil when the host cannot tell. Verify reads it before the warmup and after the samples.
  A load above `cores * maximumLoadPerCore` (default 1) leaves the case unsupported with
  `measurement:host_contended`, which prints the load, the core count, the limit and the next step in place of a
  budget verdict. A host that is contended before the warmup skips the workload. A wall-clock budget on a shared
  machine failed changes that touched no measured code; such a case now states the real reason and still does not
  pass. A spec without `host`, or a probe that returns nil, behaves as before.
  See [host contention](docs/experience.md#host-contention).

## 0.13.1

- The Codex judge binding defaults to `gpt-6.3-astra` instead of `gpt-6.2-sol`, so a judge run that names no
  model uses the current generation. Pass `model` to keep another one; `DEFAULT_CODEX_EFFORT` stays `medium`.

## 0.13.0

- Open Cloud tasks accept a reusable binary input and can download binary output.
  The [bundle host](docs/execution.md#bundle-host) runs batches from one model upload on
  exact place versions and returns run-bound reports, failure logs and attempt timings.

- Every InputObject answers `IsModifierKeyDown(Enum.ModifierKey)` instead of raising `unsupported_method`, so a
  handler that reads Shift, Ctrl, Alt or Meta can run. An open simulated input host answers from its held keys;
  without one the answer is false. `Environment.provideModifierKeys` lets another input source answer instead.
- The simulated input host feeds InputActions from mouse, wheel, keyboard, gamepad and touch input as Studio 0.749
  measured. `MousePosition`, `MouseLeftButton`, `MouseRightButton`, `MouseWheel`, `TouchPosition`, `TouchDelta` and
  `TouchPinch` bindings no longer raise `unsupported_simulated_input`. The right mouse button is supported, with
  MouseButton2 click events on buttons. `secondFinger` drives a second touch.
- Only presses are consumed: an action whose press reached it is released when a focused TextBox or native selection
  takes the key-up, and composites and modifiers ignore presses that did not reach actions.
- Escape no longer reaches InputActions, and Tab reaches them only with the PlayerList CoreGui disabled. W, A, S and D
  move native selection like the arrows. ButtonR2 is consumed while a GuiObject is selected and clicks the selected
  button. The place runtime's `StarterGui` keeps `SetCoreGuiEnabled` state.
- Unmeasured set-ups raise: a right press on GUI other than a button, two-finger touches involving GUI with touch
  actions bound, and pointer or touch bindings on an action of the wrong Type.

## 0.3.2

- A Studio checkpoint drive ends at once with status `refused` when its poll reports `refused`, instead of polling a scenario that can never start until the deadline.

## 0.3.1

- The base simulated environment answers `Players:GetPlayers`, `GetPlayerByUserId` and `GetPlayerFromCharacter` from the service's Player children. Before, only a place runtime did, and a bare environment raised `unsupported_method`. A configured fake or method double still wins. The place runtime now relies on the shared default.

## 0.3.0

- `Core.steps` runs dependent steps on one subject. With collection on, a failed step is recorded, later steps that need it are skipped with the blocker named, and a recovery callback chooses to continue, continue on a replaced subject (each later row is marked unsafe), or stop. A consumer that ran a long scripted session kept its own copy of this bookkeeping.

## 0.2.2

- The Player host works on a Mac where Roblox keeps its idle tray Player running. That process takes the deep link itself, so no new process appeared and every launch was refused. The launcher now adopts the one idle Player when no new process appears within five seconds, reads each Player log it opened since the launch, and closes it.

## 0.2.1

- The command-line Player host no longer copies the Player's raw log into the run directory. A Player log can hold account session details, and the report it needs is already extracted in memory. `Lute.player.run` still takes `logPath` for a caller that asks for it.

## 0.2.0

- `Roblox.playerEntry` lets a published test place answer the Player host: `launch` reads the launch data the host sent, and `run` runs the selected cases and emits the run-bound report. Each consumer wrote this parsing and framing itself, so a place that missed one rule produced a report the host refused.

## 0.1.1

- The package publishes the consumer skill (`.agents/skills/verify`).
- `gate --rerun` reads an earlier outcome that contains `build` or `benchmark` producers. The outcome parser accepted only `command`, `tests` and `native`, so such a gate could not rerun.

## 0.1.0

- First versioned release. Verify is a `lute pkg` package: `pkg.luau` declares the package, and consumers install it with `lute pkg install --vendor`.
- Requires Lute `1.0.1-nightly.20261120` or newer.
