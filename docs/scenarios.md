# Studio scenarios

Use a scenario when several inputs, measured phases and checkpoint images belong to one run. Require two public roots. `Scenario` holds the portable parts that run inside the place. `Lute.scenario` attaches to Studio from a Lute process. The [API reference](api.md#scenarios) lists every function. The host supplies the Studio id, authorization callback, published place id and exact local build filename. A local build must report place id zero. Both targets use the same checkpoint protocol.

Call `Lute.scenario.run(attach, place, prepare)`. After matching the place, Verify invokes `prepare(session)` in Edit. Return checkpoint drive options and your receipt metadata. Verify starts and stops play, closes the attachment and returns the outcome, cleanup acknowledgment, metadata and selected Studio id. Inspect the checkpoint outcome and cleanup before accepting results. Add [checkpoint clips](execution.md#checkpoint-clips) to the drive options to save a short video around chosen checkpoints next to their frames. Clip failures appear as outcome warnings.

Use `Scenario.readback.write(sink, names, runId, nil)` to arm the server folder. Publish an encoded result with the same function and run id. It clears completion before changing identity or payload and sets completion last. The host owns instance creation, disposal and serialization. `Lute.scenario.sources(names, runId, fields)` generates matching polling, release and paged result commands. Supply the folder and value names plus checkpoint, state, last checkpoint and acknowledgment attribute names.

The [exhibit example](../examples/scenario.luau) walks two points, faces a display, sends a keyboard press, waits for its control and taps it. Bind the device callbacks to the host's keyboard, touch and controller. Each press attempts release even if a device or wait callback raises. Use `Scenario.player.gamepad` for a controller button. `Scenario.walkTraversal` takes the precision radius and drives a sampled steering leg. `Scenario.cameraAim` calibrates pan against observed angular motion.

Record frame deltas in seconds. Use `Scenario.frameTiming.summarize` for each phase and channel, then call the evaluator returned by `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs)`. Include render and work samples to distinguish render throttling from workload. A throttled render channel still fails the gate. The setup baseline can independently reject a run. For other numeric measurements use `Scenario.metrics.reduce`, then `Scenario.metrics.report` with per-series limits.

Use `Scenario.frameSamples.new` for each signal. Pass the current phase and checkpoint hold state to `observe`. On resume set the channel's `skipNext` flag to discard the interval spanning the hold. A capped list retains the first long frames and counts subsequent drops. Wrap a tap with `Scenario.contact.observe` when proof needs actual contact-began and contact-ended events. Each subscription supplies its own disconnect callback.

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
            viewport = { name = "desktop", device = "hd_1080", width = 1919, height = 1080, requestWidth = 1920, requestHeight = 1080 },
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

The host supplies `{ commit, tree, clean, digest }` for the loaded build. Verify reserves `root/runId` exclusively. Use a plain filename starting with a letter, digit, underscore or hyphen. Invalid setup, attachment, place or preparation raises. The [checkpoint driver](execution.md#checkpoint-viewport) handles viewport readback, capture and cleanup. The viewport names a Studio simulator device id. `width` and `height` are the camera size that Studio reports, which can be smaller than the requested resolution. The `hd_1080` device reports 1919 by 1080 for a 1920 by 1080 request. `Lute.scenario.viewport.source(view)`, `.check(view)` and `.reset(view)` produce equivalent setup, camera assertion and simulator stop commands for host tools.

After close, `judge` receives the outcome and directory, including on a failed drive. It can enrich `outcome.result` before writing and return optional JSON fields and a `metrics` string. Keep field names distinct from the standard receipt fields. The return value of `record` is `{ ok, path, outcome }`. Inspect `path` for `run.json`, which records run, scenario, build, Studio, viewport, elapsed seconds, drive status, checkpoints, recordings, warnings, missing images, unobserved pauses, stop, reset, cleanup, seal issues and the evidence path. A failed judge, missing expected image, missing requested result, failed cleanup, lost lock or seal issue prevents acceptance. Use `requiredImages` for additional image names and `requireClips = true` to require at least one request and all clips complete. Otherwise clip warnings remain diagnostic.

Verify writes `result.json`, `console.txt`, optional `metrics.md` and a standard `evidence.json` report. [Evidence sealing](api.md#evidence-provenance) stores nonempty result and console files, frames and saved recordings under `evidence/`. A recording belongs to its starting checkpoint. `actor` defaults to the polling context and device provenance uses the viewport name, explicit `device` label or `unspecified`. The report describes the host judgment. Sealing does not establish visual quality or independently attest the host's build or device labels. Validate required evidence against your own policy before release.
