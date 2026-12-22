# Scenario API

`Scenario` holds the portable half of a recorded play session.

## Scenarios

A scenario drives one play session through named checkpoints and judges what it observed.
The `Scenario` root holds the portable parts. They run inside the place or in a plain Luau host and take every device, clock and instance operation from the caller.
`Lute.scenario` attaches to Studio, drives the checkpoints and writes the receipt.
The [scenario guide](../scenarios.md) walks through one complete run.

### `Scenario.readback`

Source: [src/scenario/readback.luau](../../src/scenario/readback.luau).

`write<N>(sink: ReadbackSink<N>, names: ReadbackNames, runId: string, payload: string?) -> N`

Returns: The folder that the sink created.

Failures: Sink errors propagate. Verify creates no instance itself.

Call it with a nil payload to arm a run, and again with the encoded result to publish it. It clears the completion value before it changes the run id or the payload and sets completion last, so a poll never reads a finished flag beside an older payload. The sink is `{ createFolder(name), writeString(folder, name, value), writeBool(folder, name, value) }`.

```luau
local folder = Scenario.readback.write(readbackSink, readbackNames, runId, nil)
Scenario.readback.write(readbackSink, readbackNames, runId, encodedResult)
```

### `Scenario.checkpoints`

Source: [src/scenario/checkpoints.luau](../../src/scenario/checkpoints.luau).

`new(options: CheckpointOptions) -> CheckpointEmitter`; `attributesOf(holder) -> CheckpointAttributes`; `FIELDS: CheckpointFields`

Returns: An emitter `{ hold, holding, released, unacknowledged, close }`. `hold(name, timeoutSeconds?)` pauses the scenario and returns `acknowledged`, `timed_out` or `closed`. `holding()` gives the held name or nil. `released()` gives `{ name, outcome }` for every finished hold, in order. `unacknowledged()` gives the names whose outcome was not `acknowledged`.

Failures: `hold` raises for an empty name, a name that this emitter already held, a hold inside another hold and a timeout that is not positive and finite. `new` raises for an invalid timeout or poll interval. An error from the clock, an attribute write or `onHold` raises after the release attempt, and the emitter can hold again.

