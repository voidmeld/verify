# Scenario API

`Scenario` holds the portable half of a recorded play session.

## Scenarios

A scenario drives one play session through named checkpoints and judges what it observed.
The `Scenario` root holds the portable parts. They run inside the place or in a plain Luau host and take every device, clock and instance operation from the caller.
`Lute.scenario` attaches to Studio, drives the checkpoints and writes the receipt.
The [scenario guide](../scenarios.md) walks through one complete run.

### `Scenario.readback`

Source: [src/scenario/readback.luau](../../src/scenario/readback.luau).

`write<N>(sink: ReadbackSink<N>, names: ReadbackNames, runId: string, payload: string?) -> N`; `instances<N>(create: (className: string, parent: nil) -> N, parent: N) -> ReadbackSink<N>`

Returns: `write` gives the folder that the sink created. `instances` gives a sink that keeps one folder of values under `parent`.

Failures: Sink errors propagate. The sink of `instances` raises when an object of another class has one of the names.

Call it with a nil payload to arm a run, and again with the encoded result to publish it. It clears the completion value before it changes the run id or the payload and sets completion last, so a poll never reads a finished flag beside an older payload. In a place, build the sink from `Instance.new`. A sink of your own is `{ createFolder(name), writeString(folder, name, value), writeBool(folder, name, value) }`.

```luau
local readbackSink = Scenario.readback.instances(Instance.new, ReplicatedStorage)
local folder = Scenario.readback.write(readbackSink, readbackNames, runId, nil)
Scenario.readback.write(readbackSink, readbackNames, runId, encodedResult)
```

### `Scenario.checkpoints`

Source: [src/scenario/checkpoints.luau](../../src/scenario/checkpoints.luau).

`new(options: CheckpointOptions) -> CheckpointEmitter`; `attributesOf(holder) -> CheckpointAttributes`; `FIELDS: CheckpointFields`

Returns: An emitter `{ hold, holding, released, unacknowledged, activeNow, close }`. `hold(name, timeoutSeconds?)` pauses the scenario and returns `acknowledged`, `timed_out` or `closed`. `holding()` gives the held name or nil. `released()` gives `{ name, outcome }` for every finished hold, in order. `unacknowledged()` gives the names whose outcome was not `acknowledged`.

Failures: `hold` raises for an empty name, a name that this emitter already held, a hold inside another hold and a timeout that is not positive and finite. `new` raises for an invalid timeout or poll interval. An error from the clock, an attribute write or `onHold` raises after the release attempt, and the emitter can hold again. The emitter also writes that error to the failure attribute, and the driver then ends the run with it.

