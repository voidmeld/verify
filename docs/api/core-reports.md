# Core reports and execution API

`Core` report, transport, plan, observation and evidence entries. Start with [cases, sessions and assertions](core.md).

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