This is the in-place half of the handshake that [`Lute.scenario.sources`](lute.md#lutescenario) polls. `hold` clears the acknowledgment, writes the checkpoint name and sets the state to held. It then waits until the acknowledgment equals that name. On every exit it writes the name to the last-checkpoint attribute and sets the state to running, so a driver that answers late finds the checkpoint released and not moved.
A released checkpoint is not a captured one. Only `acknowledged` means that the driver answered. Treat a `timed_out` hold in a driven run as a failure of that run.
`CheckpointOptions` is `{ attributes, clock, fields?, timeoutSeconds?, pollSeconds?, onHold?, onRelease? }`. `clock` is the `Clock` of the `Scenario` root, `{ now, sleep }`. `attributes` is `{ get(name), set(name, value) }`. `attributesOf(instance)` builds it from `GetAttribute` and `SetAttribute`. The timeout defaults to 30 seconds and the poll interval to 0.05 seconds.
`FIELDS` holds the default attribute names and the `held` and `running` states. Pass the same table to `Lute.scenario.sources`. A custom table may omit `RUNNING_STATE`, which defaults to `running`.
Run the emitter in the data model that the driver polls. [The place side](../scenarios.md#the-place-side) owns that rule.
After `close()`, `hold` returns `closed` without writing or waiting, so the same scenario can run outside a drive. Such a hold is still listed in `released()` and `unacknowledged()` with the outcome `closed`.

```luau
local emitter = Scenario.checkpoints.new {
    attributes = Scenario.checkpoints.attributesOf(runFolder),
    clock = waitOps,
}
local outcome = emitter.hold "entrance"
assert(outcome == "acknowledged", "no driver captured the entrance")
```

### `Scenario.route`

Source: [src/scenario/route.luau](../../src/scenario/route.luau).

`define<P>(waypoints: { Waypoint<P> }) -> Route<P>`; `run<P>(route: Route<P>, options: RouteOptions<P>) -> RouteResult`; `slice<P>(route: Route<P>, from: string?, to: string?) -> { Waypoint<P> }`; `traversal<P, Q, D>(contextFor: (Waypoint<P>, number) -> WalkContext<Q, D>, options: WalkOptions) -> (Waypoint<P>, number) -> (number, string)`; `ARRIVED: { [string]: boolean }`; `ACKNOWLEDGED: string`

Returns: `define` gives a frozen route. `run` gives `{ ok, legs, unacknowledged, stoppedAt?, reason? }`. Each leg is `{ name, index, distance, reason, arrived, checkpoint?, held? }`. `traversal` gives a leg function that walks with [`Scenario.walkTraversal`](#scenariowalktraversal).

Failures: `define` raises for an empty route, an empty or repeated waypoint name and a checkpoint name on two waypoints. `slice` and `run` raise for an unknown bound and for a `from` that comes after `to`. Leg and checkpoint errors propagate.

A `Waypoint` is `{ name, point, checkpoint? }`. The point has any type that your leg understands. Verify holds no registry of places.
`RouteOptions` is `{ leg, checkpoint?, from?, to?, onLeg? }`. `run` calls `leg(waypoint, index)` for each waypoint in order. The leg returns the remaining distance and a stop reason. A leg arrives when its reason is `arrived` or `destination_reached`. After an arrival at a waypoint with a checkpoint, `run` calls `checkpoint(name, waypoint)` and stores the outcome that it returns in `held`. Each checkpoint whose outcome is not `acknowledged` is listed in `unacknowledged`. `ok` reports the walk alone, so check both. The first leg that does not arrive stops the route and holds nothing. `from` and `to` run a named part and keep the route positions in `index`.
`traversal` takes the same options as `Scenario.walkTraversal.run`.

```luau
local route = Scenario.route.define {
    { name = "gate", point = gatePosition, checkpoint = "at-gate" },
    { name = "tower", point = towerPosition },
}
local result = Scenario.route.run(route, {
    leg = Scenario.route.traversal(walkContextFor, { precisionRadius = 3, maxSeconds = 20, tickWait = 0.1, tolerance = 1.5 }),
    checkpoint = function(name)
        return emitter.hold(name)
    end,
})
assert(result.ok and #result.unacknowledged == 0, result.reason)
```

### `Scenario.pixels`

Source: [src/scenario/pixels.luau](../../src/scenario/pixels.luau).

`measure(frame: PixelFrame, options: { region: Region?, stride: number? }?) -> PixelMeasurement`; `difference(before: PixelFrame, after: PixelFrame, options: { region: Region?, stride: number?, tolerance: number? }?) -> PixelDifference`; `luminance(r: number, g: number, b: number) -> number`; `contrastRatio(first: number, second: number) -> number`; `chroma(r: number, g: number, b: number) -> number`; `saturation(r: number, g: number, b: number) -> number`

Returns: `measure` gives `{ samples, luma, contrast, chroma, saturation, color }`. `luma` is `{ mean, min, max, p05, p50, p95 }`. `contrast` is `{ rms, michelson, ratio }`. `chroma` and `saturation` are `{ mean, max }`. `color` is the mean `{ r, g, b }` from 0 to 1. `difference` gives `{ samples, mean, max, changed, changedFraction }` over the absolute luminance change of each pixel.

Failures: A width or height that is not a positive integer, a channel count other than 3 or 4 and data of the wrong length raise. So do a table value outside 0 to 255, a region outside the frame, a stride below 1, frames of different sizes and a negative tolerance.

A `PixelFrame` is `{ width, height, channels, data }` with 8-bit values in row order, red first. `data` is a `buffer` or an array of numbers. A fourth channel is skipped.
`luminance` is relative luminance from 0 to 1, with the sRGB transfer curve and the weights 0.2126, 0.7152 and 0.0722. `contrastRatio` takes two luminances and gives `(lighter + 0.05) / (darker + 0.05)`. `contrast.ratio` applies it to the 95th and 5th percentile, `rms` is the standard deviation and `michelson` is `(max - min) / (max + min)`. `chroma` is the channel spread and `saturation` is that spread over the largest channel.
`changed` counts pixels whose luminance moved by more than `tolerance`, which defaults to 0. `stride` samples every nth pixel in both directions.
These functions return measurements only. Your scenario sets the limits, for example with [`Scenario.metrics`](#scenariometrics). Verify decodes no image file. Supply decoded pixels, such as an engine pixel buffer.

```luau
local measured = Scenario.pixels.measure { width = 2, height = 1, channels = 3, data = { 255, 255, 255, 0, 0, 0 } }
assert(measured.luma.max > 0.99 and measured.contrast.ratio > 20)
```

### `Scenario.motion`

Source: [src/scenario/motion.luau](../../src/scenario/motion.luau).

`range(points: { Point3 }) -> MotionRange`; `span(values: { number }) -> { samples: number, min: number, max: number, range: number }`; `smoothness(samples: { MotionSample }) -> MotionSmoothness`; `footSlide(samples: { MotionContact }) -> FootSlide`

Returns: `range` gives `{ samples, min, max, extent, travel, displacement }`, where `travel` is the path length and `displacement` is the distance from the first point to the last. `smoothness` gives `{ samples, duration, speed, acceleration, jerk }`. Each of the three is `{ samples, mean, max, rms }` over vector magnitudes. `footSlide` gives `{ samples, plantedSamples, plantedSeconds, contacts, slide, maxContactSlide, maxStep, lift }`.

Failures: A nonfinite coordinate, value or time raises. Sample times that do not strictly increase raise. Empty inputs return zeros.

A `MotionSample` is `{ time, position }` and a `MotionContact` adds `planted`. Positions use `X`, `Y` and `Z`, with `Y` up. Sample one joint, such as a foot or a hand, at each frame of a clip.
`smoothness` takes finite differences between consecutive samples, so uneven sample times are allowed. Constant velocity gives zero acceleration and jerk.
`footSlide` sums horizontal movement between consecutive planted samples. A contact is one unbroken planted run. `slide` and `maxContactSlide` are accumulated path lengths, not net displacement, so a foot that jitters in place still adds up. `maxContactSlide` is the largest such sum within one contact and `maxStep` the largest single horizontal step. `lift` is the largest vertical change between two consecutive planted samples, not the total rise of a contact. The caller decides when a foot counts as planted.
The units are the caller's units. Verify sets no limit on any of these values.

```luau
local slide = Scenario.motion.footSlide(footSamples)
local smooth = Scenario.motion.smoothness(handSamples)
print(slide.maxContactSlide, smooth.jerk.rms)
```

### `Scenario.inputLog`

Source: [src/scenario/input-log.luau](../../src/scenario/input-log.luau).

`decode(source: string, decodeJson: (string) -> unknown) -> { InputEvent }`; `encode(events: { InputEvent }, encodeJson: (unknown) -> string) -> string`; `validate(events: { InputEvent }) -> { InputEvent }`; `replay(events: { InputEvent }, device: Device, clock: { now, sleep }, options: InputReplayOptions?) -> InputReplay`; `recorder(device: Device, now: () -> number) -> InputRecorder`; `FORMAT: string`; `VERSION: number`

Returns: `decode` and `validate` give checked events. `encode` gives the log text. `replay` gives `{ dispatched, marks, released, seconds }`. `recorder` gives `{ device, mark, events }`.

Failures: `decode` raises for a missing header, another version, a line that is not a JSON object, an unknown kind, a missing or mistyped field and a time that goes backwards. Each message names the line. `replay` raises for a speed that is not positive and finite. A device error raises after every held input is released.

The format is line-delimited JSON. Lines end with a line feed, a carriage return and line feed, or a bare carriage return, and blank lines are skipped but counted. The first line is the header `{"format":"verify-input-log","version":1}`. Each later line is one event with `t`, the seconds since the start of the log, and a `kind`.

| Kind | Fields | Meaning |
| --- | --- | --- |
| `key` | `code`, `down` | A keyboard key by key code name. |
| `gamepad` | `button`, `down` | A controller button by key code name. |
| `touch` | `x`, `y`, `down` | One touch in screen pixels. |
| `mark` | `name` | A label, such as a checkpoint. It sends no input. |

Version 1 covers exactly what the `Scenario.player` device can send: key presses, controller buttons and one touch point. It has no mouse buttons or movement, no analog stick or trigger values, no second touch and no text input, because that device has no call for them.
A reader refuses a version that it does not know. A later version keeps the header line, raises `version` and may add kinds or fields. When the device contract gains an input, the format gains a version with it.
`replay` sleeps until each event is due and sends it to the [`Scenario.player`](#scenarioplayer) device. `speed` divides the times. `onMark(name, t)` runs at each mark. Inputs that the log leaves down are released in reverse order when the replay ends, and their names are in `released`.
`recorder` wraps a device. It forwards each call and records it with the elapsed time, so a scenario can save the inputs that it sent.
To replay into a booted place, bind the device to your input host, take `now` from `engine.environment.scheduler.clock` and step the runtime in `sleep`. A replay repeats inputs, not outcomes. It proves nothing about a build whose timing or layout changed.

```luau
local events = Scenario.inputLog.decode(logText, decodeJson)
local replay = Scenario.inputLog.replay(events, device, waitOps)
assert(#replay.released == 0, "the log ended with inputs held")
```

### `Scenario.player`

Source: [src/scenario/player.luau](../../src/scenario/player.luau).

`keyboard(device, code: string, clock: Clock, seconds: number) -> ()`; `gamepad(device, button: string, clock: Clock, seconds: number) -> ()`; `tap(device, x: number, y: number, clock: Clock, seconds: number) -> ()`; `walk<P>(points: { P }, leg: (P) -> (number, string)) -> (boolean, number?, string?)`; `act<T>(target: T, face: (T) -> boolean, interact: (T) -> ()) -> boolean`; `waitForControl`

Returns: The press functions return no value. `walk` returns true, or false with the index and stop reason of the first leg that ended with a reason other than `arrived` or `destination_reached`. `act` returns false without interacting when `face` refuses. `waitForControl` is [`Core.awaitValue`](core.md#coreawaitvalue).

Failures: A device or clock error propagates after the release attempt. A negative or nonfinite duration raises.

`Device` is `{ key(code, down), touch(x, y, down), gamepad(button, down) }`. Each function needs only the member it calls. `Clock` supplies `now` and `sleep`. Bind them to the host's virtual input and scheduler.

```luau
Scenario.player.keyboard(device, "E", waitOps, 0.05)
local reached, index, reason = Scenario.player.walk(points, walkLeg)
```

### `Scenario.input`

Source: [src/scenario/input.luau](../../src/scenario/input.luau).

`press(setDown: (boolean) -> (), pause: (number) -> (), seconds: number) -> ()`

Returns: No value after one press, pause and release.

Failures: A negative or nonfinite duration raises before the press. A press or pause error raises after the release attempt and includes a release failure when there is one.

```luau
Scenario.input.press(setButton, waitOps.sleep, 0.1)
```

### `Scenario.contact`

Source: [src/scenario/contact.luau](../../src/scenario/contact.luau).

`observe<T>(onBegin: Subscribe, onEnd: Subscribe, act: () -> T) -> (T, number, number)`

Returns: The result of `act` and the counts of begin and end events that fired while it ran.

Failures: An error from `act` or from either disconnect raises after both subscriptions are released.

A `Subscribe` function takes a listener and returns its disconnect function. Wrap a tap with it when a proof needs real contact events and not only a sent input.

```luau
local _, began, ended = Scenario.contact.observe(onTouchBegan, onTouchEnded, tapControl)
```

### `Scenario.walkTraversal`

Source: [src/scenario/walk-traversal.luau](../../src/scenario/walk-traversal.luau).

`run<P, D>(context: WalkContext<P, D>, options: WalkOptions) -> (number, string)`; `travelSeconds(studs: number, speedStudsPerSecond: number, precisionRadius: number) -> number`

Returns: `run` gives the remaining distance and a stop reason: `arrived`, `destination_reached`, `overshot`, `stalled`, `recovery_replan`, `settled_outside` or `timeout`. `travelSeconds` estimates the time for a leg, with pulsed steering inside the precision radius.

Failures: A context error raises after `release` runs. A cleanup failure is appended to the first error. Invalid distances, speeds and precision radii raise.

`WalkOptions` is `{ precisionRadius, maxSeconds, tickWait, tolerance, arrivalPersistsAfterRelease? }`. `WalkContext` is `{ now, wait, sample, position, advance, steer, retry, release, replanAfterRetry?, destinationReached?, continuousSteering? }`. `sample()` returns `{ position, direction, distance, pulse?, overshot? }` or nil. `run` steers on each sample and asks `retry(direction, index)` after a stall. Inside the precision radius it pulses short presses and lets the walker settle. It releases on every exit and corrects one settled overshoot within two seconds.

```luau
local remaining, reason = Scenario.walkTraversal.run(walkContext, {
    precisionRadius = 3,
    maxSeconds = 20,
    tickWait = 0.1,
    tolerance = 1.5,
})
```

### `Scenario.walkArrival`

Source: [src/scenario/walk-arrival.luau](../../src/scenario/walk-arrival.luau).

`begin(initialDistanceStuds: number) -> WalkTracker`; `advance(state: WalkTracker, elapsedSec: number, distanceStuds: number, progressStuds: number?) -> Verdict`; `reached(distanceStuds: number, toleranceStuds: number) -> boolean`; `run(stepper: () -> number, sidestep: (sign: number) -> (), toleranceStuds: number, nowSec: () -> number) -> (number, number)`; `sidestepSign(retryIndex: number) -> number`; `steeringPoint(start: Point3, destination: Point3, here: Point3) -> Point3`; `segmentRemaining(start: Point3, destination: Point3, here: Point3, corridorRadiusStuds: number) -> (number, boolean)`; `passedWaypoint(waypointX: number, waypointZ: number, hereX: number, hereZ: number) -> boolean`; `standoffPoint(npcPosition: Point3, facingFrom: Point3, standoffDistanceStuds: number) -> Point3`; `slideStandoffClear(standoffPosition: Point3, npcPosition: Point3, obstacles: { Obstacle }, stepDegrees: number?) -> Point3?`; `horizontalStandoffForSphere(promptRangeStuds: number, marginStuds: number, verticalDifferenceStuds: number, explicitStandoffDistanceStuds: number?) -> number?`; `arrivalVerticalDifference(walkerY: number, walkerFloorY: number?, npcY: number, npcFloorY: number?) -> number`; `footprintRadiusForSize(sizeX: number, sizeZ: number) -> number`; `formatFailure(label: string, remainingStuds: number) -> string`

Returns: `advance` gives `{ kind, state, retryIndex? }`, where `kind` is `continue`, `retry` or `fail`. `run` gives the final distance and the retries used. The geometry functions give points and distances on the horizontal plane.

Failures: A progress threshold that is not positive and finite raises.

The tracker asks for a retry when the distance falls by less than `STALL_PROGRESS_STUDS` within `STALL_WINDOW_SEC`, and fails after `MAX_RETRIES`. The module also exports `SIDESTEP_SEC`, `STEERING_LOOKAHEAD_STUDS`, `PATH_AGENT_RADIUS_STUDS` and `PATH_WAYPOINT_TOLERANCE_STUDS`.

```luau
local tracker = Scenario.walkArrival.begin(12)
local verdict = Scenario.walkArrival.advance(tracker, 3, 12)
assert(verdict.kind == "retry")
```

### `Scenario.cameraAim`

Source: [src/scenario/camera-aim.luau](../../src/scenario/camera-aim.luau).

`aimAtPoint(context: AimContext, label: string) -> boolean`; `aimPitchAtPoint(context: AimPitchContext, label: string) -> boolean`; `aimWithRecovery(recovery: Recovery, record: ((string) -> ())?) -> boolean`; `panInSteps(context: AimPanContext, units: number) -> ()`; `signedYawDelta(fromDegrees: number, toDegrees: number) -> number`; `measuredResponse(deltaDegrees: number?, pixels: number, fallbackPerPixel: number) -> number`; `restoreDrag(deltaDegrees: number, degreesPerPixel: number, pass: number) -> number?`; `yawDegreesOfLook(lookX: number, lookZ: number) -> number?`; `bearingDegreesOfReach(reachX: number, reachZ: number, fallback: number?) -> number?`; `pitchDegreesOfLook(lookX: number, lookY: number, lookZ: number) -> number?`; `elevationDegreesOfReach(reachX: number, reachY: number, reachZ: number, fallback: number?) -> number?`

Returns: The aim functions return whether the camera rests on the target before the deadline while `holds()` stays true. The angle functions return degrees, or nil for a direction too short to measure.

Failures: Context errors propagate. An expired deadline returns false.

`AimContext` is `{ holds, pan, wait, yawDegrees, bearingDegrees, deadline?, clock?, log? }`. The pitch context reads `pitchDegrees` and `elevationDegrees` instead. The aim calibrates one pan against the angle it observes, then pans in bounded passes until the camera rests inside `DEAD_ZONE_DEGREES`. `aimWithRecovery` retries `RECOVERY_ATTEMPTS` times and calls `zoomOut` and `settle` between attempts. The step, pass, rest and calibration constants are exported by name.

```luau
assert(Scenario.cameraAim.signedYawDelta(179, -179) == 2)
local aimed = Scenario.cameraAim.aimAtPoint(aimContext, "display")
```

### `Scenario.guiActivation`

Source: [src/scenario/gui-activation.luau](../../src/scenario/gui-activation.luau).

`activationRoute(selected: boolean, isButton: boolean) -> "keyboard" | "pointer" | "refuse"`; `awaitCompletion(verify: () -> boolean, now: () -> number, pause: (number) -> (), pollSeconds: number, timeoutSeconds: number) -> boolean`; `beforeSelection(completed: boolean, attached: boolean) -> "complete" | "select" | "retired"`; `needsPointerFallback(isButton: boolean, activated: boolean, completed: boolean) -> boolean`; `needsPointerRetry(completed: boolean, attached: boolean) -> boolean`; `fallbackAfterSettle(settled: boolean, pending: boolean) -> "complete" | "click" | "unsettled"`

Returns: The next step of a control activation as a plain decision. `awaitCompletion` returns whether `verify` passed before the timeout.

Failures: `needsPointerRetry` raises when the control left the tree before its expected outcome.

These functions hold the decisions only. The caller selects, presses and clicks with its own input host.

```luau
local route = Scenario.guiActivation.activationRoute(isSelected, isButton)
```

### `Scenario.frameSamples`

Source: [src/scenario/frame-samples.luau](../../src/scenario/frame-samples.luau).

`new(label: string, setupPhase: string) -> FrameChannel`; `observe(channel: FrameChannel, dt: number, paused: boolean, phaseName: string, phaseStartedAt: number, startedAt: number, clockNow: () -> number, threshold: number, cap: number) -> ()`

Returns: A channel `{ label, samples, phaseSamples, longFrames, longFrameDropped, heldSamples, skipNext }`. `observe` returns no value.

Failures: It never raises. Invalid deltas are kept as samples and never recorded as long frames.

Call `observe` once per frame with the delta in seconds. A paused frame is counted in `heldSamples` and left out of the samples. Set `skipNext` when a hold ends, so the interval that spans the hold is also left out. Frames longer than `threshold` seconds are kept up to `cap`. Later ones only raise `longFrameDropped`.

```luau
local channel = Scenario.frameSamples.new("render", "setup")
Scenario.frameSamples.observe(channel, frameDelta, isHeld, phaseName, phaseStartedAt, startedAt, now, 0.05, 20)
```

### `Scenario.frameTiming`

Source: [src/scenario/frame-timing.luau](../../src/scenario/frame-timing.luau).

`summarize(values: { number }, elapsedSec: number) -> FrameSummary`; `sampleElapsed(values: { number }) -> number`; `configure(measuredPhases: { string }, durationPhases: { string }, minimumDuration: number, p95LimitMs: number) -> (report: FrameReport, wholeRoute: boolean?) -> Evaluation`

Returns: `summarize` gives `{ sampleCount, invalidSampleCount, elapsedSec, p50Ms, p95Ms, p99Ms, maxMs, over50MsCount, over50MsRatio }` from deltas in seconds. `configure` gives an evaluator. Its `Evaluation` is `{ ok, detail, signal, attribution, environmentUnhealthy, renderFrameHealth }` plus the limits it applied.

Failures: Bad samples never raise. Negative, NaN and infinite deltas count as invalid samples and leave the percentiles.

A `FrameReport` is a summary with `signal`, per-phase summaries, long frames and optional `render` and `work` reports. The evaluator checks each measured phase against the caller's p95 limit and against fixed sample-count, p99, maximum and long-frame ratio limits. It returns them in the evaluation. `attribution` is `none`, `workload`, `throttled` or `unmeasured`. A slow `setup` phase reports `environment_unhealthy` and fails the run whatever the other phases measured.

```luau
local summary = Scenario.frameTiming.summarize(frameDeltas, Scenario.frameTiming.sampleElapsed(frameDeltas))
local evaluate = Scenario.frameTiming.configure({ "tour" }, { "tour" }, 2, 33)
```

### `Scenario.metrics`

Source: [src/scenario/metrics.luau](../../src/scenario/metrics.luau).

`reduce(values: { number }, threshold: number?) -> MetricSummary`; `reduceAll(series: { [string]: { number } }, thresholds: { [string]: number }?) -> { [string]: MetricSummary }`; `judge(name: string, summary: MetricSummary, bar: MetricBar?) -> (boolean, string?)`; `report(summaries: unknown, bars: { [string]: MetricBar }?) -> { lines: { string }, ok: boolean, failures: { string } }`; `line(name: string, summary: MetricSummary) -> string`; `extract(detail: unknown) -> { string }`; `format(rows: { { check: string, lines: { string } } }) -> string?`; `PREFIX: string`; `FIELDS: { string }`

Returns: `reduce` gives `{ count, mean, p90, max, over }`, where `over` counts values above the optional threshold. `report` gives one `metric|name|count|mean|p90|max|over` line per series and the failures against the caller's bars. `format` gives a Markdown table, or nil without rows.

Failures: A series never raises. An empty series reduces to zeros. `report` skips malformed summaries and fails a bar whose series was not measured.

A `MetricBar` is `{ mean?, p90?, max?, over? }`. Verify sets no bar. `extract` reads metric lines back out of a detail string, so a host can carry them through console output.

```luau
local summaries = Scenario.metrics.reduceAll({ settle = { 0.2, 0.4 } }, { settle = 0.3 })
local judged = Scenario.metrics.report(summaries, { settle = { max = 0.5 } })
assert(judged.ok, table.concat(judged.failures, "\n"))
```
