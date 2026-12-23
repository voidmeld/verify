# Core API

`Core` runs cases, judges values, and reads, combines, and compares reports on any host.

## Cases and sessions

### `Core.createHarness`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`createHarness({ now, source?, prefixIds?, attachments? }) -> Harness`

Creates an isolated case registry (no global registry). Requires monotonic `now`; `source` binds source identity (`prefixIds` defaults true when `source` is set). Registration errors raise; execution failures stay in the report. `harness:run` does not set process exit codes; callers judge the report (see [repository gate](../running.md#repository-gate)).

```luau
local harness = Core.createHarness { now = clock }
harness:suite("inventory", function()
    harness:case("counts slots", function(ctx) ctx:expect({ 1, 2, 3 }):toHaveLength(3) end)
end)
local report = harness:run { executor = "local", environment = { revision = "working-tree" } }
```

### Registration and execution

| Method | Purpose |
| --- | --- |
| `harness:suite(name, register)` | Group cases registered by callback. |
| `harness:case(name, run \| options)` | Register a case (`run`, `id?`, `requires?`, `tags?`, `limitations?`, `timeoutSeconds?`, `cleanupTimeoutSeconds?`). |
| `harness:skip(name, reason, run?)` | Register a deliberate skip with reason. |
| `harness:beforeEach(run)` / `afterEach(run)` | Register per-case setup/teardown for the current suite. |
| `harness:run(options)` | Run selected cases and return a report. |

Run options require `executor` and accept `environment`, `capabilities`, `selection`, `invoke`, `bind`, `cancelled`, and `attachments`. Selection supports IDs, suite prefixes, sources, tags, capabilities, predicate, `nameContains`, and `shard = { index, count }` (`1 <= index <= count`); all specified fields must match. Missing required capabilities yield `unsupported`. The optional invoker owns interruption; see [execution](../execution.md).

### Case context

`context.id` is the registered case ID.

| Method | Purpose |
| --- | --- |
| `context:expect(value)` | Create an assertion. |
| `context:step(name, run \| { run, actor? })` | Record a named step and optional actor. |
| `context:artifact(name, reference, mediaType?)` | Attach an evidence reference (does not save/authenticate bytes). |
| `context:attach(name, mediaType, text)` | Attach inline UTF-8 text stored by the host. |
| `context:defer(cleanup)` / `context:own(resource)` | Register LIFO cleanup (`Core.Resource<T>`: function or `dispose`/`destroy` table). |
| `context:skip(reason)` | Stop case with a deliberate skip. |
| `context:perform(actor, operation, input)` | Execute a typed action or query. |
| `context:await(actor, query, input, predicate, pollSeconds)` | Poll a read-only query within the case deadline. |
| `context:checkpoint(actor, name)` / `context:judge(actor, checkpoint, criterion)` | Capture evidence and require explicit review. |
| `context:measure(actor, name, input, limits)` | Check performance against explicit limits. |
| `context:remainingSeconds()` | Read remaining body or cleanup budget. |

See [one case model](../experience.md#one-case-model) for host binding, deadlines, and evidence. Cleanup runs once, newest first; setup, body, teardown, and cleanup failures stay independent. `Artifact` and `Judgment` fields are read-only and frozen in checkpoints.

#### Inline attachments

`context:attach(name, mediaType, text)` records non-empty valid UTF-8 text (no binary) under a unique relative path `name` (no leading `/`, `\`, control chars, empty, `.`, or `..` segments). Host materializes it into an artifact with `reference`, `mediaType`, `size`, and `sha256` (data only, never proof of pass). Limits fail closed (run options override harness options):

| Limit | Default | Option |
| --- | --- | --- |
| Bytes per attachment | 1048576 | `maxBytes` |
| Attachments per case | 16 | `maxCount` |
| Bytes per report | 4194304 | `maxTotalBytes` |

`Lute.attachments.materialize(report, { directory, sink?, limits?, supported?, host? }) -> report, issues` re-checks limits and writes `<directory>/attachments/<case id>/<name>` (or invokes `sink(caseId, name, text, { mediaType, sha256, size }) -> reference, reason`). `Lute.platform.run` turns issues into a failed `verify:attachments` case. `Evidence.validate` re-hashes stored attachments.

### `Core.createSession`

Source: [src/core/session.luau](../../src/core/session.luau).
`createSession(options) -> Session`

Owns one harness per source for load-time registration. Requires `executor` and `environment`; accepts `capabilities`, `now`, `bind`, `cancelled`, `prefixCaseIds`, `selection`, and `surface`. Methods (call with `:`): `open(source)`/`close()`, `harness()`/`current()`, `active()`, `adoptReport(source, report)`, `sourceReport(id, source, status, detail)`, `setSelection(selection?)`, `run()`, `reset()`. Reentry/reset during `run()` and invalid transitions raise. See [Lute workers](../execution.md#lute-workers).

### `Core.createSurfaceSession`

Source: [src/core/session.luau](../../src/core/session.luau).
`createSurfaceSession(options) -> Session`

Like `Core.createSession`, but requires a `surface` factory and preserves its return type (`Core.SessionProvidedOptions<YourSurface>`). Missing factory or invalid transitions raise.

### `Core.runCase`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`runCase(spec: NamedCase, host: CaseHost) -> Report`

Runs one case against `host` and returns a standard report. Invalid registration raises; case/cleanup failures stay in the report.

### `Core.runCases`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`runCases(cases: { NamedCase }, options: RunOptions, now: () -> number, ids: { string }?) -> Report`

Runs all cases (or exact `ids`) with selection metadata. Empty collections/selections, duplicate/unknown IDs, and `options.selection` raise.

### `Core.waitUntil`

Source: [src/core/wait.luau](../../src/core/wait.luau).
`waitUntil(spec: Spec, ops: Ops) -> Result`

Returns `{ ok, reason, name, waitedSeconds, polls, observed, detail? }` (`satisfied`, `timeout`, `cancelled`, `refused`, `probe_threw`). Invalid bounds raise; clock/sleep errors propagate.

### `Core.awaitValue`

Source: [src/core/wait.luau](../../src/core/wait.luau).
`awaitValue<T>(predicate: () -> T?, seconds: number, poll: number, ops: Ops, truthy: boolean?) -> T?`

Returns first non-nil value (`false` counts unless `truthy` is true), or `nil` on timeout/cancellation. Invalid bounds and probe errors raise.

### `Core.steps`

Source: [src/core/steps.luau](../../src/core/steps.luau).
`new(options: Options) -> Runner`; `recovery(state: SubjectState) -> Recovery`

Runs dependent steps on one subject without hiding later failures: `runner.step(name, needs?, run) -> boolean`, `runner.passed(name)`, `runner.report()`, `runner.failureSummary()`.
- `collect = false`: errors propagate directly; report stays empty.
- `collect = true`: failures record `failed` and call `options.recover(message, name)` → `"continued"`, `"replaced"` (later rows get `unsafe = "replaced_after:<name>"`), or `"stop"` (later steps skip with `stopped:<name>`). Steps with failed needs skip with `blockedBy = "<need>:<status>"`.
- `report()` returns a copy `{ collect, rows, failed, skipped, passed, stoppedAt?, unsafeSince? }`. `recovery` maps `{ deadlineExceeded, subjectAlive, sameSubject, replaced }`.
- Repeated names raise; raising/unknown `recover` stops with `recover_failed:`/`recover_unknown:` in `recoveryDetail`; errors pass `options.traceback` and clip at 600 chars.

## Assertions and spies

### `Core.expect`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).
`expect(value) -> Expectation` (chain `.never` to negate; failed matchers raise). Exact signatures in [matchers.luau](../../src/core/matchers.luau).

| Matchers | Compare |
| --- | --- |
| `toBe`, `toEqual` | Equality and deep equality. |
| `toBeNil`, `toBeOk` | Nil and non-nil (`false` is non-nil). |
| `toBeTruthy`, `toBeFalsy`, `toBeTrueWith(detail)` | Truthiness or exact `true` with detail. |
| `toBeCloseTo`, `toBeNear`, `toBeFloat32` | Numeric tolerance or float32 representation. |
| `toBeLessThan`, `toBeGreaterThan`, `toBeLessThanOrEqual`, `toBeGreaterThanOrEqual` | Numeric ordering. |
| `toContain`, `toContainExactly`, `toHaveLength` | Containment and length. |
| `toThrow(contains?)`, `toThrowMatching(pattern)` | Thrown error (plain text or Luau pattern). |

### `Core.spy`

Source: [src/core/spy.luau](../../src/core/spy.luau).
`spy(implementation?) -> Spy`

Records calls to `fn` and optionally delegates. Members: `calls`, `called()`, `callCount()`, `lastArgs()`, `lastReturn()`, `reset()`, `returnValue(value)`, `implementation(fn)`. Errors propagate after recording.

### `Core.float32`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).
`float32(value: number) -> number` — rounds through a 4-byte float buffer; invalid types raise.

## Reports and transport

Schema-v1 reports store executor, environment, capabilities, sources, and case results (`status`, timing, failures, steps, artifacts, limitations, origin); counts must match rows.
Statuses: `passed`, `failed`, `skipped` (with reason), `unsupported` (missing capability), `timed_out`, `cancelled`.

### Validate and combine

Give `compose` every expected shard (including errors). Use `merge` only for trusted reports with distinct case IDs.

### `Core.SCHEMA_VERSION`

Source: [src/core/report.luau](../../src/core/report.luau).
`SCHEMA_VERSION: number` — `1`; decoders reject other versions.

### `Core.decode`

Source: [src/core/report.luau](../../src/core/report.luau).
`decode(value: unknown) -> Report` — returns a validated report copy; invalid schema, fields, counts, or records raise.

### `Core.missingCaseIds`

Source: [src/core/report.luau](../../src/core/report.luau).
`missingCaseIds(selected, results) -> { string }` — absent IDs in selection order. Duplicate selections, repeated results, or unexpected IDs raise.

### `Core.merge`

Source: [src/core/report.luau](../../src/core/report.luau).
`merge(reports: { Report }, executor: string, environment: { [string]: string }) -> Report` — combines trusted reports; duplicate case IDs raise.

### `Core.compose`

Source: [src/core/report.luau](../../src/core/report.luau).
`compose(payloads: { ShardPayload }, executor: string, environment: { [string]: string }) -> Report` — accounts for valid, invalid, missing, and conflicting shards (bad shards become synthetic failures).

### `Core.syntheticReport`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`syntheticReport(options: SyntheticOptions) -> Report` — one-result report for unreachable/refused work (`id`, `name`, `status`, `executor`, `environment`, `message`). Empty names/IDs or missing capability/skip reasons raise.

### `Core.format`

Source: [src/core/format.luau](../../src/core/format.luau).
`format(report: Report) -> string` — renders counts, results, and measurements as text (decode foreign data first).

### Move reports between hosts

Validate received reports with `Core.decode`; consumers bind executor identity and authenticity. See [report transport](../execution.md#report-transport).

### `Core.frame`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`frame(tag: string, payload: string, maxPayloadBytes: number?) -> { string }` — tagged transport lines; invalid tags/sizes raise.

### `Core.extract`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`extract(bytes: string, tag: string) -> { Record }` — parses chunk records for `tag`, ignoring unrelated text; invalid tags raise.

### `Core.reassemble`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`reassemble(records: { Record }) -> (string?, string?)` — returns complete payload or `nil, reason` on missing/conflicting/mixed records.

### `Core.receipt`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`receipt(bytes: string, tag: string) -> (string?, string?)` — extracts and reassembles in one call; invalid tags raise.

### `Core.segment`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`segment(payload: string, maxBytes: number) -> { Segment }` — ordered payload segments with identity/digests; nonpositive/nonintegral sizes raise.

### `Core.reassembleSegments`

Source: [src/core/transport.luau](../../src/core/transport.luau).
`reassembleSegments(segments: { unknown }) -> (string?, string?)` — returns complete payload or `nil, reason` without mutating input.

## Execution plans

A plan names a finite set of work and requirements; consumers own discovery, locators, and authorized hosts.

### `Core.execute`

Source: [src/core/execution.luau](../../src/core/execution.luau).
`execute(plan: PlanDraft | Plan, host: Host, options: ExecutionOptions?) -> ExecutionReport` — returns validated plan, batches, outcomes, and report. Invalid plans raise; host/delivery/capability failures stay accounted.

## Host observations

Evidence lives in `CaseResult.evidence` and travels via standard reports. See [experience contract](../experience.md) and [execution contract](../execution.md).

### `Core.operation`

Source: [src/core/operations.luau](../../src/core/operations.luau).
`operation<I, O>(definition: Operation<I, O>) -> Operation<I, O>` — frozen copy with `kind` (`"action"` | `"query"`), `name`, `input`, and `output` decoders; invalid kind/empty name raises.

### `Core.bindOperation`

Source: [src/core/operations.luau](../../src/core/operations.luau).
`bindOperation<I, O>(definition: Operation<I, O>, body: (I, OperationRequest) -> O) -> Endpoint` — wraps `body` with input/output validation; request mismatches raise.

### `Core.observationParity`

Source: [src/core/report.luau](../../src/core/report.luau).
`observationParity(left: Report, right: Report) -> Parity` — returns `{ status, differences }` for action/query observations (`unsupported` if evidence missing, `failed` on diff; proves no rendering parity).

### `Core.progress`

Source: [src/core/progress.luau](../../src/core/progress.luau).
`create(runId, emit) -> Progress`; `valid(value, runId) -> Event`; `pending(events) -> { Event }` — monotonic sequence publisher (suppresses `emit` errors), validator, and unmatched-start finder; invalid fields raise.

### `Core.performance`

Source: [src/core/performance.luau](../../src/core/performance.luau).
`summarize(input) -> Summary`; `evaluate(summary, limits) -> Evaluation`; `checkSeries(series?) -> ()` — statistics and `passed`/`failed`/`unsupported` evaluation. Malformed inputs raise; simulated/insufficient samples cannot satisfy observed limits.

### `Core.shape`

Source: [src/core/init.luau](../../src/core/init.luau).
`finite(value) -> boolean`; `finiteNonnegative(value) -> boolean`; `nonnegativeInteger(value) -> boolean`; `denseRows(value, count) -> boolean`; `record(value, label) -> { [string]: unknown }` — strict predicates without coercion; `record` copies plain-table string keys and raises on metatables/other types.

### `Core.scenarioResult`

Source: [src/core/scenario-result.luau](../../src/core/scenario-result.luau).
`review(report, caseId, requiredActors, steps?) -> (CaseResult?, { [string]: number }?, string?, string?)` — returns matched case, actor observation counts, and first refusal `(stage, reason)` (`case`, `unsupported`, `actors`, or step name; never raises).

### `Core.captureStream`

Source: [src/core/capture-stream.luau](../../src/core/capture-stream.luau).
`collect(bytes, marker, streamMarker, decodeSegment, capture, observeLine) -> ()` — extracts single-line JSON after `marker` and complete hex streams from `streamMarker` lines in console output (`observeLine` sees every line; invalid/incomplete streams are skipped; callback errors propagate).

## Evidence provenance

### `Core.memorySink`

Source: [src/core/provenance.luau](../../src/core/provenance.luau).
`memorySink(hash: (string) -> string) -> EvidenceSink` — in-memory `{ put, get, stat }` sink (unknown references return nil).

Metadata and screenshots do not prove visual/audio quality or physical-device use. Reviews bind a named reviewer to specific content. `device = "physical"` requires `policy.attest.physical(artifact, provenance)` to return true.
