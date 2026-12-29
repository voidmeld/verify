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

## Acceptance sweeps

These modules plan captures for acceptance rows, hide what a judge must not know, and compile the rulings. The caller owns the rows, the captures, the judges and the ledger file. See the [guide](../agent-eval.md#acceptance-sweeps).

### `AgentEval.sweep`

Source: [src/agent-eval/sweep-runner.luau](../../src/agent-eval/sweep-runner.luau).
`fresh(identity) -> SweepCheckpoint`; `decode(value) -> SweepCheckpoint`; `resume(saved?, identity, plan) -> SweepCheckpoint`; `run(plan, checkpoint, deps, options?) -> SweepReport`; `tally(plan, checkpoint) -> Counts`; `standings(plan, checkpoint) -> { Standing }`; `groups(plan, checkpoint) -> { SweepGroup }`

Runs one capture at a time and saves the checkpoint around every step, so a stopped sweep resumes.
- `SweepPlan` is `{ batches ({ id, steps ({ id, view, samples?, group? }) }), rows ({ id, views, steps, held? }) }`.
- `SweepDeps` is `{ capture, check, save, now, recover?, enter?, leave?, issue?, halted?, log?, pruneGroup? }`. `capture` returns `{ state ("captured"|"failed"|"stalled"), detail, directory?, retry? }`. `check` returns `"clean"` or `"refused"` with a reason. When a failed step has `group` and `pruneGroup(step, detail)` returns `true`, remaining `"waiting"` siblings in the same batch and group fail as skipped after the canary.
- A stall retries up to `attempts` (2) and then blocks the sample. `stalls` (2) blocked samples in a row end the batch until the next resume. A failed or refused sample keeps its state on resume.
- `enter` may return a reason to wait. The batch then moves to the end of the queue once. `leave` always runs after `enter` succeeds.
- `issue` receives each group of rows whose captures are all clean, once. `complete` needs every sample clean, no problem and no halt.
- `resume` refuses a checkpoint with another identity or an unplanned sample.

### `AgentEval.blindPacket`

Source: [src/agent-eval/blind-packet.luau](../../src/agent-eval/blind-packet.luau).
`build(lineup, { seed, frames }) -> BlindPacket`; `write(root, keyPath, packet, files, encode) -> ()`; `decodeKey(value) -> BlindKey`; `grade(key, reviews, { reviewers, agree }) -> BlindGrade`; `shuffle(items, seed) -> { T }`

Gives every item of a lineup a seeded code and copies its frames under that code.
- `BlindLineup` is `{ name, prompt, items ({ id, answer, prefix?, shots ({ frame, file }) }) }`. `frames[view][frame]` is the source path.
- `build` raises for a missing frame. It also raises when one item of a prefix group has other file names or extensions than the rest, because they would give it away.
- `write` refuses an existing packet directory and a key path inside it. The prompt text is the caller's, so keep hints out of it.
- `grade` passes when enough reviewers answered and each item was named by at least the `agree` share.

### `AgentEval.ledger`

Source: [src/agent-eval/ledger-compiler.luau](../../src/agent-eval/ledger-compiler.luau).
`compile(sources) -> LedgerResult`; `cachedVerify(verify, options) -> verify`; `decodeRecord(value) -> LedgerRecord`; `reportReader(idPattern) -> (report) -> { [id]: verdict }`; `dashboard(title, result, groupOf?) -> string`; `restate(line, status) -> string`; `diff(document, edits, context?) -> string`

Compiles judge records and their reports into one standing per row: `cleared`, `partial`, `rebuild`, `unproved` or `unjudged`.
- A record is `{ run, judgedAt, commit, builder, judge, report, reportSha256, captures ({ directory, view }), rows ({ id, verdict, views, findings? }) }`. Seats are `{ family, session }`.
- `sources` is `{ rows, records, reports, now, since?, passes? (2), judges?, decode, hash, readReport, verify }`. `verify(record)` returns `{ views, marks, problems }`, where a mark identifies one captured run or its media. `cachedVerify(verify, { store, mediaDigest })` memoizes passing `Evidence` in `store` keyed by `(run, commit, reportSha256, mediaDigest)`.
- A row clears after `passes` independent passes in a row. Two passes that share a judge session, a report, a time or a mark count once. Any other ruling starts the count again.
- A pass needs an unqualified pass in the report, every required view judged and every view verified. A judge from the builder's family or session never counts.
- A report that no record claims is a problem, and its rejections hold their rows. `complete` needs every row cleared and no problem.
- `restate` and `diff` build the text of a ledger edit. Verify writes no ledger.
