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

## Gates before review

### `Evidence.rowPins`

Source: [src/evidence/row-pins.luau](../../src/evidence/row-pins.luau).
`cells(line) -> { string }`; `rows(text, file, format) -> { AcceptanceRow }`; `pinned(row, known) -> boolean`; `judge(rows, policy) -> RowVerdict`; `explain(verdict) -> string`

Checks that acceptance rows in a Markdown table cite proof that exists. A pin is a backticked name in the proof cell.
- `RowFormat` is `{ id, minimumCells? (3), pinCell? (-2), statusCell? (-1), plannedMarker?, passing?, contradictions? }`. `id` is a Lua pattern for the first cell. Negative cells count from the end. Pins after `plannedMarker` do not exist yet.
- `RowPolicy` is `{ known, baseline? (0), mustExist? }`. The caller finds the known names.
- A passing row needs at least one pin, every pin known and none planned. Its status must not also name a failed or unmeasured view. An open row needs one known pin, or counts against `baseline`.
- Findings carry `duplicate-row`, `missing-pin`, `contradicted-pass` or `unpinned-pass`.

### `Evidence.prejudge`

Source: [src/evidence/prejudge.luau](../../src/evidence/prejudge.luau).
`gate(capture, policy, readers) -> PrejudgeResult`; `explain(result) -> string`; `snap(frames, options?) -> { frame, step }?`; `viewOf(path, views) -> string?`; `recordedSize(size, block?) -> { width, height }`

