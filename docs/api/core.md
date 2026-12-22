# Core API

`Core` runs cases, judges values, and reads, combines and compares reports on any host.

## Cases and sessions

### `Core.createHarness`

Source: [src/core/harness.luau](../../src/core/harness.luau).

`createHarness({ now, source?, prefixIds?, attachments? }) -> Harness`

Returns: A new isolated `Harness`.

Failures: Missing clock or invalid source-prefix options raise. Registration errors raise; execution failures stay in the report.

`Core.createHarness` creates an isolated registry. Register cases, then call `harness:run` to receive their results. Importing Verify does not create a shared registry.

`harness:run` returns failed and unsupported results in its report. It does not set the process exit code. The caller must judge the report and make its command fail when the required claim is not met. The [repository gate](../running.md#repository-gate) checks that a corpus is nonempty and passes entirely.

```luau
local tick = 0
local harness = Core.createHarness {
    now = function()
        tick += 0.001
        return tick
    end,
}

harness:suite("inventory", function()
    harness:case("counts the available slots", function(context)
        local slots = { "first", "second", "third" }
        context:expect(slots):toHaveLength(3)
    end)
end)

local report = harness:run {
    executor = "local",
    environment = { revision = "working-tree" },
}

print(Core.format(report))
```

Give a monotonic `now` function. This example uses a synthetic clock. `source` associates the registry with its source. `prefixIds` controls source prefixes in case IDs. It defaults to true when you give a source. Prefixing requires a source and does not change selection visibility.

### Registration and execution

| Method | Purpose |
| --- | --- |
| `harness:suite(name, register)` | Group the cases that a callback registers. |
| `harness:case(name, run)` | Register a callback that receives a case context. |
| `harness:case(name, options)` | Give `run` and optionally `id`, `requires`, `tags`, `limitations`, `timeoutSeconds` and `cleanupTimeoutSeconds`. |
| `harness:skip(name, reason, run?)` | Register a deliberate omission with its reason. |
| `harness:beforeEach(run)` | Register setup for the cases in the current suite. |
| `harness:afterEach(run)` | Register teardown for the cases in the current suite. |
| `harness:run(options)` | Execute the selected cases and return a report. |

Run options name the `executor`. They can also give `environment`, `capabilities`, `selection`, `invoke`, `bind` and `cancelled`. Selection accepts IDs, suite prefixes, sources, tags, capabilities and a predicate. `nameContains` matches plain text in the case name. `shard = { index, count }` selects every `count`th matching case, starting at `index`. The shards include each matching case once. `index` and `count` must be whole numbers, with `1 <= index <= count`. Every field that you set must match. A focused result records that execution. It does not establish a complete gate.

```luau
harness:case("adds two values", {
    requires = { "arithmetic" },
    tags = { "calculation" },
    limitations = { "fixed inputs" },
    run = function(context)
        context:expect(2 + 2):toBe(4)
    end,
})
```

A required capability that the run lacks produces `unsupported`, not a pass. A deliberate skip produces `skipped`. The optional invoker owns interruption. It must stop the work before it reports a cancellation or a timeout. See [execution](../execution.md) for host deadlines and policy.

### Case context

The context records assertions, steps and artifact references. It owns case cleanup.
`context.id` is the registered case ID.

| Method | Purpose |
| --- | --- |
| `context:expect(value)` | Create an assertion. |
| `context:step(name, run)` | Record a named step and its outcome. |
| `context:step(name, { run, actor? })` | Associate a step with an actor. |
| `context:artifact(name, reference, mediaType?)` | Attach a reference to evidence. |
| `context:attach(name, mediaType, text)` | Attach text that the case produced. The host stores it. |
| `context:defer(cleanup)` | Register cleanup for the end of the case. |
| `context:own(resource)` | Own a cleanup function or a table with `dispose` or `destroy`. |
| `context:skip(reason)` | Stop the current case with a deliberate skip. |
| `context:perform(actor, operation, input)` | Execute a typed action or query. |
| `context:await(actor, query, input, predicate, pollSeconds)` | Poll a read-only query within the case deadline. |
| `context:checkpoint(actor, name)` | Capture evidence through the bound host. |
| `context:judge(actor, checkpoint, criterion)` | Require an explicit review of captured evidence. |
| `context:measure(actor, name, input, limits)` | Check observed performance against explicit limits. |
| `context:remainingSeconds()` | Read the current body or cleanup budget. |

The [one case model](../experience.md#one-case-model) owns typed operations, host binding, deadlines and evidence. `Core.runCase({name, ...caseOptions}, host)` runs one ordinary case and returns the standard report. Use `Core.observationParity` to compare the action and query observations of two reports.

`Core.Resource<T>` types a resource for `context:own`. It is a cleanup function or a `T` with a `dispose` or `destroy` member. Declare the receiver of a disposal callback as the complete resource type.

Cleanup runs once, newest first. Setup, case, teardown and cleanup failures stay visible independently. A later failure does not erase an earlier one. Hooks and cleanup use the same invocation contract as the case. An artifact reference records a location. It does not save or authenticate bytes.

`Artifact` and `Judgment` fields are read-only. Checkpoints retain frozen copies of captured artifacts and judgments. Report processing replaces an artifact or judgment when its data changes.

#### Inline attachments

`context:attach(name, mediaType, text)` records text that the case produced in the engine. The text travels in the report. The host then writes it to a file and replaces it with an ordinary artifact entry. The entry has `reference`, `mediaType`, `size` and `sha256`. `Evidence.seal` stores it like any other artifact. Attachments are data. They never prove that a case passed.

The text must be valid UTF-8 and not empty. Binary content is refused. `name` is a relative path. It must not be empty, start with `/`, contain `\`, a control character, an empty segment or a `.` or `..` segment. A name is unique within a case.

Limits fail closed. A broken limit raises an error from `attach`, the step fails and cleanup still runs.

| Limit | Default | Option |
| --- | --- | --- |
| Bytes of one attachment | 1048576 | `maxBytes` |
| Attachments in one case | 16 | `maxCount` |
| Bytes in one report | 4194304 | `maxTotalBytes` |

Set the limits with `attachments` in `Core.createHarness` or in the run options. The run options win.

`Lute.attachments.materialize(report, { directory, sink?, limits?, supported?, host? }) -> report, issues` is the host step. It checks the limits again and writes `<directory>/attachments/<case id>/<name>`. A `sink(caseId, name, text, meta) -> reference, reason` replaces the file write. `meta` is `{ mediaType, sha256, size }`. `issues` lists each attachment that was refused, not stored or unsupported. `Lute.platform.run` adds them to the report as a failed case `verify:attachments`. `Lute.platform.run` accepts `attachments` for the limits and `attachmentSink`. `Evidence.validate` also hashes again each sealed artifact of a case, so a changed stored attachment fails validation.

### `Core.createSession`

Source: [src/core/session.luau](../../src/core/session.luau).

`createSession(options) -> Session`

Returns: A session with one harness per source.

Failures: Invalid options and closing without an open source raise. Reentry and reset during execution raise.

`Core.createSession` owns one harness per source. Use it when modules register their cases as they load. The options require `executor` and `environment`. Optional fields are `capabilities`, `now`, `bind`, `cancelled`, `prefixCaseIds` and `selection`.

```luau
local session = Core.createSession {
    executor = "local",
    environment = { revision = "working-tree" },
}

session:open("specs/inventory")
session:harness():case("starts empty", function(context)
    context:expect({}):toHaveLength(0)
end)
session:close()

local report = session:run()
```

| Method or field | Purpose |
| --- | --- |
| `open(source)` / `close()` | Enter and leave the registration scope of a source. |
| `harness()` / `current()` | Access the harness or the given surface of the active source. |
| `active()` | Access the running surface, or the registering surface outside a run. |
| `adoptReport(source, report)` | Include an existing source report. |
| `sourceReport(id, source, status, detail)` | Construct a source-level failed or skipped report. |
| `setSelection(selection?)` | Set which cases to run. |
| `run()` / `reset()` | Execute the queued sources or reset the session state. |

Call session methods with `:`. A `surface` factory maps registration functions to each harness. Use `current()` for registration and `active()` for operations such as `skip` that also run inside cases. A reset or a reentry during a run fails and keeps the queued sources. The [worker examples](../execution.md#lute-workers) show module-loading integration.

### `Core.createSurfaceSession`

Source: [src/core/session.luau](../../src/core/session.luau).

`createSurfaceSession(options) -> Session`

Returns: A session whose registration surface retains the factory result type.

Failures: A missing factory and invalid session transitions raise. Factory failures propagate.

```luau
local session = Core.createSurfaceSession {
    executor = "local", environment = {},
    surface = function(sourceHarness) return Bdd.create(sourceHarness) end,
}
```

`Core.createSurfaceSession` takes the options of `Core.createSession` and also requires a `surface` factory. It preserves the return type of the factory. Declare its options as `Core.SessionProvidedOptions<YourSurface>` when needed.

### `Core.runCase`

Source: [src/core/harness.luau](../../src/core/harness.luau).

`runCase(spec: NamedCase, host: CaseHost) -> Report`

Returns: A report for one case. The host supplies time, capabilities and typed operations.

Failures: Case and cleanup failures become result rows. Invalid registration raises.

```luau
local single = Core.runCase(caseSpec, caseHost)
print(Core.format(single))
```

### `Core.runCases`

Source: [src/core/harness.luau](../../src/core/harness.luau).

`runCases(cases: { NamedCase }, options: RunOptions, now: () -> number, ids: { string }?) -> Report`

Returns: A report with exact IDs and selection metadata. Without `ids`, it runs all cases.

Failures: Empty collections or selections, duplicate or unknown IDs, and `options.selection` raise.

```luau
local selected = Core.runCases(namedCases, runOptions, now, { "first" })
```

### `Core.waitUntil`

Source: [src/core/wait.luau](../../src/core/wait.luau).

`waitUntil(spec: Spec, ops: Ops) -> Result`

Returns: `{ ok, reason, name, waitedSeconds, polls, observed, detail? }`. Reasons include `satisfied`, `timeout`, `cancelled`, `refused` and `probe_threw`.

Failures: Invalid bounds raise. Probe errors become `probe_threw`; clock and sleep errors propagate.

```luau
local waited = Core.waitUntil({
    name = "ready", deadlineSeconds = 1, pollSeconds = 0.1,
    probe = function() return true, "ready", nil end,
}, waitOps)
assert(waited.ok)
```

### `Core.awaitValue`

Source: [src/core/wait.luau](../../src/core/wait.luau).

`awaitValue<T>(predicate: () -> T?, seconds: number, poll: number, ops: Ops, truthy: boolean?) -> T?`

Returns: The first non-nil value. False is a value unless `truthy` is true. Timeout and cancellation return nil.

Failures: Invalid bounds and probe failures raise.

```luau
local value = Core.awaitValue(function() return false end, 1, 0.1, waitOps)
assert(value == false)
```

### `Core.steps`

Source: [src/core/steps.luau](../../src/core/steps.luau).

`new(options: Options) -> Runner`; `recovery(state: SubjectState) -> Recovery`

Use it for a long run of dependent steps on one subject, such as a scripted session, where one failure should not hide the rest.
`runner.step(name, needs?, run)` runs `run` and returns whether it passed. `runner.passed(name)`, `runner.report()` and `runner.failureSummary()` read the outcome.

Returns: With `collect = false`, each step runs directly and its error propagates unchanged; the report stays empty and the summary is nil.
With `collect = true`, a failure becomes a `failed` row and `options.recover(message, name)` chooses `continued`, `replaced` or `stop`.
A step whose need did not pass is `skipped` with `blockedBy = "<need>:<status>"`; after `stop`, each later step is skipped with `stopped:<name>`.
After `replaced`, each later row carries `unsafe = "replaced_after:<name>"` because it ran on a replacement subject.
`report()` returns `{ collect, rows, failed, skipped, passed, stoppedAt?, unsafeSince? }` as a copy.
`recovery` maps `{ deadlineExceeded, subjectAlive, sameSubject, replaced }` to the recovery that a `recover` callback can return.

Failures: A repeated step name raises. A `recover` that raises or returns an unknown value stops the run with `recover_failed:` or `recover_unknown:` in `recoveryDetail`. Errors pass through `options.traceback` and are clipped to 600 characters.

```luau
local runner = Core.steps.new({
    collect = true,
    recover = function(message, name) return "continued", nil end,
})
runner.step("open", nil, function() error("door stuck", 0) end)
runner.step("enter", { "open" }, function() end)
runner.step("look", nil, function() end)
print(runner.failureSummary())
```

## Assertions and spies

### `Core.expect`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).

`expect(value) -> Expectation`

Returns: An expectation with matchers and `.never` negation.

Failures: A failed matcher raises an assertion failure. The harness records it when the assertion runs in a case.

Use `expect` directly, through a case context or through the BDD surface. Chain `.never` before a matcher to negate it.

```luau
Core.expect(4):toBe(4)
Core.expect({ count = 2 }):toEqual({ count = 2 })
Core.expect("ready").never:toBe("waiting")
Core.expect(function()
    error("missing entry", 0)
end):toThrow("missing entry")
```

| Matchers | Compare |
| --- | --- |
| `toBe`, `toEqual` | Equality and deep equality. |
| `toBeNil`, `toBeOk` | Nil and non-nil checks. `false` is non-nil. |
| `toBeTruthy`, `toBeFalsy` | Truthiness checks. |
| `toBeTrueWith(detail)` | A true value, with a given failure detail. |
| `toBeCloseTo`, `toBeNear`, `toBeFloat32` | Numeric tolerance or single-precision representation. |
| `toBeLessThan`, `toBeGreaterThan`, `toBeLessThanOrEqual`, `toBeGreaterThanOrEqual` | Numeric ordering. |
| `toContain`, `toContainExactly`, `toHaveLength` | Containment and length. |
| `toThrow(contains?)`, `toThrowMatching(pattern)` | A thrown error, with optional plain text or a Luau pattern. |

`toThrow` uses plain text containment. Use `toThrowMatching` for patterns. `Core.float32(value)` returns the single-precision value. The exact matcher signatures are in [`matchers.luau`](../../src/core/matchers.luau).

### `Core.spy`

Source: [src/core/spy.luau](../../src/core/spy.luau).

`spy(implementation?) -> Spy`

Returns: A spy with a callable `fn` and call-history controls.

Failures: Implementation errors propagate after the call is recorded.

`Core.spy` records calls to its `fn` and optionally delegates to your implementation.

```luau
local callback = Core.spy(function(value)
    return value * 2
end)

Core.expect(callback.fn(3)):toBe(6)
Core.expect(callback.callCount()):toBe(1)
Core.expect(callback.lastArgs()):toEqual({ 3 })
```

Inspect `calls`, `called()`, `lastArgs()` and `lastReturn()`. Use `reset()` to clear the recorded calls. Use `returnValue(value)` to give a fixed return and `implementation(fn)` to replace the callback.

### `Core.float32`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).

`float32(value: number) -> number`

Returns: The value rounded through a four-byte float buffer.

Failures: Invalid argument types raise through the buffer operation.

```luau
Core.expect(Core.float32(0.1)):toBeFloat32(0.1)
```

## Reports and transport

A schema-v1 report keeps the executor, environment, capabilities, sources and case results. Each case result keeps status, timing, failures, steps, artifacts, limitations and origin. The counts must agree with the result rows.

| Status | Meaning |
| --- | --- |
| `passed` | The executed case passed. |
| `failed` | An assertion, a lifecycle phase or an execution recorded a failure. |
| `skipped` | The case was deliberately omitted, with a reason. |
| `unsupported` | A required capability was unavailable. |
| `timed_out` | The invoker reported that it stopped the timed-out work. |
| `cancelled` | The invoker reported that it stopped the cancelled work. |

### Validate and combine

Give `compose` every expected shard, including errors.
Use `merge` only for trusted reports with distinct case IDs.

### `Core.SCHEMA_VERSION`

Source: [src/core/report.luau](../../src/core/report.luau).

`SCHEMA_VERSION: number`

Returns: `1`, the report schema version.

Failures: Decoders reject reports with another version.

```luau
assert(report.schemaVersion == Core.SCHEMA_VERSION)
```

### `Core.decode`

Source: [src/core/report.luau](../../src/core/report.luau).

`decode(value: unknown) -> Report`

Returns: A validated report copy with schema, counts, results and evidence checked.

Failures: Invalid versions, fields, counts or result records raise. JSON parsing alone does not validate a report.

```luau
local decoded = Core.decode(report)
assert(decoded.total == report.total)
```

### `Core.missingCaseIds`

Source: [src/core/report.luau](../../src/core/report.luau).

`missingCaseIds(selected, results) -> { string }`

Returns: Absent IDs in selection order. Each result row supplies a string `id`. Case status is evaluated separately.

Failures: Duplicate selections, repeated results and unexpected result IDs raise.

```luau
local missing = Core.missingCaseIds({ "alpha", "beta" }, { { id = "beta" } })
assert(missing[1] == "alpha")
```

### `Core.merge`

Source: [src/core/report.luau](../../src/core/report.luau).

`merge(reports: { Report }, executor: string, environment: { [string]: string }) -> Report`

Returns: One combined trusted report with source and origin accounting.

Failures: Duplicate case IDs raise. Use `compose` for untrusted shard outcomes.

```luau
local merged = Core.merge({ report }, "combined", {})
```

### `Core.compose`

Source: [src/core/report.luau](../../src/core/report.luau).

`compose(payloads: { ShardPayload }, executor: string, environment: { [string]: string }) -> Report`

Returns: A report that accounts for valid, invalid, missing and conflicting shard deliveries.

Failures: Bad shard outcomes become failed synthetic results. Do not omit an expected shard from `payloads`.

```luau
local combined = Core.compose({ { id = "one", report = report }, { id = "two", error = "no delivery" } }, "workers", {})
```

### `Core.syntheticReport`

Source: [src/core/harness.luau](../../src/core/harness.luau).

`syntheticReport(options: SyntheticOptions) -> Report`

Returns: A one-result report for unreachable or refused work. Options include `id`, `name`, `status`, `executor`, `environment` and `message`.

Failures: Empty IDs, names and executor names raise. Unsupported results need missing capabilities; skipped results need a reason.

```luau
local missing = Core.syntheticReport {
    id = "missing", name = "missing worker", status = "failed",
    executor = "local", environment = {}, message = "no report",
}
```

### `Core.format`

Source: [src/core/format.luau](../../src/core/format.luau).

`format(report: Report) -> string`

Returns: Readable counts, result details and measurement summaries as text.

Failures: Foreign data can raise. Decode it first.

```luau
print(Core.format(report))
```

### Move reports between hosts

Validate each received report with `Core.decode`.
The consumer binds executor identity and owns authenticity.
See the [report transport procedure](../execution.md#report-transport) for run-bound channels.

### `Core.frame`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`frame(tag: string, payload: string, maxPayloadBytes: number?) -> { string }`

Returns: Tagged transport lines. The optional size bounds the payload in each line.

Failures: Invalid tags or chunk sizes raise.

```luau
local lines = Core.frame("result", "hello", 3)
```

### `Core.extract`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`extract(bytes: string, tag: string) -> { Record }`

Returns: Parsed chunk records for the tag. Unrelated log text is ignored.

Failures: An invalid tag raises. Incomplete or conflicting records need reassembly checks.

```luau
local records = Core.extract(table.concat(lines, "\n"), "result")
```

### `Core.reassemble`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`reassemble(records: { Record }) -> (string?, string?)`

Returns: The complete payload, or nil and a reason.

Failures: Missing, duplicate-conflicting or mixed records return a reason.

```luau
local payload, reason = Core.reassemble(records)
assert(payload, reason)
```

### `Core.receipt`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`receipt(bytes: string, tag: string) -> (string?, string?)`

Returns: The result of extraction and reassembly in one call.

Failures: Invalid tags raise. Incomplete or conflicting delivery returns nil and a reason.

```luau
local payload, reason = Core.receipt(table.concat(lines, "\n"), "result")
assert(payload, reason)
```

### `Core.segment`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`segment(payload: string, maxBytes: number) -> { Segment }`

Returns: Ordered payload records with identity and digest fields.

Failures: A nonpositive or nonintegral size raises.

```luau
local segments = Core.segment("hello", 3)
```

### `Core.reassembleSegments`

Source: [src/core/transport.luau](../../src/core/transport.luau).

`reassembleSegments(segments: { unknown }) -> (string?, string?)`

Returns: The complete payload, or nil and a reason. It leaves the input rows unchanged.

Failures: Invalid fields, missing segments and digest conflicts return a reason.

```luau
local payload, reason = Core.reassembleSegments(segments)
assert(payload == "hello", reason)
```

## Execution plans

A plan names a finite set of work and its requirements. The consumer provides discovery, the meaning of each locator and an authorized host.

### `Core.execute`

Source: [src/core/execution.luau](../../src/core/execution.luau).

`execute(plan: PlanDraft | Plan, host: Host, options: ExecutionOptions?) -> ExecutionReport`

Returns: The validated plan, batches, outcomes and standard report.

Failures: Invalid plans raise. Host failures, missing deliveries and unsupported requirements remain accounted outcomes.

```luau
local execution = Core.execute(plan, host)
print(Core.format(execution.report))
```

## Host observations

Use typed operations, `context:perform`, `await`, `checkpoint`, `judge` and `measure` in the ordinary case. Evidence lives in `CaseResult.evidence` and uses the standard report transport. The [experience contract](../experience.md) describes binding. The [execution contract](../execution.md) describes hosts.

### `Core.operation`

Source: [src/core/operations.luau](../../src/core/operations.luau).

`operation<I, O>(definition: Operation<I, O>) -> Operation<I, O>`

Returns: A frozen copy with `kind`, `name`, `input` and `output` decoders.

Failures: An empty name or a kind other than `action` or `query` raises.

```luau
local query = Core.operation {
    kind = "query", name = "ready",
    input = function(value: unknown): unknown return value end,
    output = function(value: unknown): boolean
        assert(type(value) == "boolean")
        return value
    end,
}
```

### `Core.bindOperation`

Source: [src/core/operations.luau](../../src/core/operations.luau).

`bindOperation<I, O>(definition: Operation<I, O>, body: (I, OperationRequest) -> O) -> Endpoint`

Returns: An endpoint whose `run(payload, request)` validates input and output around `body`.

Failures: A request name or kind mismatch raises. Decoder and body failures propagate.

```luau
local endpoint = Core.bindOperation(query, function() return true end)
```

### `Core.observationParity`

Source: [src/core/report.luau](../../src/core/report.luau).

`observationParity(left: Report, right: Report) -> Parity`

Returns: `{ status, differences }` for action and query observations.

Failures: Missing evidence gives `unsupported`; different observations give `failed`. It proves no native rendering parity.

```luau
local parity = Core.observationParity(simulatedReport, nativeReport)
print(parity.status)
```

### `Core.progress`

Source: [src/core/progress.luau](../../src/core/progress.luau).

`create(runId: string, emit: (Event) -> ()) -> Progress`; `valid(value: unknown, runId: string) -> Event`; `pending(events: { Event }) -> { Event }`

Returns: A publisher, a validated event copy, or unmatched started events. Publication adds increasing sequence numbers.

Failures: Invalid identity or event fields raise. The publisher suppresses errors from `emit`.

```luau
local progress = Core.progress.create("run-1", function(event) print(event.sequence) end)
progress.publish("case-1", "case", "setup", "started", nil)
```

### `Core.performance`

Source: [src/core/performance.luau](../../src/core/performance.luau).

`summarize(input: Input) -> Summary`; `evaluate(summary: Summary, limits: Limits) -> Evaluation`; `checkSeries(series: Series?) -> ()`

Returns: Statistics, a `passed`/`failed`/`unsupported` evaluation, or no value after series validation.

Failures: Malformed samples, context, percentiles, series or limits raise. Simulated or insufficient observations cannot satisfy observed limits.

```luau
local summary = Core.performance.summarize {
    samples = { 1, 2, 3 }, unit = "ms",
    context = { environment = "lute", signal = "work", timing = "observed" },
}
local evaluation = Core.performance.evaluate(summary, { unit = "ms", minimumSamples = 3, p95 = 4 })
```

### `Core.shape`

Source: [src/core/init.luau](../../src/core/init.luau).

`finite(value) -> boolean`; `finiteNonnegative(value) -> boolean`; `nonnegativeInteger(value) -> boolean`; `denseRows(value, count: number) -> boolean`; `record(value, label: string) -> { [string]: unknown }`

Returns: A predicate result without coercion. `denseRows` checks an exact dense array and permits JSON marker keys.

`record(value, label)` copies the string keys of a plain table. It raises a labeled error for other values or a table with a metatable.

```luau
local fields = Core.shape.record({ count = 1 }, "input")
assert(Core.shape.finite(fields.count))
assert(not Core.shape.nonnegativeInteger(-1))
assert(Core.shape.denseRows({ "first" }, 1))
```

### `Core.scenarioResult`

Source: [src/core/scenario-result.luau](../../src/core/scenario-result.luau).

`review(report: Report, caseId: string, requiredActors: { string }, steps: { string }?) -> (CaseResult?, { [string]: number }?, string?, string?)`

Returns: The selected case, the observation count for each actor, and the stage and reason of the first refusal. Stage and reason are nil when the case passed and every required actor observed.

Failures: None raise. A report that does not hold exactly the named case returns stage `case`. An unsupported case returns stage `unsupported` with its missing capabilities. A missing actor returns stage `actors`.

A scenario runner calls it before it records its own receipt. Give `steps` to name the steps whose refusal should be reported first.

```luau
local result, counts, stage, reason = Core.scenarioResult.review(report, caseId, { "server", "client" }, stepNames)
if stage then
    print(stage, reason)
end
```

### `Core.captureStream`

Source: [src/core/capture-stream.luau](../../src/core/capture-stream.luau).

`collect(bytes: string, marker: string, streamMarker: string, decodeSegment: (string) -> unknown, capture: (payload: string, source: string) -> (), observeLine: (string) -> ()) -> ()`

Returns: No value. It calls `capture` for each JSON object that follows `marker` on one line, and for each complete hex-encoded stream that `streamMarker` lines carry. `source` holds the original lines.

Failures: A segment that does not decode, an incomplete stream and odd or non-hex digits yield no capture. Callback errors propagate.

Use it for results carried in console output. `observeLine` sees every line, so a caller can keep its own witnesses.

```luau
Core.captureStream.collect(consoleOutput, "OBS=", "FRAME|", decodeSegment, acceptCapture, observeLine)
```

## Evidence provenance

### `Core.memorySink`

Source: [src/core/provenance.luau](../../src/core/provenance.luau).

`memorySink(hash: (string) -> string) -> EvidenceSink`

Returns: An in-memory sink with `put`, `get` and `stat`.

Failures: Unknown references return no bytes or metadata. Hasher failures propagate.

```luau
local sink = Core.memorySink(Lute.sha256)
```

Metadata and a saved screenshot do not establish visual quality, audio quality or physical-device use. A review records that a named reviewer judged specific content. `device` is a claim. The class `physical` is accepted only when `policy.attest.physical(artifact, provenance)` returns true from the caller's own evidence.
