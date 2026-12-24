# Evidence API

`Evidence` seals host observations and validates that they are current, intact, reviewed, and complete.

## Evidence provenance

Artifacts on `Core.Report` carry `sha256`, `size`, and `provenance` (run, case, actor, checkpoint, build `{ commit, tree, clean, digest }`, host + capabilities, declared `device`, `capturedAt`). Reviews carry `kind` (`visual`|`audio`) and `judged` content hashes.

Validation policy fields:
- Expected build (`from` or `build`; `requireClean` defaults true with `from`).
- `now`, `maxAgeSeconds` (default 3600), `maxSkewSeconds` (default 5), optional `runId`, `hosts`, `capabilities`.
- `required`: list of `{ caseId, actors, checkpoints, devices, mediaType?, reviews? }` (expanded via `Evidence.expand`).

Rejects mismatched builds, stale/future captures, missing coverage, wrong identity, duplicate/conflicting observations, tampered/missing artifacts, and missing/unbound/failed reviews. Empty policies or invalid clocks raise.

### Player-visible review

Link each row to its approved target render. Give a fresh, independent judge who did not build the shot the entire live capture and the target.
Improving on the previous frame earns permission to scale the work. Pass only when the judge finds zero gaps a player would notice against the target.
Reopen the row when its target changes.

For motion, require the judge to step through every frame of the full-frame-rate clip in order beside the previous clip.
Stills and sampled frames cannot establish a motion pass. Record the frame number or timestamp of every weak, floaty or late moment.

Record the judge in `reviewer` and identify the target, comparison material and findings in `detail`.
Use `unreviewed` for missing evidence or incomplete review and `failed` for any gap.
If the model causes the gap, replace it using Blender, native Studio generation or Compose design. Never hide the defect with lighting or layout. Capture the result and repeat the review.

Require `reviews = { "visual" }` and set the motion requirement's `mediaType` to the exact video type, such as `"video/mp4"`.
Bind the judged live artifacts at the checkpoint with [`Evidence.bindReview`](#evidencebindreview).
The consumer verifies independence, playback and quality. Verify checks the declared media type, review status and bound hashes.

### `Evidence.seal`

Source: [src/evidence/seal.luau](../../src/evidence/seal.luau).
`seal(report, options) -> { report, issues }` — stores artifacts and binds run, build, host, device, and capture time; unreadable/unstorable artifacts stay unsealed with issues.

### `Evidence.bindReview`

Source: [src/evidence/seal.luau](../../src/evidence/seal.luau).
`bindReview(report, binding) -> Report` — returns a report copy binding the matching review to the judged content hashes (missing review raises).

### `Evidence.validate`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).
`validate(report, policy) -> { ok, issues, verified }` — verifies coverage, identity, timestamps, artifact hashes, and reviews (empty policy or invalid clock raises).

### `Evidence.expand`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).
`expand(required) -> { Cell }` — cross-product of case, actor, checkpoint, and device requirements (empty or duplicate names raise).

### `Evidence.explain`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).
`explain(result) -> string` — formats a validation result as readable text.
