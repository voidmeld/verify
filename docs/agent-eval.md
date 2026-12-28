# Agent evaluation

Verify reads saved coding-agent runs, decodes transcripts, plans suites and compares captured screenshots. Consumers own agent execution, hidden checks, credentials, evidence destinations and acceptance policy. The package is [`src/agent-eval`](../src/agent-eval).

## Workflow

An evaluation compares arms, such as a baseline and a treatment, over the same tasks, agents and seeds. Verify fixes the order and the file shapes. Your repository runs the agents.

1. Write a suite file and a thresholds file. The suite names the tasks, the arms, the agents, the seeds and the evidence directory. Commit both before the first run.
2. Write one directory per task with its brief, its optional starter files, its hidden checks and its budgets.
3. Decode the suite and plan it. Each planned run has an `id`, a `path` under the evidence directory, a `seed`, an `order` and a `digest` of its inputs.
4. Execute each planned run in your own harness. Give the agent the brief and never the hidden checks. Run the checks after the agent exits. Write screenshots to `{captures}/<device>/<screen>.png` and interface dumps from `Roblox.uiAudit.collect` to `{outputs}`.
5. Save one `result.json` per run under its `path`, and an `index.json` that lists every run path.
6. Load the saved runs, build the comparisons, judge them and apply your thresholds.
7. Report the verdict, the paired task count, the calibration and the limitations. A `PASS` covers the corpus, not every task.

```luau
local loader = AgentEval.lute.loader()
local suite = AgentEval.decodeSuite(loader.decodeJson(loader.files.read(suitePath)), suitePath, loader)
for _, spec in AgentEval.plan(suite, loader) do
    runAgent(spec)
end
local results = AgentEval.load(evidenceDirectory, loader.files, loader.decodeJson)
local comparisons = AgentEval.judge.comparisons(suite, results)
```

`runAgent` belongs to your repository. A changed brief, check or budget changes the digest of every run that uses it, so a saved result cannot be reused for different inputs.
The [fixtures](../examples/agent-eval/fixtures) hold one baseline and one treatment run of a small task, with stamped transcripts and an interface dump.

## What a result claims

| Field | Meaning | Limit |
| --- | --- | --- |
| `status` | How the run ended: `completed`, `failed`, `timed_out`, `unsupported`, `blocked` or `provision_failed`. | Completion says nothing about correctness. |
| `checksPassed` | Whether every required hidden check passed after the agent exited. | It covers only the checks that the task declares. |
| `exceeded` | The budgets that the run went over. | A run inside its budgets can still fail its checks. |
| `passed` | The verdict that your harness saved for the run. | Verify reads it and does not recompute it. One run is one sample. |
| `captures` | The screenshots that the judge compares, each with a device, a label, a path and a hash. | A capture records pixels. The judgment is separate evidence. |

## Saved runs

`AgentEval.decodeSuite(value, path, loader)` validates suite and task schemas. `AgentEval.plan(suite, loader)` produces the deterministic task, arm, agent and seed order. `AgentEval.lute.loader()` provides file, JSON and hashing helpers.

`AgentEval.load(evidence, files, decode)` reads `index.json` and decodes each referenced `result.json`. Missing files and malformed results raise. `AgentEval.result.decode(value)` validates one saved run. A saved run retains its identity, status, budgets, metrics, hidden check outcomes and captures. A completed agent alone does not establish a passed run.

`AgentEval.transcript.parseClaudeStream(lines, decode)`, `parseCodexStream(lines, decode)` and `parseAgyStream(lines, decode)` decode timed output lines. Missing timing stays unavailable. `AgentEval.adapters.parseStamped(text)` reads optional timestamp prefixes. `AgentEval.adapters.agyPrepare` and `codexArguments` build isolated CLI invocations. `AgentEval.lute.services(options?)` supplies bounded command execution, files, HTTP and timing; its stamped command path preserves arrival times even when the child times out. Consumers supply agent execution and Studio provisioning.

## Judging

`AgentEval.judge.comparisons(suite, results)` builds paired screenshot comparisons. `AgentEval.judge.run(options)` performs blind presentations and saves judgments, optionally running comparisons and presentation orders concurrently when `parallelism`, `spawn` and `wait` are supplied. `AgentEval.judge.load(evidence, files, decode)` validates saved judgments. Model, transport and rubric identities bind cached judgments to their inputs.

`AgentEval.judge.codexCli(options)` and `AgentEval.judge.agyCli(options)` build Codex and Antigravity CLI judge transports with an explicit command executor, file binding, directory, encoder and decoder. `claudeCli` and `anthropic` supply the other retained transports. Callers own commands, credentials and authorization. The command executor receives a finite deadline. It must preserve that bound and command output.

`AgentEval.judge.decodeLabels`, `decodeRubric` and `calibrate` support independent human labels and calibration. A valid presentation alone is not position-controlled evidence. Keep both presentations and all failures.

## Acceptance sweeps

Use an acceptance sweep when a ledger of rows needs captures and independent judges, not a comparison of arms.

1. Check the ledger with [`Evidence.rowPins`](api/evidence.md#evidencerowpins). A passing row must cite proof that exists.
2. Plan the steps that capture each row, and run them with [`AgentEval.sweep`](api/agent-eval.md#agentevalsweep). Use [`Evidence.prejudge`](api/evidence.md#evidenceprejudge) as its `check`.
3. Send each issued group to a judge who did not build the work. Use [`AgentEval.blindPacket`](api/agent-eval.md#agentevalblindpacket) when the judge must recognize something unaided.
4. Save each ruling as a record beside its report, and compile them with [`AgentEval.ledger`](api/agent-eval.md#agentevalledger).
5. Review the diff before you apply it. The compiler checks independence from the declared sessions. It cannot prove who judged.

## Statistics and interface audit

`AgentEval.stats` provides medians, means, percentiles and seeded bootstrap intervals. Consumers own thresholds and acceptance reports. Samples describe the measured corpus; they establish no population claim by themselves.

`Roblox.uiAudit.collect` observes an interface tree. `Roblox.uiAudit.decode` validates saved dumps and `analyze` computes rule findings. These observations do not prove rendering, input quality or visual judgment.

See the [API reference](api/agent-eval.md#agent-evaluation) for the remaining exports and the [verification laws](laws.md) for evidence limits.
