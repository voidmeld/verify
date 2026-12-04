# Studio scenarios

Use a scenario when several inputs, measured phases and checkpoint images belong to one run. The host supplies the Studio id, authorization callback, published place id and exact local build filename. A local build must report place id zero. Both targets use the same checkpoint protocol.

Call `src/lute/studio-scenario.run(attach, place, prepare)`. After matching the place, Verify invokes `prepare(session)` in Edit. Return checkpoint drive options and your receipt metadata. Verify starts and stops play, closes the attachment and returns the outcome, cleanup acknowledgment, metadata and selected Studio id. Inspect the checkpoint outcome and cleanup before accepting results.

Use `src/scenario/readback.write(sink, names, runId, nil)` to arm the server folder. Publish an encoded result with the same function and run id. It clears completion before changing identity or payload and sets completion last. The host owns instance creation, disposal and serialization. `src/lute/scenario-readback.sources` generates matching polling, release and paged result commands. Supply the folder and value names plus checkpoint, state, last checkpoint and acknowledgment attribute names.

The [exhibit example](../examples/scenario.luau) walks two points, faces a display, sends a keyboard press, waits for its control and taps it. Bind the device callbacks to the host's keyboard, touch and controller. Each press attempts release even if a device or wait callback raises. Use `player.gamepad` for a controller button. `walk-traversal` takes the precision radius and drives a sampled steering leg. `camera-aim` calibrates pan against observed angular motion.

Record frame deltas in seconds. Use `frame-timing.summarize` for each phase and channel, then call the evaluator returned by `configure(measuredPhases, durationPhases, minimumDuration, p95LimitMs)`. Include render and work samples to distinguish render throttling from workload. A throttled render channel still fails the gate. The setup baseline can independently reject a run. For other numeric measurements use `metrics.reduce`, then `metrics.report` with per-series limits.

Use `frame-samples.new` for each signal. Pass the current phase and checkpoint hold state to `observe`. On resume set the channel's `skipNext` flag to discard the interval spanning the hold. A capped list retains the first long frames and counts subsequent drops. Wrap a tap with `contact.observe` when proof needs actual contact-began and contact-ended events. Each subscription supplies its own disconnect callback.