This is the in-place half of the handshake that [`Lute.scenario.sources`](lute.md#lutescenario) polls. `hold` clears the acknowledgment and calls `onHold(name)`. Only then does it write the checkpoint name and set the state to held, so a frame never shows a scene that `onHold` is still preparing. It then waits until the acknowledgment equals that name. On every exit it writes the name to the last-checkpoint attribute and sets the state to running, so a driver that answers late finds the checkpoint released and not moved.
A released checkpoint is not a captured one. Only `acknowledged` means that the driver answered. Treat a `timed_out` hold in a driven run as a failure of that run.
`CheckpointOptions` is `{ attributes, clock, fields?, timeoutSeconds?, pollSeconds?, onHold?, onRelease? }`. `clock` is the `Clock` of the `Scenario` root, `{ now, sleep }`, for example `os.clock` and `task.wait`. `attributes` is `{ get(name), set(name, value) }`. `attributesOf(instance)` builds it from `GetAttribute` and `SetAttribute`. The timeout defaults to 30 seconds and the poll interval to 0.05 seconds.
`FIELDS` holds the default attribute names and the `held` and `running` states. Pass the same table to `Lute.scenario.sources`. A custom table may omit `RUNNING_STATE`, `FAILURE_ATTRIBUTE` and `HOLD_ATTRIBUTE`, which then take their defaults. `new` clears the checkpoint, last-checkpoint, hold and failure attributes that an earlier run left.
Each hold also writes its name to a numbered attribute, `HOLD_ATTRIBUTE` followed by 1, 2 and so on. A driver therefore learns of a hold that began and ended between two polls. For an emitter of your own that writes no numbered attributes, the poll reports only the last checkpoint.
Run the emitter in the data model that the driver polls. [The place side](../scenarios.md#the-place-side) owns that rule.
`activeNow()` is the clock without the time spent in holds, `onHold` and `onRelease` included. It stands still during a hold. Use it to time what the scenario does, so that a slow capture does not lengthen a measurement.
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

The format is line-delimited JSON. Lines end with a line feed, a carriage return and line feed, or a bare carriage return, and blank lines are skipped but counted. The first line is the header `{"format":"verify-input-log","version":2}`. Each later line is one event with `t`, the seconds since the start of the log, and a `kind`.

| Kind | Fields | Meaning |
| --- | --- | --- |
| `key` | `code`, `down` | A keyboard key by key code name. |
| `gamepad` | `button`, `down` | A controller button by key code name. |
| `touch` | `x`, `y`, `down` | One touch in screen pixels. |
| `mark` | `name` | A label, such as a checkpoint. It sends no input. |
| `mouse` | `button`, `x`, `y`, `down` | A `left`, `right` or `middle` button. Version 2. |
| `move` | `x`, `y` | A mouse move. Version 2. |
| `wheel` | `x`, `y`, `delta` | Wheel notches. Version 2. |
| `stick` | `stick`, `x`, `y` | A stick, each axis from -1 to 1. Version 2. |
| `trigger` | `trigger`, `value` | A trigger, from 0 to 1. Version 2. |
| `finger` | `id`, `x`, `y`, `phase` | One of several touches, with phase `begin`, `move` or `end`. Version 2. |

The reader reads versions 1 and 2, and `VERSION` is the newest. `encode` writes version 1 when every event is a version 1 kind, so older readers and stored logs keep working. A version 1 log that holds a version 2 kind raises.
Text input has no kind, because the device has no call for it. A later version keeps the header line, raises `version` and may add kinds or fields.
`replay` sleeps until each event is due and sends it to the [`Scenario.player`](#scenarioplayer) device. A log that needs a device call which the device lacks raises before any input is sent. `speed` divides the times. `onMark(name, t)` runs at each mark. Inputs that the log leaves down are released in reverse order when the replay ends, and their names are in `released`.
`recorder` wraps a device. It forwards each call and records it with the elapsed time, so a scenario can save the inputs that it sent.
To replay into a booted place, bind the device to your input host, take `now` from `engine.environment.scheduler.clock` and step the runtime in `sleep`. A replay repeats inputs, not outcomes. It proves nothing about a build whose timing or layout changed.

```luau
local events = Scenario.inputLog.decode(logText, decodeJson)
local replay = Scenario.inputLog.replay(events, device, waitOps)
assert(#replay.released == 0, "the log ended with inputs held")
```

### `Scenario.player`

Source: [src/scenario/player.luau](../../src/scenario/player.luau).

`keyboard(device, code: string, clock: Clock, seconds: number) -> ()`; `gamepad(device, button: string, clock: Clock, seconds: number) -> ()`; `tap(device, x: number, y: number, clock: Clock, seconds: number) -> ()`; `click(device, button, at: Point, clock, seconds)`; `drag(device, button, from: Point, to: Point, clock, seconds, steps: number?)`; `scroll(device, at: Point, notches: number, clock, interval)`; `stick(device, name, tilt: Point, clock, seconds)`; `trigger(device, name, value: number, clock, seconds)`; `swipe(device, from: Point, to: Point, clock, seconds, steps: number?)`; `pinch(device, center: Point, fromGap: number, toGap: number, clock, seconds, steps: number?)`; `walk<P>(points: { P }, leg: (P) -> (number, string)) -> (boolean, number?, string?)`; `act<T>(target: T, face: (T) -> boolean, interact: (T) -> ()) -> boolean`; `waitForControl`

Returns: The press functions return no value. `walk` returns true, or false with the index and stop reason of the first leg that ended with a reason other than `arrived` or `destination_reached`. `act` returns false without interacting when `face` refuses. `waitForControl` is [`Core.awaitValue`](core.md#coreawaitvalue).

Failures: A device or clock error propagates after the release attempt. A negative or nonfinite duration raises. A function whose device member is missing raises with its name.

`Device` is `{ key(code, down), touch(x, y, down), gamepad(button, down), mouse?(button, x, y, down), move?(x, y), wheel?(x, y, delta), stick?(name, x, y), trigger?(name, value), finger?(id, x, y, phase) }`. [`Roblox.inputHost.device`](roblox-fakes.md#input-drivers) builds a complete one. A `Point` is `{ x, y }` in screen pixels, or a stick position for `stick`. `drag`, `swipe` and `pinch` move in `steps` equal parts, 8 by default. Each function needs only the member it calls. `Clock` supplies `now` and `sleep`. Bind them to the host's virtual input and scheduler.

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

### `Scenario.pathWalk`

Source: [src/scenario/path-walk.luau](../../src/scenario/path-walk.luau).

`run(context: PathWalkContext, options: PathWalkOptions) -> PathWalkOutcome`

Returns: `run` gives `{ ok, reason, detail?, remaining, planned, allowedSeconds, seconds, legs, requests, shortened, replans }`. `remaining` and `planned` are studs.

Failures: `run` raises for a tolerance or time that is not positive, a negative stand-off, height, drift or budget and a `maxUnreachable` that is not a positive whole number. Anything that stops the walk is a `reason`.

`PathWalkContext` is `{ now, position, target, path, leg }`. `position()` and `target()` return a `Point3` or nil, and the target may move.
`path(from, to, seconds)` returns a `PathAnswer`, `{ status, steps?, detail? }`, with the status `ok`, `unreachable` or `timed_out`. A `PathStep` is `{ point, action? }`.
`leg(request)` walks one step and returns the distance and reason of [`walkTraversal`](#scenariowalktraversal). A `PathLeg` is `{ start, point, action?, index, final, seconds }`.
`PathWalkOptions` is `{ tolerance, maxSeconds, budget?, standoff?, height?, drift?, maxReplans?, maxUnreachable? }`. `budget(studs)` returns the seconds that the first planned path may take. `height` is the vertical distance that still counts as arrived, 8 studs by default. `drift` is how far the target may move before a new plan, and defaults to the tolerance. `maxReplans` defaults to 4.
A path that is `timed_out` or `unreachable` leads to a request for half the distance, down to 8 studs. `shortened` counts these requests. `maxUnreachable` is how often the target itself may be `unreachable` before the walk ends with that reason. It defaults to 3, and 1 never shortens for it. An `unreachable` answer to a shortened request, for example for a point in a wall, does not count and leads to a shorter one.
A walk that arrives after its time is `out_of_time`.
`reason` is `arrived`, `unreachable`, `path_timed_out`, `out_of_time`, `walker_lost`, `target_lost` or the reason of the leg that used the last replan.

```luau
local outcome = Scenario.pathWalk.run({
    now = os.clock,
    position = readRootPosition,
    target = readKeeperPosition,
    path = computePath,
    leg = function(leg)
        return Scenario.walkTraversal.run(contextToward(leg), walkOptions(leg.seconds))
    end,
}, { tolerance = 1, standoff = 6, maxSeconds = 60 })
assert(outcome.ok, outcome.reason)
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

### `Scenario.control`

Source: [src/scenario/control.luau](../../src/scenario/control.luau).

`press(options: ControlPressOptions) -> ControlOutcome`; `hold(options: ControlHoldOptions) -> ControlOutcome`; `mouse(device: ControlMouseDevice, clock: Clock) -> ControlPointer`; `touch(device: ControlTouchDevice, clock: Clock) -> ControlPointer`

Returns: `press` and `hold` give `{ ok, reason, point?, presses, scrolls, seconds }`. `mouse` and `touch` give a pointer that presses and scrolls with that device.

Failures: `press` and `hold` raise for a negative time, a poll interval of zero and a number of attempts that is not a positive whole number. `mouse` raises for a device without a mouse. A control that cannot be used is a `reason`.

`ControlPressOptions` is `{ target, pointer, timing, holdSeconds? }`. A `ControlTarget` is `{ see, reaches }`: `see()` returns a `ControlSeen` or nil, and `reaches(point)` says whether a press there goes to the control. [`Roblox.guiTarget`](roblox-place.md#robloxguitarget) builds one from a GuiObject.
`ControlSeen` is `{ rect, shown?, visible, enabled, scroll? }`. `shown` is the part that nothing clips and `scroll` is the area of the scrolling ancestor.
A `ControlPointer` is `{ press, scroll? }`. `scroll(area, toward)` scrolls once `up`, `down`, `left` or `right`. `press` stops scrolling when a scroll moves nothing or when it would have to turn back a second time.
`ControlHoldOptions` is `{ prompt, press, timing, marginSeconds? }`. `prompt()` returns `{ shown, holdSeconds }` or nil, and `press(seconds)` holds the key or the touch. The margin, 0.2 seconds by default, is added to the hold.
`ControlTiming` is `{ clock, confirm, timeoutSeconds?, confirmSeconds?, stillSeconds?, pollSeconds?, attempts? }`. The defaults are 10, 3, 0.1 and 0.05 seconds and one attempt.
`reason` is `confirmed`, `unconfirmed`, `already_confirmed`, `absent`, `hidden`, `disabled`, `moving`, `covered` or `outside`. Only `confirmed` is `ok`.
`confirm` runs again just before every press. An effect that came by itself gives `already_confirmed` and no press. An effect that an earlier attempt caused late gives `confirmed` and no further press.

```luau
local outcome = Scenario.control.press {
    target = Roblox.guiTarget.of(findBuyButton, { playerGui = playerGui, guiService = guiService }),
    pointer = Scenario.control.mouse(device, clock),
    timing = { clock = clock, confirm = shopIsOpen },
}
assert(outcome.ok, outcome.reason)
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

`reduce(values: { read [number]: number }, threshold: number?) -> MetricSummary`; `reduceAll(series: { read [string]: { read [number]: number } }, thresholds: { read [string]: number }?) -> { [string]: MetricSummary }`; `judge(name: string, summary: MetricSummary, limit: MetricLimit?) -> (boolean, string?)`; `report(summaries: unknown, limits: CheckLimits?) -> { lines: { string }, ok: boolean, failures: { string } }`; `decode(summaries: unknown) -> { [string]: MetricSummary }`; `line(name: string, summary: MetricSummary) -> string`; `extract(detail: unknown) -> { string }`; `format(rows: { { check: string, lines: { string } } }) -> string?`; `PREFIX: string`; `FIELDS: { string }`

Returns: `reduce` gives `{ count, mean, p90, max, over, min, threshold? }`, where `over` counts values above the optional threshold. `report` gives one `metric|name|count|mean|p90|max|over|min` line per series and the failures against the caller's limits. `decode` gives checked summaries. `format` gives a Markdown table, or nil without rows.

Failures: `decode` raises for a value that is not a table and for a malformed summary, which it names. `judge` and `report` raise for an invalid limit, by the rules of [`define`](#scenariochecks). `reduce` raises for a threshold that is not finite. `report` skips malformed summaries and fails a limit whose series was not measured.

A `MetricLimit` is `{ mean?, p90?, max?, over?, min?, count? }`. `min` is the lowest value that a sample may have and `count` is the number of samples that the series needs. The others are upper limits. Verify sets no limit.
A limit on `over` fails a series that was reduced without a threshold, because `over` is then always 0.
`count` defaults to 1, so an empty series fails every limit, `{}` included. Set `count = 0` for a series that may be empty. An absent series fails even then, because nothing shows that its sampler ran.
A sample that is not a number fails every limit. A summary that an older place published has no `min`. Only a limit with `min` refuses it.
`extract` reads metric lines back out of a detail string, so a host can carry them through console output.

```luau
local summaries = Scenario.metrics.reduceAll({ settle = { 0.2, 0.4 } }, { settle = 0.3 })
local judged = Scenario.metrics.report(summaries, { settle = { min = 0.1, max = 0.5, count = 2 } })
assert(judged.ok, table.concat(judged.failures, "\n"))
```

### `Scenario.checks`

Source: [src/scenario/checks.luau](../../src/scenario/checks.luau).

`define(declaration: CheckDeclaration) -> DeclaredChecks`; `judge(declared: DeclaredChecks, measurements: unknown, rows: { ReportedCheck }?) -> CheckVerdict`

Returns: `define` gives a frozen declaration with its sorted `names`. `judge` gives `{ ok, rows, unreported, failures }`. `rows` has one `{ name, ok, detail }` per declared check in name order. `unreported` lists the checks that nothing answered. `failures` has one `name: detail` line per failed row.

Failures: `define` raises for a declaration without checks, a check without limits, an unknown limit name, a limit that is not finite, a `min` above its `max`, a `count` that is not a whole number and a repeated reported name. `judge` never raises for what a run measured or reported. It returns a failed row, or a line in `failures` for a row that has no usable name.

`CheckDeclaration` is `{ limits?, reported? }`. `limits` maps a check name to its metrics and the [`MetricLimit`](#scenariometrics) of each. `reported` lists the checks that other host code decides. Each of those needs exactly one `ReportedCheck`, `{ name, ok, detail? }`. A name in both needs its limits to hold and its row to pass.
A check fails when a metric is absent, when a limit is broken, when its row is missing, repeated or failed, and when a row arrives for a name that `reported` does not list. The module only compares numbers and rows, so a specification can feed it any run.

```luau
local declared = Scenario.checks.define {
    limits = { lamp_lights_the_door = { doorLuma = { min = 0.2, count = 2 } } },
    reported = { "console_is_clean" },
}
local verdict = Scenario.checks.judge(
    declared,
    Scenario.metrics.reduceAll { doorLuma = { 0.31, 0.28 } },
    { { name = "console_is_clean", ok = true } }
)
assert(verdict.ok, table.concat(verdict.failures, "\n"))
```

### `Scenario.runRecord`

Source: [src/scenario/run-record.luau](../../src/scenario/run-record.luau).

`refusal(run: RunRecord) -> string?`; `passed(run: RunRecord) -> boolean`

Returns: `refusal` gives the reason that a run is no evidence, or nil for a run that finished and can be judged. A run whose checks failed can still be evidence. `passed` is true for a run that is evidence and has `ok = true`.

A `RunRecord` is `{ status, ok, checks?, unreported?, unusable?, stage?, detail? }`. A `ScenarioReceipt` and a parsed `run.json` both have these fields.
`refusal` refuses a run with a `stage`, a `status` other than `done`, an entry in `unusable` or `unreported`, and an `ok` that its checks contradict. `unusable` lists each reason that is not a failed check, such as a missing frame, a hold that nobody captured or a judge that rejected the run.
Sweeps and `Lute.scenario.readRun` decide with this function. Call it before you read `checks` or `measurements` from a receipt yourself.

```luau
local problem = Scenario.runRecord.refusal(receipt)
assert(problem == nil, problem)
```
