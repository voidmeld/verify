# Evidence API

`Evidence` seals host observations and judges whether they are current and reviewed.

## Evidence provenance

Evidence travels on the report. An `Artifact` can carry `sha256`, `size` and a typed `provenance`. Provenance holds:

- The run, case, actor and checkpoint.
- The build (`commit`, `tree`, `clean`, `digest`).
- The executing host and its capabilities, taken from the case origin.
- The `device` class that the caller declares, and `capturedAt`.

A `Review` can carry `kind` (`visual` or `audio`) and `judged`, the content hashes that the reviewer saw. The report decoder keeps both. The report is the only record. No second record exists.

The validation policy declares these fields:

- The expected build, from `from` or from `build`. `requireClean` refuses dirty builds. It defaults to true with `from`.
- `now`, `maxAgeSeconds` (default 3600) and `maxSkewSeconds` (default 5).
- Optional `runId`, `hosts` and `capabilities`.
- `required` coverage, a list of `{ caseId, actors, checkpoints, devices, mediaType?, reviews? }`.
  `Evidence.expand` expands each entry as a cross product.

Validation rejects these conditions:

- A mismatched build, or a stale or future capture.
- Missing coverage, or a wrong run, host, actor, checkpoint or device.
- A duplicate or conflicting observation, or a missing identity.
- A changed or unavailable artifact.
- A missing, unbound, failed or wrong-artifact review.

An empty policy or an invalid clock raises. It never passes.

### `Evidence.seal`

Source: [src/evidence/seal.luau](../../src/evidence/seal.luau).

`seal(report: Report, options: SealOptions) -> Sealed`

Returns: `{ report, issues }`, with stored artifacts bound to the run, build, host, device and capture time.

Failures: Invalid options raise. Unreadable, unstorable or unconfirmed artifacts stay unsealed and produce issues.

```luau
local sealed = Evidence.seal(report, sealOptions)
assert(#sealed.issues == 0)
```

### `Evidence.bindReview`

Source: [src/evidence/seal.luau](../../src/evidence/seal.luau).

`bindReview(report: Report, binding: ReviewBinding) -> Report`

Returns: A report copy whose matching review names the hashes that the reviewer judged.

Failures: A missing review raises. This call does not perform or approve a review.

```luau
local reviewed = Evidence.bindReview(report, reviewBinding)
```

### `Evidence.validate`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).

`validate(report: Report, policy: Policy) -> Result`

Returns: `{ ok, issues, verified }` after coverage, identity, time, bytes and review checks.

Failures: An empty coverage policy or invalid clock raises. Evidence mismatches produce issues and `ok = false`.

```luau
local result = Evidence.validate(report, evidencePolicy)
assert(result.ok, Evidence.explain(result))
```

### `Evidence.expand`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).

`expand(required: { Requirement }) -> { Cell }`

Returns: The cross product of case, actor, checkpoint and device requirements.

Failures: Empty coverage and empty or repeated names in a requirement raise.

```luau
local cells = Evidence.expand { { caseId = "first", actors = { "client" }, checkpoints = { "ready" }, devices = { "desktop" } } }
```

### `Evidence.explain`

Source: [src/evidence/validation.luau](../../src/evidence/validation.luau).

`explain(result: Result) -> string`

Returns: A readable validation result.

Failures: It expects a validation result.

```luau
print(Evidence.explain(result))
```