Refuses a capture that no judge should spend time on. Run it after [`Lute.scenario.checkReady`](lute.md#lutescenario), which checks the receipts themselves.
- `PrejudgeCapture` is `{ frames, clips, receipts ({ path, commit? }), counts?, present? }`. `readers` decode one path at a time and return `nil, reason` on failure.
- `PrejudgePolicy` is `{ commit, views, clipBlock? (16), bandShare? (0.6), bandHalfWidth?, bandExempt?, snap?, zeroCounts?, requiredPresent?, allowNoFrames? }`. Each path must name one view; `bandExempt(path)` skips only `flat-frame`. A clip may lose up to one encoder block per side.
- `snap` finds a camera cut in the last `tailFrames` (12) of a clip: a mean luma step of at least `minimumStep` (16) and `medianRatio` (6) times the median step.
- A count in `zeroCounts` that nobody took fails, as does a nonzero one. `ok` states that the capture is fit to judge. It never states quality.

### `Evidence.design`

Source: [src/evidence/design.luau](../../src/evidence/design.luau), [src/evidence/design-audits.luau](../../src/evidence/design-audits.luau).
`auditLayout(elements, config)`, `auditScene3D(scene, config)`, `auditMotion(samples, config)`, `auditAudio(sounds, config)`, `auditReadability(sample, config) -> { DesignFinding }`; `buildPacket(runId, commit, artifacts, options?) -> { manifest, markdown }`; `SCHEMA`

Checks captured measurements and binds each capture to its design target, so that a judge can compare the two.
- `DesignLayoutConfig` is `{ viewport, safeTop? (0), safeBottom? (0), minTouchPx? (48), maxOverlapPx? (1) }`. Sizes are pixels. `DesignLayoutElement` is `{ id, kind?, rect, parentRect?, interactive?, textTruncated?, clipped?, visible? }`.
- Findings carry `clipped`, `text_truncated`, `safe_area_overlap`, `touch_target_small`, `collapsed_bounds` or `sibling_overlap`. All are errors, except that a non-interactive element in a safe area is a warning. Elements with `visible = false` are skipped. Siblings are interactive elements with equal `parentRect`. Non-finite rectangles raise.
- `DesignArtifact` is `{ spec, actualPath, stripPath?, audioObserved?, durationSeconds?, elements?, scene3d?, motion?, audio?, readability? }`. `spec` is `{ document, space ("2d"|"3d"), id, kind ("still"|"clip"), view?, sequence?, audio?, targetPath?, note? }`.
- `options.layouts` maps a view name to its config. `options.layout` serves every other view.
- Each manifest entry holds `actual`, `target?`, `problems` and `layout` (`{ audited, clean, errors, warnings, findings }`). `clean` needs an audit without errors. Without `elements`, nothing is audited.
- Problems are `actual_missing`, `target_missing`, `audio_missing`, `audio_on_still`, `duration_invalid`, `layout_unconfigured` and `duplicate_capture`. Any problem or audit error sets `ok = false`. `ok` never states visual quality, and Verify does not open the named files.

The other audits take plain tables that the consumer measured. Each finding is `{ code, elementId, detail, severity }`, and all are errors.
A check runs only when its limit is set and its measurement is present, so an empty list does not prove that every limit was checked. A value equal to its limit passes. Numbers that no comparison could judge raise.
- `auditScene3D` takes `{ parts, floorY? (0), totalDrawcalls?, totalTriangles?, interiorHolePixels?, silhouettePixels?, occludedRays?, totalRays?, frameHeightShare? }`. A part is `{ id, bounds, attached?, drawcalls?, triangles?, doubleSided?, visible? }`. Parts with `visible = false` are skipped. Without a total, the visible parts are summed. `doubleSided` has no check.
- `DesignScene3DConfig` sets `requireAttached` (`detached_part`), `maxFloatingStuds` (`floating_subject`), `maxSunkStuds` (`sunk_subject`), `maxInteriorHoleShare` (`interior_silhouette_hole`), `maxOccludedRayShare` (`camera_occluded`), `minFrameHeightShare` and `maxFrameHeightShare` (`frame_height_out_of_range`), `maxDrawcalls` (`drawcall_budget_exceeded`) and `maxTriangles` (`triangle_budget_exceeded`).
- `auditMotion` takes frames in time order: `{ timeSeconds, rootPos, poseHash?, footContacts?, footPositions?, maxJointDeltaDeg? }`. It reports the worst moment of each foot, the root and the joints once.
- `DesignMotionConfig` sets `maxFootSkateSpeed` in studs per second (`foot_skate`), `maxRootStepDistance` (`root_teleport`), `maxJointPopDeg` (`joint_pop`), `maxStaticSeconds` (`pose_frozen`), `looping` with `maxLoopSeamDistance` (`loop_seam_jump`) and the measured count `phaseLockedPeers` (`phase_locked_peers`).
- `auditAudio` takes a list of `{ id, soundGroup?, startedAtSeconds?, peakDb?, durationSeconds? }`. `DesignAudioConfig` sets `requireSoundGroup` (`unrouted_sound`), `requireAudible` with `minPeakDb` (-60) (`missing_audio`), `maxPeakDb` (-0.5) (`audio_clipping`) and `visualImpactSeconds` with `maxSyncLatencyMs` (`audio_sync_late`). An unmeasured peak is not audible. Every sound with a start time is compared with the impact, early or late.
- `auditReadability` takes `{ subjectLuma, backdropLuma, crushedBlackShare?, blownWhiteShare?, dominantBandShare? }`. `DesignReadabilityConfig` sets `minContrastDelta` (`low_value_separation`), `maxCrushedBlackShare` (`crushed_blacks`), `maxBlownWhiteShare` (`blown_whites`) and `maxDominantBandShare` (`flat_luminance_band`).

In a packet, `scene3d`, `motion`, `audio` and `readability` are each `{ sample?, config?, findings? }`. Give a sample with its config, finished findings, or both.
The entry then holds a summary of the same shape as `layout` under the same name. An incomplete input adds the problem `scene3d_unconfigured`, `motion_unconfigured`, `audio_unconfigured` or `readability_unconfigured`, and a motion sample without frames adds `motion_empty`.

Render the comparison sheets with [`Lute.designCompare`](lute.md#lutedesigncompare).
