# AgentEval API

`AgentEval` runs, records and judges coding agents.

## Agent evaluation

Use explicit services to plan agent runs, retain their evidence and compare outcomes.
The [agent evaluation guide](../agent-eval.md) owns the workflow.

### `AgentEval.SCHEMA_VERSION`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).

`SCHEMA_VERSION: number`

Returns: `1`, the evaluation suite schema version.

Failures: Reading the constant cannot fail.

```luau
assert(AgentEval.SCHEMA_VERSION == 1)
```

### `AgentEval.decodeSuite`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).

`decodeSuite(value: unknown, path: string, loader: Loader) -> Suite`

Returns: A validated suite with resolved task data and file manifests.

Failures: Invalid schema, budgets, arms, task references or loader reads raise.

```luau
local suite = AgentEval.decodeSuite(suiteData, suitePath, evalLoader)
```

### `AgentEval.plan`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).

`plan(suite: Suite, loader: Loader, selection: Selection?) -> { RunSpec }`

Returns: Deterministic selected task, arm, agent and seed combinations with input digests.

Failures: Invalid selection or missing files raise.

```luau
local runs = AgentEval.plan(suite, evalLoader)
```

### `AgentEval.load`

Source: [src/agent-eval/judging.luau](../../src/agent-eval/judging.luau).

`load(evidence: string, files: Files, decode: (string) -> unknown) -> { RunResult }`

Returns: Validated saved runs in the evidence directory.

Failures: Missing files, invalid JSON or result schema errors raise.

```luau
local results = AgentEval.load(evidenceDirectory, evalFiles, Lute.parse)
```

### `AgentEval.adapters`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).

`parseStamped(text: string) -> { Line }`; `codexArguments(request, mcp?, decode) -> { string }`; `agyPrepare(request, mcp?, files, encode, decode) -> { string }`; `agyUserMessage(prompt: string) -> string`

Returns: Stamped output lines, Codex command arguments, or isolated Antigravity CLI workspace configuration and arguments.

```luau
local lines = AgentEval.adapters.parseStamped("1.25\tready\nplain\n")
assert(lines[1].at == 1.25)
```

### `AgentEval.transcript`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).

`parseClaudeStream(lines, decode) -> Transcript`; `parseCodexStream(lines, decode) -> Transcript`; `parseAgyStream(lines, decode) -> Transcript`; `total(usage: Usage) -> number`

Returns: Parsed events, usage, timings and failures, or the total token usage.

Failures: Malformed stream entries become parse failures where supported. Decoder errors follow the parser contract.

```luau
local transcript = AgentEval.transcript.parseClaudeStream({}, Lute.parse)
```

### `AgentEval.base64`

Returns: The same table as [`Codec.base64`](codec.md#codecbase64).

Failures: Invalid padded base64 returns nil.

```luau
assert(AgentEval.base64.decode("aGk=") == "hi")
```

### `AgentEval.random`

Source: [src/core/random.luau](../../src/core/random.luau).

`hash(value: string) -> number`; `derive(seed: number, label: string) -> number`; `generator(seed: number) -> Generator`

Returns: Deterministic hashes, derived seeds or a stream with `next`, `integer` and `clone`.

Failures: Nonfinite or unsafe seeds and reversed integer ranges raise. This is not a cryptographic generator.

```luau
local random = AgentEval.random.generator(42)
local copy = random.clone()
assert(random.integer(1, 10) == copy.integer(1, 10))
```

### `AgentEval.stats`

Source: [src/agent-eval/stats.luau](../../src/agent-eval/stats.luau).

`mean(values) -> number?`; `median(values) -> number?`; `percentile(values, rank) -> number?`; `bootstrap<T>(options: BootstrapOptions<T>) -> Interval`

Returns: Statistics or seeded confidence bounds. Empty inputs have no estimate.

Failures: Invalid percentile rank, confidence or resample count raises. Statistic callback errors propagate.

```luau
assert(AgentEval.stats.median({ 1, 3 }) == 2)
```

### `AgentEval.result`

Source: [src/agent-eval/result.luau](../../src/agent-eval/result.luau).

`decode(value: unknown) -> RunResult`; `SCHEMA_VERSION: number`

Returns: A validated saved run with check, capture, timing and usage fields.

Failures: Invalid result fields, status or schema raise.

```luau
local result = AgentEval.result.decode(savedRun)
```

### `AgentEval.judge`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).

`compare(comparison, options) -> Judgment`; `parseVerdict(text, rubric, decode) -> (Verdict?, string?)`; `anthropic(options) -> Transport`; `claudeCli(options) -> Transport`; `codexCli(options) -> Transport`; `agyCli(options) -> Transport`

`comparisons(suite, results) -> { Comparison }`; `run(options) -> { Judgment }`; `load(evidence, files, decode) -> { Judgment }`; `decodeLabels(value) -> { Label }`; `decodeRubric(value, label) -> Rubric?`; `calibrate(judgments, labels) -> Calibration`

Returns: Blinded comparisons, bounded transport bindings, saved judgments or calibration. `DEFAULT_MODEL`, `DEFAULT_CODEX_MODEL`, `DEFAULT_CODEX_EFFORT`, `DEFAULT_AGY_MODEL`, `DEFAULT_AGY_EFFORT` and `DEFAULT_RUBRIC` supply defaults.

Failures: Invalid rubric and label input raises. Invalid verdict text returns nil and a reason. Transport refusal cannot establish a judgment.

```luau
local comparisons = AgentEval.judge.comparisons(suite, results)
```

### `AgentEval.lute`

Source: [src/agent-eval/lute.luau](../../src/agent-eval/lute.luau).

`services(options?) -> Services`; `loader() -> Loader`; `encode(value) -> string`; `decode(text) -> unknown`; `absolute(path) -> string`; `sha256(bytes) -> string`; `files: Files`; `STAMP: string`

Returns: Lute host bindings for evaluation, filesystem access and serialization.

Failures: File, process and JSON failures follow the supplied services. These bindings grant no external authority.

```luau
local evalLoader = AgentEval.lute.loader()
local services = AgentEval.lute.services()
```
