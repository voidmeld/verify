# Studio scenarios

Use a scenario when several inputs, measured phases and checkpoint images belong to one run. Require two public roots. `Scenario` holds the portable parts that run inside the place. `Lute.scenario` attaches to Studio from a Lute process. The [API reference](api.md#scenarios) lists every function. The host supplies the Studio id, authorization callback, published place id and exact local build filename. A local build must report place id zero. Both targets use the same checkpoint protocol.

## Drive a run

Call `Lute.scenario.run(attach, place, prepare)`. After matching the place, Verify invokes `prepare(session)` in Edit. Return checkpoint drive options and your receipt metadata. Verify starts and stops play, closes the attachment and returns the outcome, cleanup acknowledgment, metadata and selected Studio id. Inspect the checkpoint outcome and cleanup before accepting results. Add [checkpoint clips](execution.md#checkpoint-clips) to the drive options to save a short video around chosen checkpoints next to their frames. Clip failures appear as outcome warnings. Add [checkpoint observers](execution.md#checkpoint-observers) to install a monitor during the first hold and to read facts from the client or the server.

## The place side

The scenario code in the place does four things: it arms a run, pauses at each checkpoint, drives the player and publishes a result.

Use `Scenario.readback.write(sink, names, runId, nil)` to arm the run folder in ReplicatedStorage. Publish an encoded result with the same function and run id. It clears completion before changing identity or payload and sets completion last. `Scenario.readback.instances(Instance.new, ReplicatedStorage)` gives a sink that creates and reuses the folder and its values. The host owns disposal and serialization. `Lute.scenario.sources(names, runId, fields)` generates matching polling, release and paged result commands. Supply the folder and value names plus the [attribute names](api.md#scenariocheckpoints) of the handshake. In a sink of your own, `createFolder` must return the existing folder when one is there, because the same function publishes the result later.

`Scenario.checkpoints.new` is the place half of the checkpoint handshake. Call `emitter.hold(name)` where a frame matters. It runs `onHold`, where you can freeze the scene, marks the folder as held and waits until the driver has saved its capture and acknowledged that name. It then releases the hold and returns `acknowledged`. Without a driver it returns `timed_out` after its timeout, so a scenario never hangs. Use `Scenario.checkpoints.FIELDS` on both sides unless your place already has attribute names.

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

A hold that times out is released like any other, so check its outcome. In a driven run, publish a failed result when any hold was not acknowledged. `emitter.unacknowledged()` lists those names. Time what the scenario does with `emitter.activeNow()`, which leaves out the time spent in holds.

`Scenario.route.define` names the waypoints of a walk once. `Scenario.route.run` walks them in order with your leg function and holds the checkpoint of each waypoint after its leg arrives. Its result lists the checkpoints that no driver acknowledged in `unacknowledged`. A leg that stalls stops the route with the waypoint name and the reason. `Scenario.route.traversal` builds the leg function from a walk context for each waypoint.

The [exhibit example](../examples/scenario.luau) walks two points, faces a display, sends a keyboard press, waits for its control and taps it. Bind the device callbacks to the host's keyboard, touch and controller. Each press attempts release even if a device or wait callback raises. Use `Scenario.player.gamepad` for a controller button. `Scenario.walkTraversal.run` takes a walk context and its limits and drives a sampled steering leg. `Scenario.cameraAim` calibrates pan against observed angular motion.

### Walk to a moving target

`Scenario.pathWalk.run` walks a path of several legs to a target. You supply the path function and the leg, and it decides when to ask for another path. A leg that stalls leads to a new path from where the walker stands. A target that moved does too, without using up a replan. When a path request times out, it asks for half the distance, walks that part and doubles the next request.

It shortens an `unreachable` path in the same way. On a streaming client the ground near a far target is not loaded yet, and walking part of the way loads it. The walk ends as `unreachable` after the third such answer for the target itself, and `shortened` says how often it tried less.

Set `standoff` to stop on a ring around the target, for example at talking distance. If no path leads to the near side, it tries seven other sides. Give `budget` to derive the allowed time from the length of the first path, for example with `Scenario.walkTraversal.travelSeconds`. The [API entry](api.md#scenariopathwalk) lists every reason that ends a walk.

### Use a control or a prompt

`Scenario.control.press` uses a control the way a player can. It waits until the control rests, takes the free point nearest to its center and scrolls toward it when no point is in view. It presses once and waits for your `confirm`. It never presses a control that is covered, disabled or still moving, and the outcome names which.

`Scenario.control.hold` waits for a prompt to show, holds it a little longer than its duration and confirms in the same way. An effect that was there before the press gives `already_confirmed`, also when it came while the control was awaited. Raise `attempts` only for a control that is safe to press twice.

## Measure

Record frame deltas in seconds. Use `Scenario.frameTiming.summarize` for each phase and channel, then call the evaluator returned by `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs)`. Include render and work samples to distinguish render throttling from workload. A throttled render channel still fails the gate. The setup baseline can independently reject a run. For other numeric measurements use `Scenario.metrics.reduce`. Publish the summaries and judge them on the host with [declared checks](#declare-the-checks).

Use `Scenario.frameSamples.new` for each signal. Pass the current phase and checkpoint hold state to `observe`. On resume set the channel's `skipNext` flag to discard the interval spanning the hold. A capped list retains the first long frames and counts subsequent drops. Wrap a tap with `Scenario.contact.observe` when proof needs actual contact-began and contact-ended events. Each subscription supplies its own disconnect callback.

`Scenario.pixels.measure` reduces a decoded frame to luminance, contrast, chroma and saturation figures, and `Scenario.pixels.difference` measures how far two frames differ. `Scenario.motion` reduces sampled clip poses to a range of motion, to speed, acceleration and jerk, and to foot slide while a foot is planted. All of them return numbers without a verdict. Put the numbers in your result and judge them against your own limits.

## Declare the checks

Write what a run must prove as data, next to the route and the checkpoints. `Scenario.checks.define` takes the names, the limits of each and the names that other host code reports. The place measures and publishes summaries. It decides nothing.

```luau
local checks = Scenario.checks.define {
    limits = {
        visitor_never_jumps = { largestStep = { min = 0.01, max = 2 } },
        door_opens = { doorAngle = { min = 80, count = 1 } },
    },
    reported = { "console_is_clean" },
}
```

Pass the declaration to `record` as `checks` and return what you observed from `judge`:

```luau
judge = function(outcome, directory)
    local published = Core.shape.record(Lute.parse(outcome.result or "{}"), "result")
    return {
        measurements = Scenario.metrics.decode(published.metrics or {}),
        rows = { gradeConsole(outcome.console) },
    }
end
```

Verify judges every declared check after `judge` returns, so the judgment needs no `ok`. Return `ok = false` to reject the run for a reason that no check names. A check that nothing measured or reported fails the run with `nothing reported this check`, also when `judge` raises or the drive never starts. `run.json` holds the rows in `checks`, the silent names in `unreported` and the summaries in `measurements`.

Give a sampler that may see no event a series with no samples and the limit `count = 0`. A missing series then still shows that the sampler never ran. Use an empty limit, `{}`, for a value that a run must measure but that has no limit yet. A limit on `over` needs a series that was reduced with a threshold.

### Prove that the checks can fail

A check that never failed has proved little. `Lute.faults.run` plants one fault at a time as an edit to a worktree, runs your scenario and requires that the named check fails and that no unrelated check does. It restores the file whatever happens, also on the next run after a killed process.

Plant a fault for each check that guards something you would ship by mistake. `uncaught` lists the faults that no check noticed. A build that breaks, a run that never reaches its end and a run without its frames count as `broken`, not as a catch. The [API entry](api.md#lutefaults) defines each status.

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

The host supplies `{ commit, tree, clean, digest }` for the loaded build. Verify reserves `root/runId` exclusively. Use a plain filename starting with a letter, digit, underscore or hyphen, and a new run id for each attempt. The [checkpoint driver](execution.md#checkpoint-viewport) handles viewport readback, capture and cleanup. The viewport names a Studio simulator device id. `width` and `height` are the camera size that Studio must report. `Lute.scenario.viewport.profile(name)` gives the viewport of a [named device profile](api.md#robloxdeviceprofiles). The simulated engine applies the same profile with `Roblox.deviceProfiles.apply`, so a headless test and a Studio run select the same device and orientation by one name. `Lute.scenario.viewport.source(view)`, `.check(view)` and `.reset(view)` produce equivalent setup, camera assertion and simulator stop commands for host tools.

After close, `judge` receives the outcome and directory, including on a failed drive. It can enrich `outcome.result` before writing and return optional JSON `fields` and a `markdown` string. The names of the standard receipt fields, such as `case`, `checks` and `stage`, are reserved. A field that uses a reserved name, a field that cannot be written as JSON and a malformed part of the judgment each fail the run with a reason. The rest of the receipt stays whole. Inspect `path` for `run.json`, which records run, scenario, build, Studio, viewport, case, elapsed seconds, drive status, checkpoints, recordings, observations, checks, measurements, warnings, missing images, unobserved pauses, stop, reset, cleanup, seal issues and the evidence path. A failed judge or check, a checkpoint without a frame, a hold that ended before its release, an observer that was not read, missing requested result, failed cleanup, lost lock or seal issue prevents acceptance. `detail` lists every reason, and `unusable` those that are not a failed check. Use `requiredImages` for additional image names and `requireClips = true` to require at least one request and all clips complete. Otherwise clip warnings remain diagnostic.

Verify writes `result.json`, `console.txt`, each observation as `observations/<name>.txt`, the `markdown` or a table of the measurements as `metrics.md` and a standard `evidence.json` report. [Evidence sealing](api.md#evidence-provenance) stores nonempty result, console and observation files, frames and saved recordings under `evidence/`. A recording belongs to its starting checkpoint. `actor` defaults to the polling context and device provenance uses the viewport name, explicit `device` label or `unspecified`. The report describes the host judgment. Sealing does not establish visual quality or independently attest the host's build or device labels. Validate required evidence against your own policy before release.

### A run that did not finish

`record` writes `run.json` as soon as it has reserved the directory, with `ok = false` and `stage = "started"`. A host that dies leaves that receipt, so read it as a run that never finished.

A refused lock, attachment, place, build or preparation raises from `record` and replaces the receipt. It holds the run and scenario ids, the viewport or device label, the case, `ok = false`, the reason in `detail` and the step in `stage`: `lock`, `attach`, `prepare`, `drive` or `receipt`. Every declared check appears as unreported. When the drive had ended, the receipt also keeps its checkpoints, observations, warnings and cleanup. The error message ends with the path of the receipt.

A refused lock has used the run id. Wait until `Lute.scenario.checkLock(lock)` passes before you call `record`, or try again with a new run id.

## Sweep viewports and other axes

`Lute.scenario.sweep` records one scenario across a list of viewports and merges the receipts. It replaces the loop around `record`. Add `axes` to cross the viewports with other values, such as the hour or the character.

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
    axes = { { name = "hour", values = { 13, 22 } } },
    checks = function(viewport, case)
        return if case.values.hour == 22 then nightChecks else dayChecks
    end,
    runId = function(viewport, case)
        return runPrefix .. "-" .. case.name
    end,
    prepare = function(session, directory, viewport, case)
        return driveOptionsFor(runPrefix .. "-" .. case.name, case.values.hour, directory), readAndCheckBuild(session)
    end,
    judge = function(outcome, directory, viewport, case)
        return gradeFor(case, outcome, directory)
    end,
}
assert(swept.ok, table.concat(swept.failed, ", "))
```

Each case is a separate attachment with its own run directory, frames, clips and sealed evidence. The example records six runs, from `desktop-hour_13` to `console-hour_22`. Your `prepare` applies the axis values, for example in the `arm` command. One failed case does not stop the others unless you set `stopAfterFailure`. `swept.entries` keeps every receipt in case order, and `detail` says why an entry failed.

## Compare two versions of a scenario

Use a parity report when you replace a scenario, a sampler or a harness and must show that the new one sees what the old one saw. Record the old version at least twice, better three to five times, because the spread of those runs is the noise floor.

```luau
local report = Lute.scenario.parity {
    reference = { "runs/old-1/run.json", "runs/old-2/run.json", "runs/old-3/run.json" },
    candidate = { "runs/new-1/run.json" },
    directory = "runs/parity",
    absent = { checks = { lamp_is_warm = "the lamp was replaced" } },
}
assert(report.ok, table.concat(report.failures, "\n"))
```

Every check needs the same verdict and every measurement needs its count, mean, p90 and max inside the noise. A check without a counterpart fails the report unless `absent` gives the reason. Every receipt must come from a [finished run](api.md#scenariorunrecord). Compare one viewport and case at a time. For receipts of another format, build the runs yourself and call `Scenario.parity.compare`.

## Judge saved frames

`Lute.frames.read` decodes a saved still or clip into frames for [`Scenario.pixels`](#measure), so that `judge` can measure the evidence itself instead of numbers from the place. You supply the decoder. `Lute.frames.raw` builds one from any command that writes raw pixels. The frames come back in order, at the size and rate that you asked for.

## Replay recorded input

`Scenario.inputLog` defines a versioned, line-delimited JSON log of key, controller and touch events. `Scenario.inputLog.recorder(device, now)` wraps the device that a scenario presses and records what it sent. `Scenario.inputLog.replay(events, device, clock)` sends a decoded log to a device at the recorded times and releases anything that the log left held. The [API entry](api.md#scenarioinputlog) defines the format.

Use a replay to repeat an exact input sequence against another build, viewport or host. In a headless place, take the time from the engine scheduler and step the runtime in `sleep`.

## A complete example

The [Studio scenario example](../examples/studio-scenario.luau) has both halves. The [gallery](../examples/studio-scenario/gallery.luau) is the scenario as data: its route, checkpoints, clips, hours, observers and checks. The [tour](../examples/studio-scenario/tour.luau) is the place side: it arms the run, walks the route, holds two checkpoints and publishes what it measured. The [recorder](../examples/studio-scenario/record.luau) is the host side: it sweeps two device profiles over two hours, reads a monitor, a server fact and the clock through observers, and returns the measurements and rows for the declared checks.

`lute run examples/studio-scenario.luau` rehearses both against a [scripted Studio session](../examples/studio-scenario/rehearsal.luau). It then plants two faults in a copy of the [visitor](../examples/studio-scenario/visitor.luau), a jump and a flat picture, and requires that each fails only the check that names it. The rehearsal runs the generated commands in the simulated place, so it checks the protocol, the receipts and the sealing. Its frames, clips and device changes are placeholders. Give `record` a real attachment and place to capture a run in Studio.
