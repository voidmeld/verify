# Studio scenarios

Use a scenario when multiple inputs, measured phases, and checkpoint images belong to one run. `Scenario` holds the portable in-place parts; `Lute.scenario` attaches to Studio from Lute ([API reference](api/scenario.md#scenarios)). Local builds must report place ID `0` and the exact filename.

## Drive a run

Call `Lute.scenario.run(attach, place, prepare)`. Verify matches the place, runs `prepare(session)` in Edit (returning checkpoint options and receipt metadata), drives Play, cleans up, and returns `(outcome, cleanup, metadata, studioId)`. Add [checkpoint clips](execution.md#checkpoint-clips) for short videos around checkpoints, or [checkpoint observers](execution.md#checkpoint-observers) to install monitors during the first hold and read client/server facts.

## The place side

In-place code arms a run, pauses at checkpoints, drives the player, and publishes results:
- `Scenario.readback.write(sink, names, runId, nil)` arms the folder in `ReplicatedStorage`; call again with the encoded payload to publish (clears `done` first, sets `done` last). `Scenario.readback.instances(Instance.new, ReplicatedStorage)` builds the sink; `Lute.scenario.sources(names, runId, fields)` generates matching host commands.
- `Scenario.checkpoints.new` runs the place side of the handshake ([attribute names](api/scenario.md#scenariocheckpoints)). `emitter.hold(name)` calls `onHold`, marks held, waits for driver ack (`acknowledged` or `timed_out`), and releases. Run both readback and emitter in the polled data model (`Client` by default, or `context = "Server"`—never split them). Check `emitter.unacknowledged()` and time active work with `emitter.activeNow()`.
- `Scenario.route.define` / `run` / `traversal` walk waypoints and hold checkpoints after arrival. See [exhibit example](../examples/scenario.luau) for `Scenario.player`, `Scenario.walkTraversal.run`, and `Scenario.cameraAim`.

### Walk to a moving target

`Scenario.pathWalk.run` walks multi-leg paths using caller-supplied `path` and `leg` functions. It replans on stall or target drift, halves distance on `timed_out`/`unreachable` (fails after 3 target `unreachable` answers), supports `standoff` (tries 7 alternate sides if blocked), and derives time budgets via `budget` (e.g. `Scenario.walkTraversal.travelSeconds`). See [API entry](api/scenario.md#scenariopathwalk).

### Use a control or a prompt

`Scenario.control.press` waits for a control to rest, picks the clearest point near center (scrolling ancestors if off-screen), presses once, and awaits `confirm` (never presses covered/disabled/moving controls). `Scenario.control.hold` waits for a prompt, holds slightly past its duration, and confirms (`already_confirmed` if already satisfied).

## Measure

- Frame timing: record deltas with `Scenario.frameSamples.new`/`observe` (set `skipNext` after holds), summarize with `Scenario.frameTiming.summarize`, and evaluate via `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs)` (include render + work samples; slow `setup` fails independently).
- Contact: wrap taps with `Scenario.contact.observe` to verify real contact events.
- Interface, camera, footing and cast: read plain values in the place and measure them with [session measurements](api/scenario.md#session-measurements).
- Other metrics: reduce series with `Scenario.metrics.reduce`, measure decoded frames with `Scenario.pixels.measure`/`difference`, and analyze 3D poses with `Scenario.motion`. Publish raw numbers and judge on the host.

## Declare the checks

Declare required checks as data with `Scenario.checks.define { limits = { ... }, reported = { ... } }`, pass `checks` to `record`, and return `{ measurements, rows }` from `judge`.
- Verify judges every declared check after `judge` returns (return `ok = false` to reject for other reasons). Unmeasured/unreported checks fail with `nothing reported this check` and appear in `run.json`'s `unreported`.
- Use `count = 0` for samplers that may record zero events (missing series still fails), `{}` for un-limited required metrics, and a thresholded reduction for `over` limits.

## Record a run

`Lute.scenario.record` attaches to Studio in Edit, drives checkpoints, seals artifacts, and writes `run.json`.
- **Lock:** Optional `lock = { path, owner }` checks trimmed file contents before attach, after prepare, and after close (`Lute.scenario.checkLock` checks standalone); never overwrites/releases the lock.
- **Directory & viewport:** Reserves `root/runId` exclusively (plain filename). Uses [checkpoint viewport](execution.md#checkpoint-viewport) and `Lute.scenario.viewport.profile(name)` (matching [device profiles](api/roblox-fakes.md#robloxdeviceprofiles); `.source`/`.check`/`.reset` generate standalone commands).
- **Receipt & evidence:** `judge(outcome, directory)` may return `{ ok?, fields?, markdown?, measurements?, rows? }` (standard receipt field names are reserved). Writes `run.json`, `result.json`, `console.txt`, `observations/<name>.txt`, `metrics.md`, and sealed `evidence.json` under `evidence/` ([evidence provenance](api/evidence.md#evidence-provenance)). Set `requiredImages` or `requireClips = true` to gate on images/clips. Failed checks, missing frames, late holds, unread observers, bad cleanup, lost lock, or seal issues reject the run (`detail` and `unusable`).

### A run that did not finish

`record` writes `run.json` immediately on directory reservation (`ok = false`, `stage = "started"`). Pre-completion errors (`lock`, `attach`, `prepare`, `drive`, `receipt`) overwrite `run.json` with `detail`, `stage`, and unreported checks before raising (with receipt path in the message). Wait for `checkLock` or pick a new `runId` before retrying.

## Sweep viewports and other axes

`Lute.scenario.sweep` runs `record` once per `(viewport, axis values)` combination (each its own attachment, directory, and sealed receipt), merging into `{ ok, entries, failed, skipped }`. Pass `stopAfterFailure = true` to halt on first failure.

Before sending saved receipts to visual review, call `Lute.scenario.checkReady(inputs, contract)` to reject commit or tree drift, missing viewports, wrong PNG/JPEG dimensions, incomplete clips, failed checks, or metric-limit breaches deterministically (`Lute.scenario.explainReady` formats findings).

## Judge saved frames

[`Codec.pixelMetrics`](api/codec.md#codecpixelmetrics) scores contrast, lighting, silhouettes and flashes of a luminance plane, and [`Codec.audioAlignment`](api/codec.md#codecaudioalignment) places cues in a recording. [`Lute.clipStitcher`](api/lute.md#luteclipstitcher) joins a long take from its segments. `Lute.frames.read` decodes saved stills/clips via a caller decoder (`Lute.frames.raw` wraps any command writing raw pixels) into frames for [`Scenario.pixels`](#measure).

## Replay recorded input

`Scenario.inputLog` defines a versioned JSONL log ([format](api/scenario.md#scenarioinputlog)): `recorder(device, now)` captures sent inputs; `replay(events, device, clock)` replays at recorded times and releases held inputs on exit.

## A complete example

[Studio scenario example](../examples/studio-scenario.luau) pairs [gallery](../examples/studio-scenario/gallery.luau) (data), [tour](../examples/studio-scenario/tour.luau) (place side), and [record](../examples/studio-scenario/record.luau) (host side) against a [rehearsal](../examples/studio-scenario/rehearsal.luau) (`lute run examples/studio-scenario.luau`). Supply a real attachment and place for live Studio captures.
