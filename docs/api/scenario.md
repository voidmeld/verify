# Scenario API

`Scenario` holds the portable half of a recorded play session (runs in-place or in plain Luau with caller-supplied device, clock, and instance ops). `Lute.scenario` drives Studio checkpoints and writes receipts; see [scenario guide](../scenarios.md).

## Scenarios

### `Scenario.readback`

Source: [src/scenario/readback.luau](../../src/scenario/readback.luau).
`write<N>(sink, names, runId, payload?) -> N`; `instances<N>(create, parent) -> ReadbackSink<N>`

Arms a run (`payload = nil`) or publishes its encoded result under one folder (`ReadbackSink`: `{ createFolder, writeString, writeBool }`). Clears `done` before updating `run`/`results` and sets `done` last so polls never observe stale payloads. `instances` raises if an existing child has the wrong class.

### `Scenario.checkpoints`

Source: [src/scenario/checkpoints.luau](../../src/scenario/checkpoints.luau).
`new(options) -> CheckpointEmitter`; `attributesOf(holder) -> CheckpointAttributes`; `FIELDS: CheckpointFields`

In-place half of [`Lute.scenario.sources`](lute.md#lutescenario) (run in the polled data model; see [the place side](../scenarios.md#the-place-side)).
- `options`: `{ attributes, clock ({ now, sleep }), fields?, timeoutSeconds? (30), pollSeconds? (0.05), onHold?, onRelease? }`. `new` clears stale attributes from prior runs.
- Emitter: `{ hold(name, timeout?) -> "acknowledged"|"timed_out"|"closed", holding(), released(), unacknowledged(), activeNow(), close() }`.
- `hold` clears ack, runs `onHold`, writes checkpoint + numbered `HOLD_ATTRIBUTE<n>` + `HELD_STATE`, waits for ack, and on exit writes `LAST_CHECKPOINT_ATTRIBUTE` + `RUNNING_STATE`. Errors write `FAILURE_ATTRIBUTE` and raise after release. Empty/repeated/nested holds and invalid timeouts raise.
- Only `acknowledged` proves driver capture (treat `timed_out` as failure). `activeNow()` excludes hold time (including `onHold`/`onRelease`). After `close()`, `hold` returns `closed` without waiting.

### `Scenario.route`

Source: [src/scenario/route.luau](../../src/scenario/route.luau).
`define<P>(waypoints) -> Route<P>`; `run<P>(route, options) -> RouteResult`; `slice<P>(route, from?, to?) -> { Waypoint<P> }`; `traversal(contextFor, options) -> leg`; `ARRIVED`; `ACKNOWLEDGED`

Walks ordered `Waypoint`s (`{ name, point, checkpoint? }`) via `options = { leg, checkpoint?, from?, to?, onLeg? }` (`traversal` delegates to [`Scenario.walkTraversal`](#scenariowalktraversal)).
- Returns `{ ok, legs, unacknowledged, stoppedAt?, reason? }`. A leg arrives on `arrived`/`destination_reached`, then triggers `checkpoint(name, waypoint)` (non-`acknowledged` outcomes go to `unacknowledged`; `ok` reflects the walk only, so check both).
- First non-arriving leg stops the route. Empty routes, duplicate names/checkpoints, or invalid `from`/`to` bounds raise.

### `Scenario.pixels`

Source: [src/scenario/pixels.luau](../../src/scenario/pixels.luau).
`measure(frame, { region?, stride? }?) -> PixelMeasurement`; `difference(before, after, { region?, stride?, tolerance? }?) -> PixelDifference`; `luminance(r, g, b) -> number`; `contrastRatio(first, second) -> number`; `chroma(r, g, b) -> number`; `saturation(r, g, b) -> number`

Measures decoded 8-bit RGB/RGBA `PixelFrame`s (`{ width, height, channels (3|4), data (buffer | { number }) }`; 4th channel ignored; Verify decodes no image files).
- `measure` returns `{ samples, luma ({ mean, min, max, p05, p50, p95 }), contrast ({ rms, michelson, ratio (p95/p05) }), chroma ({ mean, max }), saturation ({ mean, max }), color ({ r, g, b }) }`.
- `difference` returns `{ samples, mean, max, changed, changedFraction }` on absolute sRGB luminance delta (`tolerance` default 0). Invalid dimensions, channels, buffer length, bounds, stride, or negative tolerance raise.

### `Scenario.motion`

Source: [src/scenario/motion.luau](../../src/scenario/motion.luau).
`range(points) -> MotionRange`; `span(values) -> { samples, min, max, range }`; `smoothness(samples) -> MotionSmoothness`; `footSlide(samples) -> FootSlide`

Analyzes 3D joint samples (`{ time, position }` and `{ time, position, planted }`, `Y` up; nonfinite values or non-increasing times raise; empty inputs return zeros).
- `range`: `{ samples, min, max, extent, travel, displacement }`.
- `smoothness`: `{ samples, duration, speed, acceleration, jerk }` (`{ samples, mean, max, rms }` via finite differences).
- `footSlide`: `{ samples, plantedSamples, plantedSeconds, contacts, slide, maxContactSlide, maxStep, lift }` (accumulated horizontal path length per unbroken planted contact; `lift` is max single-step vertical delta).

### `Scenario.inputLog`

Source: [src/scenario/input-log.luau](../../src/scenario/input-log.luau).
`decode(source, decodeJson) -> { InputEvent }`; `encode(events, encodeJson) -> string`; `validate(events) -> { InputEvent }`; `replay(events, device, clock, options?) -> InputReplay`; `recorder(device, now) -> InputRecorder`; `FORMAT: string`; `VERSION: number`

Line-delimited JSON input log (header `{"format":"verify-input-log","version":2}`; reader accepts v1 and v2; `encode` writes v1 when only v1 kinds appear). Each event has monotonic `t` (seconds) and `kind`:

| Kind | Fields | Notes |
| --- | --- | --- |
| `key`, `gamepad` | `code`/`button`, `down` | KeyCode name (v1). |
| `touch`, `mark` | `x, y, down` / `name` | Single touch or label (v1). |
| `mouse`, `move`, `wheel` | `button, x, y, down` / `x, y` / `x, y, delta` | Mouse events (v2). |
| `stick`, `trigger`, `finger` | `stick, x, y` / `trigger, value` / `id, x, y, phase` | Analog/multi-touch (v2). |

`replay` sends events to a [`Scenario.player`](#scenarioplayer) device (`speed` scales time, `onMark(name, t)` runs at marks, held inputs release in reverse order on exit into `released`). `recorder` wraps a device to capture events. Invalid headers, versions, fields, backwards times, missing device methods, or nonpositive speed raise.

### `Scenario.player`

Source: [src/scenario/player.luau](../../src/scenario/player.luau).
`keyboard`, `gamepad`, `tap`, `click`, `drag`, `scroll`, `stick`, `trigger`, `swipe`, `pinch`, `walk`, `act`, `waitForControl` (`Core.awaitValue`)

Drives a `Device` (`{ key, touch, gamepad, mouse?, move?, wheel?, stick?, trigger?, finger? }`; see [`Roblox.inputHost.device`](roblox-input.md#input-drivers)) with `Clock` (`{ now, sleep }`). `drag`/`swipe`/`pinch` interpolate in `steps` (default 8). `walk` returns `true` or `false, index, reason` on first non-arriving leg; `act(target, face, interact)` returns `false` if `face` refuses. Negative/nonfinite durations or missing device methods raise; errors propagate after release.

### `Scenario.input`

Source: [src/scenario/input.luau](../../src/scenario/input.luau).
`press(setDown, pause, seconds) -> ()` — presses, pauses, and releases (always attempts release on error; negative/nonfinite duration raises).

### `Scenario.contact`

Source: [src/scenario/contact.luau](../../src/scenario/contact.luau).
`observe<T>(onBegin, onEnd, act) -> (T, number, number)` — returns `act()` result plus begin/end event counts; disconnects both subscriptions on error.

### `Scenario.walkTraversal`

Source: [src/scenario/walk-traversal.luau](../../src/scenario/walk-traversal.luau).
`run<P, D>(context, options) -> (number, string)`; `travelSeconds(studs, speedStudsPerSecond, precisionRadius) -> number`

Steers `WalkContext` (`{ now, wait, sample, position, advance, steer, retry, release, replanAfterRetry?, destinationReached?, continuousSteering? }`) under `WalkOptions` (`{ precisionRadius, maxSeconds, tickWait, tolerance, arrivalPersistsAfterRelease? }`). Pulses inside `precisionRadius`, retries stalls, corrects one settled overshoot within 2s, and always calls `release`. Returns `(remaining, reason)` (`arrived`, `destination_reached`, `overshot`, `stalled`, `recovery_replan`, `settled_outside`, `timeout`).

### `Scenario.pathWalk`

Source: [src/scenario/path-walk.luau](../../src/scenario/path-walk.luau).
`run(context, options) -> PathWalkOutcome`

Walks a moving target via `PathWalkContext` (`{ now, position, target, path, leg }`) and `PathWalkOptions` (`{ tolerance, maxSeconds, budget?, standoff?, height? (8), drift? (tolerance), maxReplans? (4), maxUnreachable? (3) }`). Halves distance down to 8 studs on `timed_out`/`unreachable` paths. Returns `{ ok, reason, detail?, remaining, planned, allowedSeconds, seconds, legs, requests, shortened, replans }` (`arrived`, `unreachable`, `path_timed_out`, `out_of_time`, `walker_lost`, `target_lost`, or last leg reason). Invalid options raise.

### `Scenario.walkArrival`

Source: [src/scenario/walk-arrival.luau](../../src/scenario/walk-arrival.luau).
`begin`, `advance`, `reached`, `run`, `sidestepSign`, `steeringPoint`, `segmentRemaining`, `passedWaypoint`, `standoffPoint`, `slideStandoffClear`, `horizontalStandoffForSphere`, `arrivalVerticalDifference`, `footprintRadiusForSize`, `formatFailure`

Stall tracker (`STALL_PROGRESS_STUDS`, `STALL_WINDOW_SEC`, `MAX_RETRIES`, `SIDESTEP_SEC`, `STEERING_LOOKAHEAD_STUDS`, `PATH_AGENT_RADIUS_STUDS`, `PATH_WAYPOINT_TOLERANCE_STUDS`) and 2D horizontal arrival/standoff geometry. `advance` returns `{ kind ("continue"|"retry"|"fail"), state, retryIndex? }`. Nonpositive/nonfinite progress thresholds raise.

### `Scenario.cameraAim`

Source: [src/scenario/camera-aim.luau](../../src/scenario/camera-aim.luau).
`aimAtPoint`, `aimPitchAtPoint`, `aimWithRecovery`, `panInSteps`, `signedYawDelta`, `measuredResponse`, `restoreDrag`, `yawDegreesOfLook`, `bearingDegreesOfReach`, `pitchDegreesOfLook`, `elevationDegreesOfReach`

Calibrates pan response and steers camera into `DEAD_ZONE_DEGREES` while `holds()` stays true before deadline (`aimWithRecovery` retries `RECOVERY_ATTEMPTS` with `zoomOut`/`settle`). Angle helpers return degrees or `nil` for degenerate vectors; expired deadlines return `false`.

### `Scenario.guiActivation`

Source: [src/scenario/gui-activation.luau](../../src/scenario/gui-activation.luau).
`activationRoute(selected, isButton) -> "keyboard"|"pointer"|"refuse"`; `awaitCompletion(verify, now, pause, pollSeconds, timeoutSeconds) -> boolean`; `beforeSelection(completed, attached) -> "complete"|"select"|"retired"`; `needsPointerFallback(isButton, activated, completed) -> boolean`; `needsPointerRetry(completed, attached) -> boolean`; `fallbackAfterSettle(settled, pending) -> "complete"|"click"|"unsettled"`

Pure decision helpers for control activation; `needsPointerRetry` raises if detached before completion.

### `Scenario.control`

Source: [src/scenario/control.luau](../../src/scenario/control.luau).
`press(options) -> ControlOutcome`; `hold(options) -> ControlOutcome`; `mouse(device, clock) -> ControlPointer`; `touch(device, clock) -> ControlPointer`

Presses a `ControlTarget` (`{ see, reaches }`; see [`Roblox.guiTarget`](roblox-place.md#robloxguitarget)) or holds a prompt (`{ prompt, press, timing, marginSeconds? (0.2) }`) with `ControlTiming` (`{ clock, confirm, timeoutSeconds? (10), confirmSeconds? (3), stillSeconds? (0.1), pollSeconds? (0.05), attempts? (1) }`).
- Scrolls ancestors until visible (stops if scroll has no effect or reverses twice); re-checks `confirm` before every press (`already_confirmed` if already done).
- Returns `{ ok, reason, point?, presses, scrolls, seconds }` (`confirmed` is `ok`; failures: `unconfirmed`, `already_confirmed`, `absent`, `hidden`, `disabled`, `moving`, `covered`, `outside`). Invalid timing or missing mouse raises.

### `Scenario.frameSamples`

Source: [src/scenario/frame-samples.luau](../../src/scenario/frame-samples.luau).
`new(label, setupPhase) -> FrameChannel`; `observe(channel, dt, paused, phaseName, phaseStartedAt, startedAt, clockNow, threshold, cap) -> ()`

Collects per-frame deltas in seconds (never raises). Paused frames increment `heldSamples`; set `skipNext` after holds to skip the spanning delta. Frames above `threshold` are recorded up to `cap` (excess increments `longFrameDropped`).

### `Scenario.frameTiming`

Source: [src/scenario/frame-timing.luau](../../src/scenario/frame-timing.luau).
`summarize(values, elapsedSec) -> FrameSummary`; `sampleElapsed(values) -> number`; `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs) -> (report, wholeRoute?) -> Evaluation`

Computes `{ sampleCount, invalidSampleCount, elapsedSec, p50Ms, p95Ms, p99Ms, maxMs, over50MsCount, over50MsRatio }` (invalid/negative/NaN/inf deltas counted separately, never raise). Evaluator returns `{ ok, detail, signal, attribution ("none"|"workload"|"throttled"|"unmeasured"), environmentUnhealthy, renderFrameHealth }`; slow `setup` fails as `environment_unhealthy`.

### `Scenario.metrics`

Source: [src/scenario/metrics.luau](../../src/scenario/metrics.luau).
`reduce(values, threshold?)`; `reduceAll(series, thresholds?)`; `judge(name, summary, limit?)`; `report(summaries, limits?)`; `decode(summaries)`; `line(name, summary)`; `extract(detail)`; `format(rows)`; `PREFIX`; `FIELDS`

Reduces numeric series to `{ count, mean, p90, max, over, min, threshold? }` and judges against `MetricLimit` (`{ mean?, p90?, max?, over?, min?, count? (default 1) }`).
- `over` limits fail if reduced without a threshold; absent series fail even with `count = 0`; non-numeric samples fail all limits; legacy summaries without `min` fail only `min` limits.
- `report` emits `metric|name|count|mean|p90|max|over|min` lines; `extract` parses them back; `format` builds a Markdown table (or `nil`). Invalid limits, thresholds, or decoded summaries raise.

### `Scenario.checks`

Source: [src/scenario/checks.luau](../../src/scenario/checks.luau).
`define(declaration) -> DeclaredChecks`; `judge(declared, measurements, rows?) -> CheckVerdict`

Declares `{ limits?, reported? }` (`define` validates and freezes with sorted `names`; invalid/empty declarations raise) and judges metrics + `ReportedCheck` rows (`{ name, ok, detail? }`) without raising, returning `{ ok, rows, unreported, failures }`. Missing metrics, broken limits, missing/duplicate/unexpected/failed rows all fail.

### `Scenario.runRecord`

Source: [src/scenario/run-record.luau](../../src/scenario/run-record.luau).
`refusal(run: RunRecord) -> string?`; `passed(run: RunRecord) -> boolean`

Validates a `ScenarioReceipt` or parsed `run.json` (`{ status, ok, checks?, unreported?, unusable?, stage?, detail? }`). `refusal` returns a reason if `stage` is set, `status ~= "done"`, `unusable`/`unreported` is non-empty, or `ok` contradicts `checks`; `nil` means usable evidence (even if checks failed). `passed` requires usable evidence and `ok == true`.

## Session measurements

These modules measure plain values that the caller reads from the engine, so the same code runs in a place and in a specification. Points are `{ X, Y, Z }`, which a `Vector3` satisfies. Feed each series to [`Scenario.metrics`](#scenariometrics).

### `Scenario.hudMeasure`

Source: [src/scenario/hud-measure.luau](../../src/scenario/hud-measure.luau).
`measure(layout, { touch? (true) }?) -> HudReading`; `overlap(first, second)`; `overlapArea(first, second)`; `margin(inner, outer)`; `gap(first, second)`; `truncated(text, fits)`

`HudLayout` is `{ screen, safe?, keepClear?, elements ({ name, rect, parent?, interactive?, paints?, textSize?, textFits? }) }`. Pass only visible elements, with distinct names.
- `HudReading` is `{ series, overlaps, closest?, outside, truncated }`. The series are `hud_safe_margin_px`, `hud_keep_clear_px`, `hud_overlap_px`, `hud_text_px`, `touch_target_px` and `touch_gap_px`.
- Elements do not overlap or crowd their own ancestors. `margin` and `gap` are negative when a rectangle leaves its frame or two rectangles intersect.

### `Scenario.cameraClearance`

Source: [src/scenario/camera-clearance.luau](../../src/scenario/camera-clearance.luau).
`sight({ eye, subject, blocker }) -> SightReading`; `tracker(options?) -> CameraTracker`; `insideEllipsoid(point, radii)`; `ellipsoidEntry(origin, reach, radii) -> number?`; `boxEntry(origin, reach, half) -> number?`

- `sight` tests 25 points across the subject and returns `{ rays, hidden, share, blockers }`. `blocker(from, to)` names what hides one point.
- `tracker.push(at, distance, focusJump, free)` returns a correction when a free camera is pulled in abruptly. `summary()` returns `{ corrections, freeSeconds, perMinute }`. Samples out of time order raise.
- The entry helpers work in the space of the shape and return the fraction of `reach`, 0 from inside, or `nil`.

### `Scenario.frameTrace`

Source: [src/scenario/frame-trace.luau](../../src/scenario/frame-trace.luau).
`new(options?) -> FrameTrace`

Collects frame seconds by phase with [`Scenario.frameTiming`](#scenarioframetiming) summaries. `FrameTraceOptions` is `{ warmFrames? (60), hitchSeconds? (0.1), snapshotSeconds? (0.05), snapshot?, phase? ("route") }`.
- `observe(seconds, held?)` leaves out warm and held frames. `phase(name)` attributes the frames that follow.
- `finish()` returns `{ overall, phases, worst?, warm, held }`. Each reading is `{ summary, hitches, hitchesPerMinute }`. `snapshot()` describes the worst frame when it is slower than `snapshotSeconds`.

### `Scenario.footingContact`

Source: [src/scenario/footing-contact.luau](../../src/scenario/footing-contact.luau).
`gap(id, soles, groundBelow) -> FootingGap?`; `standing(rounds, { moveStuds? (0.3), minimumSamples? (3) }?) -> { FootingGap }`; `reduce(gaps, toleranceStuds, listed?) -> FootingReduction`

`gap` measures the lowest sole over its ground. `standing` takes the median of the rounds in which an actor stood still and drops actors that walked. `reduce` returns `{ ok, summary, worst }` over absolute gaps and fails when nothing was measured.

### `Scenario.rosterAudit`

Source: [src/scenario/roster-audit.luau](../../src/scenario/roster-audit.luau).
`audit(expected, observed) -> RosterReading`; `settle({ clock, timeoutSeconds, pollSeconds? }, read) -> RosterReading`

Compares expected actors (`{ id, content? }`) with observed ones (`{ id, content?, embodied, parts?, requiredParts?, standIns? }`). Findings carry `empty-roster`, `missing`, `not-embodied`, `wrong-content`, `parts-missing`, `stand-in`, `duplicate` or `unexpected`. `settle` reads again until the audit passes or the time ends, and returns the last reading.

### `Scenario.screenDriver`

Source: [src/scenario/screen-driver.luau](../../src/scenario/screen-driver.luau).
`new(options) -> ScreenDriver`

Drives named screens through [`Scenario.control`](#scenariocontrol). `ScreenOptions` is `{ target(name), pointer, clock, timeoutSeconds? (10), confirmSeconds?, pollSeconds?, attempts? }`. Build targets with [`Roblox.guiTarget`](roblox-place.md#robloxguitarget).
- `shown(name)`, `await(name, seconds?)`, `press(name, confirm)`, `open(control, screen)`, `close(control, screen)`.
- `settle(read, stillSeconds, seconds?)` waits until a layout text stops changing.
- `pages(read, limit)` presses `advance` until a page is `done`. It returns `{ ok, reason ("done"|"limit"|"timeout"|"stuck"), turned, control? }`.

### `Scenario.worldStage`

Source: [src/scenario/world-stage.luau](../../src/scenario/world-stage.luau).
`serve(verbs) -> handler`; `ready(options) -> Ready`; `guard(threads, seconds, body, pollSeconds?) -> Guarded`; `owner() -> StageOwner`; `harness(begin) -> { start, reset }`

- `serve` builds a server handler `(player, verb, subject, detail)` that raises for an undeclared verb. The caller authorizes players and keeps the handler out of live servers.
- `ready` waits for ordered conditions inside one `timeoutSeconds` and returns `{ ok, reached, missing?, detail?, seconds }`.
- `guard` runs `body` on a caller thread and returns `finished`, `failed` or `stalled`. A stalled body is cancelled, and `detail` holds its trace.
- `owner` releases owned work newest first, once, and returns every failure.
- `harness(begin)` calls `begin(runId, scenarioId, owner)` with a fresh owner on each `start(runId, scenarioId)`. Only `reset(runId)` for the active run can close it. A failed release prevents reuse. Both methods return the [shared Play](../scenarios.md#share-play-across-scenarios) acknowledgement on success.
