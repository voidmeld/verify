# AgentEval API

`AgentEval` plans, runs, records, and judges coding agents ([agent evaluation guide](../agent-eval.md)).

## Agent evaluation

### `AgentEval.SCHEMA_VERSION`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).
`SCHEMA_VERSION: number` — `1`, the evaluation suite schema version.

### `AgentEval.decodeSuite`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).
`decodeSuite(value, path, loader) -> Suite` — validates suite schema, budgets, arms, task references, and file manifests.

### `AgentEval.plan`

Source: [src/agent-eval/model.luau](../../src/agent-eval/model.luau).
`plan(suite, loader, selection?) -> { RunSpec }` — builds deterministic task/arm/agent/seed combinations with input digests.

### `AgentEval.load`

Source: [src/agent-eval/judging.luau](../../src/agent-eval/judging.luau).
`load(evidence, files, decode) -> { RunResult }` — loads and validates saved runs from an evidence directory.

### `AgentEval.adapters`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).
`parseStamped(text)`; `codexArguments(request, mcp?, decode)`; `agyPrepare(request, mcp?, files, encode, decode)`; `agyUserMessage(prompt)` — stamped line parsing and Codex/Antigravity CLI argument builders.

### `AgentEval.transcript`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).
`parseClaudeStream(lines, decode)`; `parseCodexStream(lines, decode)`; `parseAgyStream(lines, decode)`; `total(usage) -> number` — parses agent streams into events, usage, timings, and parse failures.

### `AgentEval.base64`

Same table as [`Codec.base64`](codec.md#codecbase64) (invalid padded base64 returns `nil`).

### `AgentEval.random`

Source: [src/core/random.luau](../../src/core/random.luau).
`hash(value)`; `derive(seed, label)`; `generator(seed) -> { next, integer, clone }` — deterministic non-cryptographic PRNG (invalid seeds or reversed ranges raise).

### `AgentEval.stats`

Source: [src/agent-eval/stats.luau](../../src/agent-eval/stats.luau).
`mean(values)`; `median(values)`; `percentile(values, rank)`; `bootstrap(options) -> Interval` — summary statistics and seeded confidence intervals (empty inputs return `nil`; invalid params raise).

### `AgentEval.result`

Source: [src/agent-eval/result.luau](../../src/agent-eval/result.luau).
`decode(value) -> RunResult`; `SCHEMA_VERSION: number` — validates saved run check, capture, timing, and usage fields.

### `AgentEval.judge`

Source: [src/agent-eval/init.luau](../../src/agent-eval/init.luau).
`compare`, `parseVerdict`, `anthropic`, `claudeCli`, `codexCli`, `agyCli`, `comparisons`, `run`, `load`, `decodeLabels`, `decodeRubric`, `calibrate`, plus `DEFAULT_MODEL`, `DEFAULT_CODEX_MODEL`, `DEFAULT_CODEX_EFFORT`, `DEFAULT_AGY_MODEL`, `DEFAULT_AGY_EFFORT`, `DEFAULT_RUBRIC`. Blinded comparisons, bounded judge transports, and rubric calibration (invalid verdict text returns `nil, reason`; transport refusals never pass).

### `AgentEval.lute`

Source: [src/agent-eval/lute.luau](../../src/agent-eval/lute.luau).
`services(options?)`; `loader()`; `encode`; `decode`; `absolute`; `sha256`; `files`; `STAMP` — Lute host bindings for evaluation, filesystem, and JSON (grants no external authority).
