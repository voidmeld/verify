# Studio scenarios

Use a scenario when several inputs, measured phases and checkpoint images belong to one run. Require two public roots. `Scenario` holds the portable parts that run inside the place. `Lute.scenario` attaches to Studio from a Lute process. The [API reference](api.md#scenarios) lists every function. The host supplies the Studio id, authorization callback, published place id and exact local build filename. A local build must report place id zero. Both targets use the same checkpoint protocol.

## Drive a run

Call `Lute.scenario.run(attach, place, prepare)`. After matching the place, Verify invokes `prepare(session)` in Edit. Return checkpoint drive options and your receipt metadata. Verify starts and stops play, closes the attachment and returns the outcome, cleanup acknowledgment, metadata and selected Studio id. Inspect the checkpoint outcome and cleanup before accepting results. Add [checkpoint clips](execution.md#checkpoint-clips) to the drive options to save a short video around chosen checkpoints next to their frames. Clip failures appear as outcome warnings.

## The place side

The scenario code in the place does four things: it arms a run, pauses at each checkpoint, drives the player and publishes a result.

Use `Scenario.readback.write(sink, names, runId, nil)` to arm the run folder in ReplicatedStorage. Publish an encoded result with the same function and run id. It clears completion before changing identity or payload and sets completion last. The host owns instance creation, disposal and serialization. `Lute.scenario.sources(names, runId, fields)` generates matching polling, release and paged result commands. Supply the folder and value names plus checkpoint, state, last checkpoint and acknowledgment attribute names. The sink's `createFolder` must return the existing folder when one is there, because the same function publishes the result later.

`Scenario.checkpoints.new` is the place half of the checkpoint handshake. Call `emitter.hold(name)` where a frame matters. It marks the folder as held and waits until the driver has saved its capture and acknowledged that name. It then releases the hold and returns `acknowledged`. Without a driver it returns `timed_out` after its timeout, so a scenario never hangs. Use `Scenario.checkpoints.FIELDS` on both sides unless your place already has attribute names.

Run the readback and the emitter on the side that the driver polls. The driver polls and releases in the `Client` data model by default, so run this code in a client script. It then writes the client's copy of the folder, which the driver reads. Set `context = "Server"` in the drive options to run it in a server script instead. Do not split the two: the driver's acknowledgment is an attribute write, and an attribute written on the client never reaches a server script.

```luau
local clock = { now = os.clock, sleep = task.wait }
local folder = Scenario.readback.write(sink, names, runId, nil)
local emitter = Scenario.checkpoints.new {
    attributes = Scenario.checkpoints.attributesOf(folder),
    clock = clock,
}
local outcome = emitter.hold "entrance"
Scenario.readback.write(sink, names, runId, encode { ok = outcome == "acknowledged", entrance = outcome })
```

A hold that times out is released like any other, so check its outcome. In a driven run, publish a failed result when any hold was not acknowledged. `emitter.unacknowledged()` lists those names.

`Scenario.route.define` names the waypoints of a walk once. `Scenario.route.run` walks them in order with your leg function and holds the checkpoint of each waypoint after its leg arrives. Its result lists the checkpoints that no driver acknowledged in `unacknowledged`. A leg that stalls stops the route with the waypoint name and the reason. `Scenario.route.traversal` builds the leg function from a walk context for each waypoint.

The [exhibit example](../examples/scenario.luau) walks two points, faces a display, sends a keyboard press, waits for its control and taps it. Bind the device callbacks to the host's keyboard, touch and controller. Each press attempts release even if a device or wait callback raises. Use `Scenario.player.gamepad` for a controller button. `Scenario.walkTraversal.run` takes a walk context and its limits and drives a sampled steering leg. `Scenario.cameraAim` calibrates pan against observed angular motion.

## Measure

Record frame deltas in seconds. Use `Scenario.frameTiming.summarize` for each phase and channel, then call the evaluator returned by `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs)`. Include render and work samples to distinguish render throttling from workload. A throttled render channel still fails the gate. The setup baseline can independently reject a run. For other numeric measurements use `Scenario.metrics.reduce`, then `Scenario.metrics.report` with per-series limits.

Use `Scenario.frameSamples.new` for each signal. Pass the current phase and checkpoint hold state to `observe`. On resume set the channel's `skipNext` flag to discard the interval spanning the hold. A capped list retains the first long frames and counts subsequent drops. Wrap a tap with `Scenario.contact.observe` when proof needs actual contact-began and contact-ended events. Each subscription supplies its own disconnect callback.

`Scenario.pixels.measure` reduces a decoded frame to luminance, contrast, chroma and saturation figures, and `Scenario.pixels.difference` measures how far two frames differ. `Scenario.motion` reduces sampled clip poses to a range of motion, to speed, acceleration and jerk, and to foot slide while a foot is planted. All of them return numbers without a verdict. Put the numbers in your result and judge them against your own limits.

## Record a run

Use `Lute.scenario.record` for an attached Studio in Edit when you need checkpoint files and a sealed report. Keep `run` for callers that already own persistence. Pass the same attach and place options to either entry point. The host selects a fresh run id for each viewport and checks the loaded build in `prepare`. For example, given your authorization, place, build reader and scenario commands, call the following once per viewport.

```luau
local receipt = Lute.scenario.record {
    attach = attach,
    place = place,
    root = output,
    runId = runId,
    scenarioId = "tour",
    lock = { path = lockPath, owner = workerId },
    requireClips = true,
    prepare = function(session, directory)
        local build = readAndCheckBuild(session)
        return {
            directory = directory .. "/frames",
            viewport = Lute.scenario.viewport.profile "desktop",
            expected = { "entry", "exit" },
            clips = { { from = "entry", to = "exit" } },
            arm = commands.arm, poll = commands.poll, release = commands.release,
            result = commands.result, reset = commands.reset,
        }, build
    end,
    judge = function(outcome, directory)
        local score = grade(outcome.result, directory)
        return { ok = score.passed, fields = { score = score } }
    end,
}
assert(receipt.ok, receipt.path)
```

The optional lock belongs to the caller. Acquire it exclusively before changing a shared twin and keep it until you restore that twin. Verify checks the trimmed file contents against the supplied owner before attachment, after preparation and after close. It never overwrites or releases the lock. `Lute.scenario.checkLock(lock)` performs the same check for a separate checkout step. The check cannot prevent another process from replacing the file.

The host supplies `{ commit, tree, clean, digest }` for the loaded build. Verify reserves `root/runId` exclusively. Use a plain filename starting with a letter, digit, underscore or hyphen. Invalid setup, attachment, place or preparation raises. The [checkpoint driver](execution.md#checkpoint-viewport) handles viewport readback, capture and cleanup. The viewport names a Studio simulator device id. `width` and `height` are the camera size that Studio reports, which can be smaller than the requested resolution. The `hd_1080` device reports 1919 by 1080 for a 1920 by 1080 request. `Lute.scenario.viewport.profile(name)` gives the viewport of a [named device profile](api.md#robloxdeviceprofiles). The simulated engine applies the same profile with `Roblox.deviceProfiles.apply`, so a headless test and a Studio run mean the same device by one name. `Lute.scenario.viewport.source(view)`, `.check(view)` and `.reset(view)` produce equivalent setup, camera assertion and simulator stop commands for host tools.

After close, `judge` receives the outcome and directory, including on a failed drive. It can enrich `outcome.result` before writing and return optional JSON fields and a `metrics` string. Keep field names distinct from the standard receipt fields. The return value of `record` is `{ ok, path, outcome }`. Inspect `path` for `run.json`, which records run, scenario, build, Studio, viewport, elapsed seconds, drive status, checkpoints, recordings, warnings, missing images, unobserved pauses, stop, reset, cleanup, seal issues and the evidence path. A failed judge, missing expected image, missing requested result, failed cleanup, lost lock or seal issue prevents acceptance. Use `requiredImages` for additional image names and `requireClips = true` to require at least one request and all clips complete. Otherwise clip warnings remain diagnostic.

Verify writes `result.json`, `console.txt`, optional `metrics.md` and a standard `evidence.json` report. [Evidence sealing](api.md#evidence-provenance) stores nonempty result and console files, frames and saved recordings under `evidence/`. A recording belongs to its starting checkpoint. `actor` defaults to the polling context and device provenance uses the viewport name, explicit `device` label or `unspecified`. The report describes the host judgment. Sealing does not establish visual quality or independently attest the host's build or device labels. Validate required evidence against your own policy before release.

## Sweep several viewports

`Lute.scenario.sweep` records one scenario across a list of viewports and merges the receipts. It replaces the loop around `record`.

```luau
local swept = Lute.scenario.sweep {
    attach = attach,
    place = place,
    root = output,
    scenarioId = "tour",
    requireClips = true,
    viewports = {
        Lute.scenario.viewport.profile "desktop",
        Lute.scenario.viewport.profile "phone_portrait",
        Lute.scenario.viewport.profile "console",
    },
    runId = function(viewport)
        return runPrefix .. "-" .. viewport.name
    end,
    prepare = function(session, directory, viewport)
        return driveOptionsFor(runPrefix .. "-" .. viewport.name, directory), readAndCheckBuild(session)
    end,
    judge = function(outcome, directory, viewport)
        return gradeFor(viewport, outcome, directory)
    end,
}
assert(swept.ok, table.concat(swept.failed, ", "))
```

Each viewport is a separate attachment with its own run directory, frames, clips and sealed evidence. One failed viewport does not stop the others unless you set `stopAfterFailure`. `swept.entries` keeps every receipt in viewport order, and an entry without a receipt carries the reason in `detail`.

## Replay recorded input

`Scenario.inputLog` defines a versioned, line-delimited JSON log of key, controller and touch events. `Scenario.inputLog.recorder(device, now)` wraps the device that a scenario presses and records what it sent. `Scenario.inputLog.replay(events, device, clock)` sends a decoded log to a device at the recorded times and releases anything that the log left held. The [API entry](api.md#scenarioinputlog) defines the format.

Use a replay to repeat an exact input sequence against another build, viewport or host. In a headless place, take the time from the engine scheduler and step the runtime in `sleep`.

## A complete example

The [Studio scenario example](../examples/studio-scenario.luau) has both halves. The [tour](../examples/studio-scenario/tour.luau) is the place side: it arms the run, walks a route, holds two checkpoints, measures each leg's motion and each checkpoint frame, and publishes the figures. It publishes a failed result when a checkpoint was not acknowledged. The [recorder](../examples/studio-scenario/record.luau) is the host side: it sweeps three device profiles, records a clip from the first checkpoint to the last and judges the published metrics against its own limits.

`lute run examples/studio-scenario.luau` rehearses both against a [scripted Studio session](../examples/studio-scenario/rehearsal.luau). The rehearsal runs the generated commands in the simulated place, so it checks the protocol, the receipts and the sealing. Its frames and clips are placeholders. Give `record` a real attachment and place to capture a run in Studio.
