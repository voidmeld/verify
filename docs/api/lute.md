# Lute API

`Lute` loads modules, runs hosts and moves reports from a Lute process.

## Reports and transport

### `Lute.encode`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).

`encode(value: unknown) -> string`

Returns: JSON text for a portable value.

Failures: Cycles, unsupported types and invalid JSON values raise.

```luau
local text = Lute.encode({ status = "ready" })
```

### `Lute.parse`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).

`parse(encoded: string) -> unknown`

Returns: Plain decoded JSON tables and primitive values.

Failures: Invalid JSON raises. The result has no report validation.

```luau
local value = Lute.parse('{"ready":true}')
```

### `Lute.decode`

Source: [src/lute/wire.luau](../../src/lute/wire.luau).

`decode(encoded: string) -> Report`

Returns: A parsed and validated report.

Failures: Invalid JSON or report schema raises.

```luau
local decoded = Lute.decode(Lute.encode(report))
```

### `Lute.decodeBatch`

Source: [src/lute/batch.luau](../../src/lute/batch.luau).

`decodeBatch(encoded: string) -> PlanBatch`

Returns: A validated worker input batch with its ID, index, units and optional deadline.

Failures: Invalid JSON, missing fields or invalid batch values raise. It does not decode a result report.

```luau
local batch = Lute.decodeBatch(encodedBatch)
```

## Host adapters

Adapters use host operations that you inject. The consumer owns authorization, destinations, artifact custody and release acceptance. Load only the package that the observation needs.

For Studio, Player and Open Cloud, see [execution](../execution.md): [native Studio](../execution.md#native-studio-execution), [attached Studio](../execution.md#attached-studio), [published Player](../execution.md#published-player-execution) and [Open Cloud](../execution.md#open-cloud-execution).

### Capture coverage

Coverage lives in the ordinary case and in evidence.

1. Record each tool call with `context:step`. A step keeps its order, status and duration in the case result.
2. Record each saved output with `context:checkpoint`.
3. Call `Evidence.expand(required)`. It expands the `required` coverage of a policy into one cell per case, actor, checkpoint and device class.
   A cell is `{ caseId, actor, checkpoint, device, mediaType?, reviews? }`.
4. Drive your capture from the cells.
5. Call `Evidence.seal` to hash each artifact and bind its provenance.
6. Call `Evidence.validate`. It rejects any cell without an observation.

The consumer owns tool execution, request digests, storage paths, authorization and the meaning of each checkpoint.

### `Lute.attachments`

Source: [src/lute/attachments.luau](../../src/lute/attachments.luau).

`materialize(report: Report, options: Options) -> (Report, { string })`; `directorySink(directory: string) -> Sink`

Returns: A report with stored attachment references and refusal issues, or a filesystem sink.

Failures: Invalid or unsupported attachments produce issues. Sink errors are accounted per attachment.

```luau
local storedReport, issues = Lute.attachments.materialize(report, { directory = outputDirectory })
```

### `Lute.bounded`

Source: [src/lute/bounded.luau](../../src/lute/bounded.luau).

`run(argv, seconds, runner?, options?) -> Result`; `runWith(argv, seconds, runner, options?, settings?) -> Result`; `capabilities(settings?) -> { string }`

Returns: A bounded process result, or available process-control capabilities.

Failures: Invalid bounds and unavailable tree control refuse execution. A timeout reports termination rather than success, and so does a signal that ends the command or its watchdog.

```luau
local processResult = Lute.bounded.run({ "lute", "--version" }, 5)
assert(processResult.ok)
```

### `Lute.chunk`

Source: [src/lute/chunk.luau](../../src/lute/chunk.luau).

`load(source: string, options: Options?) -> (...unknown) -> ...Value`; `check(source: string, name: string?) -> (boolean, string?)`

Returns: A compiled function, or syntax-check success and an optional error.

Failures: `load` raises on compilation failure. `check` returns false and an error without executing the source.

```luau
local chunk = Lute.chunk.load("return 2 + 2")
local ok = Lute.chunk.check("return 4")
assert(ok)
```

### `Lute.corpus`

Source: [src/lute/corpus.luau](../../src/lute/corpus.luau).

`discover(spec: Discovery) -> { string }`; `groupByRequire(files, readFile, aliasPattern) -> { { string } }`; `workers(threadCount, override, fileCount, margin, cap) -> number`; `selection(files, query?) -> PlanSelection`; `literal(text) -> string`; `lockText(sections) -> string`

Returns: Discovered paths, dependency groups, worker count, selection, escaped pattern or lock text.

Failures: Malformed discovery and queries raise. File host errors propagate.

```luau
local escaped = Lute.corpus.literal("case.verify.luau")
assert(string.match("case.verify.luau", "^" .. escaped .. "$") ~= nil)
```

### `Lute.evidence`

Source: [src/lute/evidence.luau](../../src/lute/evidence.luau).

`write(report: Report, directory: string, required: { Requirement }?) -> Result`; `finish(report: Report, directory: string) -> string`

Returns: A report and stored evidence results, or the path to the saved report.
`finish` updates the report and summary after `write` has created them.

Failures: Missing required durable evidence becomes a report failure. Filesystem errors can raise.

```luau
local saved = Lute.evidence.write(report, outputDirectory)
assert(#saved.issues == 0)
local reportPath = Lute.evidence.finish(saved.report, outputDirectory)
```

### `Lute.evidenceStore`

Source: [src/lute/evidence-store.luau](../../src/lute/evidence-store.luau).

`localDirectory(directory: string) -> EvidenceSink`; `readFile(reference: string) -> (string?, string?)`; `sha256(bytes: string) -> string`; `seal(report: Report, options: SealOptions) -> Sealed`; `validate(report: Report, options: ValidateOptions) -> Result`; `DEFAULT_DIRECTORY: string`

Returns: Filesystem bindings for the portable Evidence operations. `seal` and `validate` fill the store, hash and clock.

Failures: File failures return reasons or sealing issues. Invalid evidence policy raises; validation mismatches produce issues.

```luau
local sink = Lute.evidenceStore.localDirectory(outputDirectory)
```

### `Lute.fixture`

Source: [src/lute/fixture.luau](../../src/lute/fixture.luau).

`load(source: string?) -> Snapshot`; `bridge(snapshot: (string | Snapshot)?, options: Options?) -> Bridge`

Returns: Snapshot or bridge. `host` and `files` provide frozen filesystem, compilation and project traversal operations.

Failures: Invalid snapshots, missing files and unsupported reflected behavior raise.

```luau
local bridge = Lute.fixture.bridge()
local frame = bridge.environment.createInstance("Frame")
frame:Destroy()
bridge.close()
```

`bridge(snapshot?, options?)` accepts `content` providers in addition to the reflection and UI options:

- `content.assetVersion(versionId)` returns a live, archivable Model template created in this bridge's environment, or nil for unavailable content. `InsertService:LoadAssetVersion` validates the version ID, clones the template on each call and parents the result to InsertService. Missing providers, unavailable versions and invalid templates raise. The provider owns fixture acquisition and version mapping; the double performs no network fetch and invents no geometry.
- `content.terrainMaterialColor(material)` provides a captured Color3 for an unset terrain material. `Terrain:SetMaterialColor` stores per-terrain overrides and `GetMaterialColor` returns them before consulting the provider. Air, Water, other enum families and invalid colors raise. An unset material without a provider raises rather than inventing a default palette.

`placeEngine().record` keeps diagnostics and sends virtual timestamps and message types to LogService history and MessageOut. History returns independent tables. It keeps the newest 512 entries in order. ClearOutput clears history but keeps diagnostics. As in Studio, output from inside a MessageOut handler is not logged and does not fire the event again, so a handler may print or raise. Structured Logger context is outside this simulation.

Sound Play, Pause, Resume and Stop update playback state and emit the corresponding events. Virtual time advances TimePosition at PlaybackSpeed. A positive TimeLength permits completion and loops. The simulator does not load sound media, find durations or prove audible playback. AudioPlayer Play sets IsPlaying (including planned playback before readiness), and Stop clears it while preserving TimePosition. AudioTextToSpeech Play sets IsPlaying only when IsLoaded; Pause clears it and preserves TimePosition. Readiness remains a host-supplied fact. Scheduled audio timestamps raise before state changes. Modern audio controls do not advance TimePosition, synthesize media or emit completion; use explicit duration/event facts for those observations. AudioPlayer has no Pause method and AudioTextToSpeech has no Stop method in the engine reference.

`TweenService:Create(instance, tweenInfo, goals)` returns a Tween with `Instance`, `TweenInfo` and `PlaybackState`. Play, Pause and Cancel follow the engine states Begin, Delayed, Playing, Paused, Cancelled and Completed. Virtual time advances a playing tween, after `PreRender` on a client and after `Heartbeat` on a server. When `DelayTime` plus `Time` elapses, the tween writes each goal value once and fires `Completed` with `Enum.PlaybackState.Completed`. A tween that is within 1e-6 seconds of its end is complete. The tween writes no intermediate values, because the engine interpolates natively. Cancel resets progress, writes no goal and fires `Completed` with `Enum.PlaybackState.Cancelled`. Destroying a playing tween stops it. `RepeatCount` other than 0 and `Reverses` raise. The simulator does not prove easing curves or rendered motion.

TextChatService.OnIncomingMessage uses write-only callback storage. A host can inspect and invoke it through propertyOf. This does not prove filtered chat delivery.

Font faces without captured facts still raise errors. Give measured `ui.measureBounds`, `ui.truncateBounds` and `ui.measureText` adapters for the required operations. You can also [record the facts](../running.md#record-native-facts). Verify never substitutes an unrelated face.

Uniform RichText weights use the captured face selected by `<b>` or `<font weight="...">`. Weight names are case insensitive; quoted numeric weights use 100 through 900. A weight without a captured face raises `unsupported_text_metrics`. Text that changes effective weights between runs still raises `unsupported_text_metrics`.

`measureBounds`, `truncateBounds` and `measureLineHeight` receive `Gui = true` for GUI observations. Service parameters omit it. For the captured missing family `rbxasset://fonts/families/DoesNotExist.json`, service measurement raises `Temp read failed.` while GUI measurement uses SourceSansPro at the same weight. Other uncaptured families raise `unsupported_text_metrics`.

`measureBounds` can return a second value, `{ whole, ink }`. `whole` is false when a wrapped line breaks inside a word, and `ink` is the width without trailing spaces. TextScaled uses both to choose a size. Without the second value, layout measures each word on its own. `truncateBounds(parameters, mode, lines, wrapped)` returns the shown width and can return the number of shown lines after it. The [text layout rules](roblox-fakes.md#text-layout) name what the default provider answers and what it refuses.

### `Lute.frames`

Source: [src/lute/frames.luau](../../src/lute/frames.luau).

`read(path: string, decoder: FrameDecoder, options: FrameOptions?) -> { PixelFrame }`; `raw(options: RawFrameOptions) -> FrameDecoder`

Returns: `read` gives the decoded frames in order, one for a still. `raw` gives a decoder that runs a command.

Failures: `read` raises for a missing or empty file, a still that is not an image, an unknown size, a crop outside a PNG and frames whose number, size or data does not match the request. A `raw` decoder raises when its command fails, passes its limit or writes part of a frame.

`FrameOptions` is `{ fps?, from?, seconds?, crop?, width?, height? }`. `fps` makes the file a clip, and `from` and `seconds` select a part of it. With `seconds`, the number of frames may differ from `fps * seconds` by one at most. Without it, `read` cannot check the number. `crop` is a region in source pixels, and `width` and `height` are the size of the result. They default to the crop, then to the size of a PNG.
`FrameRequest` is what the decoder receives: the absolute `path`, `kind`, the options and a `width` and `height` that are always set.
`RawFrameOptions` is `{ argv, channels, seconds? }`. `argv(request, output)` returns the command that writes the frames to `output` as rows of 8-bit pixels without a header, one frame after another. `channels` is 3 or 4, and `seconds` limits the command to 60 seconds by default. Verify has no decoder of its own.

```luau
local decoder = Lute.frames.raw {
    channels = 3,
    argv = function(request, output)
        local size = ("scale=%d:%d"):format(request.width, request.height)
        local filters = if request.fps then ("fps=%g,%s"):format(request.fps, size) else size
        return {
            "ffmpeg", "-loglevel", "error", "-i", request.path,
            "-vf", filters, "-f", "rawvideo", "-pix_fmt", "rgb24", output,
        }
    end,
}
local frames = Lute.frames.read(clipPath, decoder, { fps = 5, width = 320, height = 180 })
assert(Scenario.pixels.difference(frames[1], frames[#frames]).changedFraction > 0.01)
```

### `Lute.gate`

Source: [src/lute/gate.luau](../../src/lute/gate.luau).

`run(gate: Definition, options: Options?) -> Outcome`; `last(gate, options?) -> (Outcome?, string?)`; `writeReport(path, runId, report) -> ()`; `cli(draft, args, options?) -> number`; `create(runtime) -> Gate`; `DEFAULT_DIRECTORY: string`

Returns: A bounded gate outcome, its saved predecessor, a CLI exit code, or an injected runtime.

Failures: Invalid flags return code 2. Failed work returns code 1. Invalid definitions and infrastructure failures can raise.

```luau
local outcome = Lute.gate.run(gate, { directory = outputDirectory })
```

### `Lute.host`

Source: [src/lute/host.luau](../../src/lute/host.luau).

`host(options: Options, runtime: Runtime?) -> Host`

Returns: A worker host that starts one bounded process per batch.

Failures: Invalid host options raise. Worker launch, delivery and termination failures become batch outcomes.

```luau
local host = Lute.host(workerHostOptions)
```

### `Lute.loader`

Source: [src/lute/loader.luau](../../src/lute/loader.luau).

`new(options: LoaderOptions?) -> Loader`

Returns: A cached module loader with `require(path)` and `reference(path)`.

Failures: Missing modules, unknown aliases, cycles and module failures raise with the module path.

```luau
local loader = Lute.loader.new { aliases = { verify = "src" } }
local LoadedCore = loader.require("src/core")
```

### `Lute.memory`

Source: [src/lute/memory.luau](../../src/lute/memory.luau).

`create(host: Host) -> Memory`; `settle(options?) -> Reading`; `measure<T>(spec: Spec<T>, options?) -> Result`; `METHOD: string`

Returns: Bounded heap observations using collection witnesses, or a memory helper bound to an explicit host.

Failures: Invalid bounds, collection deadlines and allocation limits raise. Body failures still trigger teardown; cleanup failures stay visible.

```luau
local reading = Lute.memory.settle()
print(reading.heapKb)
```

### `Lute.model`

Source: [src/lute/model.luau](../../src/lute/model.luau).

`read(text: string) -> { ModelInstance }`; `descendants(roots) -> { ModelInstance }`; `find(roots, path: string) -> ModelInstance?`

Returns: Parsed XML instances, all descendants or the first path match.

Failures: Invalid XML, binary input or a root other than `roblox` raises. A missing path returns nil.

```luau
local roots = Lute.model.read('<roblox><Item class="Folder"><Properties/></Item></roblox>')
assert(#Lute.model.descendants(roots) == 1)
```

### `Lute.cloudChecks`

Source: [cloud-checks](../../src/lute/cloud-checks.luau), [planner](../../src/lute/cloud-plan.luau) and [builder](../../src/lute/cloud-bundle.luau).
See [running cloud checks](../execution.md#cloud-checks) for a worked example.

Use this adapter for an explicit set of side-effect-free specs and journeys on the [bundle host](../execution.md#bundle-host).
Import the public `Lute` root. The types below use its `Cloud` prefix.

| Operation | Result and failure contract |
| --- | --- |
| `trial(id, spec, journey?, cases?, seconds, bytes)` | A `CloudGroup` with a source digest, initial estimates and no approved case signature. Use `pack` and `observe` for trial runs. |
| `observe(batch, report)` | A map of group ID to `CloudObservation`. Validates the cloud executor, commit, run, runner, group prefixes and timings. |
| `register(registry, spec, journey?, localReport, first, second, commit)` | Adds one entry to a `CloudRegistry`. Requires a passing local comparison and two matching observations with distinct run IDs. Rejects drift, duplicates and empty reports. |
| `serialize(registry)`, `read(text)` | Write and read sorted tab-separated rows with path, source digest, case digest, maximum seconds and maximum encoded bytes. Duplicate paths and malformed rows raise. |
| `source(spec, journey?)`, `signature(report, verdicts)` | Hash file bytes or sorted source and case IDs. Include status when `verdicts` is true. |
| `select(registry, producers, journeys)` | Eligible single-locator Gate test producers and `CloudJourney` records with matching file digests. Pass journeys as `{path, spec, cases?, fixture?}`. Omit cases for the whole spec. Fixture-dependent journeys, silent or case-filtered producers and producers with requirements stay local. |
| `balance(groups, localSecondsByPath, slots, limits, secondsPerSlot)` | A subset for cloud execution when local work can save a start window. Requires start-window limits. Keep all excluded work in the local plan. |
| `pack(groups, commit, limits)` | An ordered array of `CloudBatch` records. Invalid budgets, duplicate IDs and oversized fixtures raise. |
| `plan(groups, commit, limits)` | A `CloudPlan` with unique spec `paths`, packed `batches` and `covered` journeys grouped by whole-spec owner. |
| `build(paths, directory, options)` | Writes the entry, module tree and binary model. Returns the model path. Use a fresh, private directory and remove it after the run. |
| `resolve(options, file, target)`, `factory(source)`, `archive(bytes)` | Resolve an import, bind a project module to a supplied environment or encode a large binary in a chunked model tree. Unresolved imports and paths escaping the root raise. |
| `dispatch(host, places, bundleBytes, batches, runId, receive?)` | One bundle host call. Pass the same pinned places used to create the host and a unique run ID prefix. Returns ordered `OpenCloudBatchResult` values with attempts. Calls `receive(index, result)` on completion, including faults. Mismatched run IDs and foreign reports raise. |
| `reports(batch, report, covered?)` | Validated reports by group ID. Requires the registered case signatures. Preserves failing verdicts. A covered journey is absent unless its owner passed and the selected IDs match exactly. |
| `deliver(workerBatch, group, report, commit)` | Returns the checked whole-spec report for one matching `Core.PlanBatch` unit with ID `group.id .. ":" .. locator`. Wrong locator, ID, requirements, executor, commit or signature raise. |

`CloudLimits` requires positive `seconds`, `bytes` and `fixtures` per task. `overhead` adds seconds per fixture.
`singleSeconds` permits a longer isolated fixture. `parallel` seeds separate tasks above `serialSeconds`.
Optional `starts`, `windowSeconds` and `windows` set a target for start windows. The planner shortens the final window when it can do so without adding another window.
The estimates guide packing. The bundle host enforces service quotas independently.

`CloudBuild` takes a repository-relative Verify `src` directory, explicit `aliases`, `surfaces` mapping module paths to adapter names and a `model(tree, output)` callback that writes a binary model from a Rojo tree.
Use absolute paths for the temporary directory. Use `maxBytes` to reject models outside the input budget before dispatch. Set `moduleBytes` to archive modules above a size threshold, `seed` for deterministic random initialization or `sliceSeconds` for cooperative yielding.
The default scanner handles literal imports. Supply `imports(path, source)` for a complete list of targets, `resolve(file, target)` for an override, or `extra(path, source)` for additional module paths. `dynamicPrefix` resolves a runtime prefix against the bundled registry only.
Map the test harness to `Test`. The built-in `Task`, `Json` and `Table` adapters provide the task library, JSON conversion and deep cloning. Map the fixture API to `Fixture` and set `reflection` to a captured snapshot when needed.
Optional `adapters` is trusted ModuleScript source returning a function `(builtins, group) -> adapters` for per-group bindings.

`project(registry, services)` may return a `CloudProject` with `mounts` and `documents` (path to raw bytes), plus optional `manifests` (path to project JSON), explicit spec `fixtures`, directory entries in `directories`, a `writable` path set and precompiled `expressions`.
The optional `dataModules` set shares an import-free module between the project and the spec tree. Mark only modules that return data independent of their environment. Each load still evaluates its own factory.
Supplying a project enables `Files`, `Path` and `Compiler` for supplied inputs. Project reads of mounted modules yield factory keys unless the document supplies source bytes. Writes are in memory, scoped to a group and cannot replace supplied files. The entry does not compile arbitrary text.
Review all mounted files, adapters and scripts before upload. These helpers are for trusted code and provide no security sandbox.

### `Lute.openCloud`

Source: [src/lute/open-cloud.luau](../../src/lute/open-cloud.luau).

`uploadInput(options: OpenCloudOptions, bytes: string) -> string` and `bundleHost(connection: OpenCloudConnection, places: { OpenCloudPlace }) -> (OpenCloudBundleInput) -> { OpenCloudBatchResult }` support [binary transfers and batch execution](../execution.md#bundle-host).

`connect(options: OpenCloudOptions) -> OpenCloudSession`; `host(options: OpenCloudHostOptions) -> Host`; `transport(options: OpenCloudTransportOptions) -> Transport`; `runTask(options: OpenCloudOptions, input: OpenCloudTaskInput) -> OpenCloudTaskOutcome`; `reconcileTask(options: OpenCloudOptions, handle: OpenCloudHandle) -> OpenCloudTaskOutcome`; `describe(outcome) -> string`; `refusedCapabilities(required?) -> { string }`; `UNSUPPORTED: { string }`

Returns: An authorized execution session, a plan host, a request function, the raw and decoded results of a [published task](../execution.md#published-task), a readable outcome or unsupported capability names.

Failures: Invalid configuration raises. Refusal, ambiguous submission and polling timeout remain distinct outcomes. Reconcile a handle before another submission.

```luau
local session = Lute.openCloud.connect(openCloudOptions)
local outcome = session.run(cloudInput)
print(Lute.openCloud.describe(outcome))
```

### `Lute.place`

Source: [src/lute/place.luau](../../src/lute/place.luau).

`bundle(options: BundleOptions) -> string`; `build(options: Options) -> ()`; `moduleExpression(path: string, rootName: string?) -> string`

Returns: XML module bytes, a written fixture, or a module reference expression.

Failures: Unresolved dynamic or external imports, conflicting names and invalid base XML raise.

```luau
local expression = Lute.place.moduleExpression("src/core")
```

### `Lute.platform`

Source: [src/lute/platform.luau](../../src/lute/platform.luau).

`run(options: PlatformOptions) -> { report, directory, reportPath }`

Returns: A standard host report and saved paths.

Failures: Invalid platform options raise. Host, evidence and attachment failures become failed or unsupported results.

```luau
local result = Lute.platform.run { entry = "examples/platform-entry.luau", host = "simulator", output = outputDirectory }
print(Core.format(result.report))
```

### `Lute.player`

Source: [src/lute/player.luau](../../src/lute/player.luau).

`run(options: PlayerOptions) -> BatchOutcome`; `url(placeId: number, runId: string, selection: Selection?) -> string`; `supported() -> (boolean, string?)`

Returns: A bounded Player outcome, launch URL, or reference-launcher availability and reason. `options.readReport: PlayerReadReport?` reads the report from a caller [report channel](../execution.md#player-report-channel) instead of the Player log.

Failures: Invalid Player options raise. Unsupported platforms and launch/report failures do not pass.

```luau
local available, reason = Lute.player.supported()
print(available, reason)
```

### `Lute.studio`

Source: [src/lute/studio.luau](../../src/lute/studio.luau).

`run(options: Options) -> BatchOutcome`; `worker(path: string) -> ()`; `host(options: HostOptions) -> Host`; `attach(options) -> (Session?, Refusal?)`; `checkpoints(session, options) -> CheckpointOutcome`; `launch(options) -> (Launched?, string?)`; `processes(list?: StudioProcessListing) -> StudioProcessInventory`

Returns: A Studio outcome, worker execution, host, attached session, checkpoint drive outcome, disposable launched session or Studio process inventory.

Failures: Invalid options and unavailable Studio operations raise or return failed outcomes. Attach and launch return nil with a refusal or reason when they cannot open a session. `processes` returns `{ status = "error", reason }` when the process listing fails.
Attach requires authorization and preserves the caller Studio.

```luau
local host = Lute.studio.host(studioHostOptions)
```

### `Lute.worker`

Source: [src/lute/worker.luau](../../src/lute/worker.luau).

`worker(operations: Operations, options: Options?) -> ()`

Returns: Nothing. It reads a worker batch, loads cases and writes the wire report.

Failures: Bad arguments and batch input raise. Registration failures become source failures.

```luau
Lute.worker(workerOperations)
```

### `Lute.selfRegisteringWorker`

Source: [src/lute/worker.luau](../../src/lute/worker.luau).

`selfRegisteringWorker(operations: SelfRegisteringOperations, options: Options?) -> ()`

Returns: Nothing. It runs modules that register their own cases.

Failures: Bad arguments raise. Source-load failures become source reports.

```luau
Lute.selfRegisteringWorker(registrationOperations)
```

### `Lute.sha256`

Source: [src/lute/hash.luau](../../src/lute/hash.luau).

`sha256(bytes: string) -> string`

Returns: The lowercase hexadecimal SHA-256 digest.

Failures: It expects byte text. It grants no source authenticity.

```luau
assert(#Lute.sha256("hello") == 64)
```

### `Lute.typePolicy`

Source: [src/lute/type-policy.luau](../../src/lute/type-policy.luau).

`explicitAny(source: string) -> { number }`; `casts(source: string) -> { number }`; `nonStrict(source: string) -> { number }`

Returns: Source offsets for explicit `any`, type assertions, or weakened/missing strict directives.

Failures: Malformed syntax fails closed in the syntax policy. Quoted identifiers do not become annotations.

```luau
assert(#Lute.typePolicy.casts("--!strict\nlocal x = 1") == 0)
```

## Scenarios

### `Lute.scenario`

Source: [src/lute/studio-scenario.luau](../../src/lute/studio-scenario.luau).

`run<T>(attach: StudioAttachOptions, place: ScenarioPlace, prepare: (StudioSession) -> (StudioCheckpointOptions, T)) -> (StudioCheckpointOutcome, Cleanup, T, string)`; `record(options: ScenarioRecordOptions) -> ScenarioReceipt`; `sweep(options: ScenarioSweepOptions) -> ScenarioSweep`; `checkLock(lock: ScenarioLock?) -> ()`; `readRun(path: string) -> ScenarioRun`; `matches(place: ScenarioPlace, id: string?, name: string?) -> boolean`; `missingImages(expected: { string }, checkpoints) -> { string }`; `sources(names: ReadbackNames, runId: string, fields: CheckpointFields, refusalSource: string?) -> { poll: string, release: (checkpoint: string) -> string, result: (offset: number, size: number) -> string }`; `viewport: { source, check, scaling, scalingMode, reset, marker, profile, PROFILES }`

Returns: `run` gives the checkpoint outcome, the cleanup acknowledgment, the data that `prepare` returned and the selected Studio id. `record` gives `{ status, ok, path, outcome, detail?, checks?, unreported?, unusable?, stage? }`, where `path` names `run.json`, `detail` says why a run failed and `checks` holds the check rows. The other fields are those of a [`RunRecord`](scenario.md#scenariorunrecord). `stage` is set only when the run did not finish, and only a sweep entry returns such a receipt. `sources` gives the Luau command text that a checkpoint drive runs in the place. `sweep` gives `{ ok, entries, failed, skipped }`. `viewport.source`, `check`, `scaling` and `reset` take a `ScenarioViewport` and return command text, and `marker` returns the reply that `source` must give. `scaling` reads the scaling mode of Studio, `scalingMode(reply)` takes the mode out of that reply, and `reset(viewport, mode?)` puts it back before it stops the simulation. `viewport.profile(name)` returns the viewport of a [named device profile](roblox-fakes.md#robloxdeviceprofiles), and `PROFILES` lists the names. The desktop and console viewports request their resolution and expect exactly that size. The phone and tablet viewports keep the device's own size. Every profile viewport sets `ActualResolution`.

Failures: A missing Studio id, a refused attachment, a place mismatch and a `prepare` error raise after the attachment closes. `record` also raises for an empty identity, a run id that is not a plain filename, a run directory that already exists and a lock that the owner does not hold. From the lock check on, it writes [the reason](../scenarios.md#a-run-that-did-not-finish) to `run.json` before it raises. A failed drive, judge, cleanup or seal does not raise. It returns a receipt with `ok = false`. `sweep` raises before it attaches for an empty viewport list, an axis without values, a repeated viewport, axis or value, a repeated run id and a case without its declared checks. An unknown profile name raises with the list of names.

[Checkpoint viewport](../execution.md#checkpoint-viewport) owns the `ScenarioViewport` fields. `ScenarioPlace` is `{ placeId, localFile }`. A published place matches its id. A local build must report place id `0` and the exact file name.
`ScenarioRecordOptions` is `{ attach, place, root, runId, scenarioId, prepare, judge, lock?, actor?, device?, case?, checks?, requiredImages?, requireClips? }`. `case` is a table of names and values that the receipt repeats, such as `{ hour = 22 }`. `checks` is a [declaration](scenario.md#scenariochecks).
`prepare(session, directory)` returns the [checkpoint options](../execution.md#checkpoint-captures) and the build `{ commit, tree, clean, digest }`.
`judge(outcome, directory)` returns a `ScenarioJudgment`, `{ ok?, fields?, markdown?, measurements?, rows? }`. A run without declared `checks` needs `ok`. `fields` adds JSON values to the receipt and `markdown` is the text of `metrics.md`. `measurements` holds [metric summaries](scenario.md#scenariometrics) by name and `rows` holds reported checks. [Declare the checks](../scenarios.md#declare-the-checks) explains both.
`ReadbackNames` and `CheckpointFields` are the `Scenario` root types, shared with the place side. `ReadbackNames` is `{ folder, run, results, done }`, the names of a folder in ReplicatedStorage and its three values. Both types, and the limits, checks, observers and clips, accept frozen tables. In strict code, give a frozen map its type before `table.freeze`, for example `local LIMITS: Scenario.CheckLimits = { … }`.
`CheckpointFields` is `{ STATE_ATTRIBUTE, HELD_STATE, CHECKPOINT_ATTRIBUTE, LAST_CHECKPOINT_ATTRIBUTE, ACK_ATTRIBUTE, RUNNING_STATE?, FAILURE_ATTRIBUTE?, HOLD_ATTRIBUTE? }`, the attribute names and states of the checkpoint handshake on that folder.

`ScenarioSweepOptions` is `{ attach, place, root, scenarioId, viewports, axes?, runId, prepare, judge, checks?, lock?, actor?, requiredImages?, requireClips?, stopAfterFailure? }`.
`sweep` records the scenario once per case, in order, each as its own attachment and sealed run. A case is one viewport and one value of every axis. `ScenarioAxis` is `{ name, values }` with string or number values, and `ScenarioCase` is `{ name, viewport, values }`. Without `axes`, there is one case per viewport and it has the viewport name.
`runId(viewport, case)` names each run. `prepare(session, directory, viewport, case)` and `judge(outcome, directory, viewport, case)` receive the case of that run, and `checks(viewport, case)` returns its declaration. `sweep` asks for every declaration before the first run. `sweep` sets the viewport of each drive and labels its evidence with the viewport name.
Each entry is `{ viewport, case, runId, ok, receipt?, detail? }`. An error that `record` would raise becomes an entry with `ok = false` and the message in `detail`. Its receipt is missing only when the run directory could not be reserved. `failed` lists the case names that did not pass. With `stopAfterFailure`, the cases after the first failure are not run and appear in `skipped`.

`readRun` gives `{ path, scenarioId?, viewport?, case, run }` from a saved `run.json`, where `run` is a [`RunRecord`](scenario.md#scenariorunrecord) with its `measurements`. It raises when `Scenario.runRecord.refusal` refuses the run.

The generated `poll` reports a checkpoint, every hold so far and a failed hold only while the folder's run value equals `runId`. `release(checkpoint)` writes the acknowledgment attribute and returns `released|<checkpoint>`, or `late|<checkpoint>` when that hold had already ended without an acknowledgment. It raises `checkpoint_run_mismatch` for another run and `checkpoint_moved` when the scenario is neither held at that checkpoint nor past it. `result(offset, size)` reads one page of the results value and raises `scenario_result_missing` without it. `refusalSource` is optional Luau text that runs inside the poll before it answers.

```luau
local commands = Lute.scenario.sources(readbackNames, runId, Scenario.checkpoints.FIELDS)
local receipt = Lute.scenario.record(recordOptions)
assert(receipt.ok, receipt.path)
local swept = Lute.scenario.sweep(sweepOptions)
assert(swept.ok, table.concat(swept.failed, ", "))
```
