# API reference

Verify gives each case an isolated lifecycle and records its result in a report.
Start with cases and assertions.
Use sessions, plans and host adapters to coordinate sources or collect observations on another host.

| Task | Start here |
| --- | --- |
| Write and run a case | [Cases and sessions](api/core.md#cases-and-sessions) |
| Run dependent steps and keep every failure | [`Core.steps`](api/core.md#coresteps) |
| Compare values or record calls | [Assertions and spies](api/core.md#assertions-and-spies) |
| Read, validate or combine results | [Reports and transport](api/core-reports.md#reports-and-transport) |
| Schedule work across hosts | [Execution plans](api/core-reports.md#execution-plans) |
| Boot a mounted project | [Mounted place sources](api/roblox-place.md#mounted-place-sources) |
| Load Luau modules and fixtures | [Lute loader](api/lute.md#luteloader) |
| Encode bytes or read XML | [Codecs](api/codec.md#codecs) |
| Judge observations that a host collected | [Host observations](api/core-reports.md#host-observations) |
| Prove that evidence is current, intact, reviewed and complete | [Evidence provenance](api/evidence.md#evidence-provenance) |
| Compare captures with design targets | [`Evidence.design`](api/evidence.md#evidencedesign) |
| Plan captures or move reports from a native host | [Host adapters](api/lute.md#host-adapters) |
| Drive, record or measure a Studio scenario | [Scenarios](api/scenario.md#scenarios) |
| Run several simulated clients against one authority | [`SimulatedPlayers.run`](api/simulated-players.md#simulatedplayersrun) |
| Boot one project as a server with isolated clients | [`Roblox.bootMultiplayerPlace`](api/roblox-place.md#robloxbootmultiplayerplace) |
| Test engine-facing logic without Roblox | [Simulated environment](api/roblox-environment.md#simulated-environment) |
| Compose reflection, UI fakes and the engine seam | [Reflection and explicit UI fakes](api/roblox-fakes.md#reflection-and-explicit-ui-fakes) |
| Capture native models, meshes and animations for the engine double | [Native content facts](api/roblox-place.md#native-content-facts) |
| Score a Roblox interface or evaluate coding agents | [Agent evaluation](api/agent-eval.md#agent-evaluation) |
| Capture and judge a ledger of acceptance rows | [Acceptance sweeps](api/agent-eval.md#acceptance-sweeps) |
| Score decoded frames or recorded sound | [Frame and audio metrics](api/codec.md#frame-and-audio-metrics) |
| Measure an interface, a camera or a cast in a session | [Session measurements](api/scenario.md#session-measurements) |
| Measure benchmark samples and regressions | [Benchmarks](api/benchmark.md#benchmarks) |
| Inspect consumer specifications | [Consumer diagnostics](api/consumer.md#consumer-diagnostics) |
| Check a repository | [Repository checks](api/checks.md#repository-checks) |

## Shared setup

Require a public root from your pinned Verify copy.
Do not require private implementation modules for runtime operations.
Types not aliased by a root remain in their defining modules.

| Name | Entry | Host | Reference |
| --- | --- | --- | --- |
| `Core` | `src/core` | Any | [Cases and assertions](api/core.md), [reports and execution](api/core-reports.md) |
| `Bdd` | `src/bdd.luau` | Any | [Bdd](api/bdd.md) |
| `Roblox` | `src/roblox` | Any | [Environment](api/roblox-environment.md), [reflection and fakes](api/roblox-fakes.md), [devices and input](api/roblox-input.md), [places](api/roblox-place.md) |
| `Lute` | `src/lute` | Lute | [Lute](api/lute.md) |
| `Codec` | `src/codec` | Any | [Codec](api/codec.md) |
| `Gate` | `src/gate` | Host side | [Gate](api/gate.md) |
| `Evidence` | `src/evidence` | Host side | [Evidence](api/evidence.md) |
| `Benchmark` | `src/benchmark/init.luau` | Host side | [Benchmark](api/benchmark.md) |
| `Consumer` | `src/consumer` | Any | [Consumer](api/consumer.md) |
| `AgentEval` | `src/agent-eval` | Lute | [AgentEval](api/agent-eval.md) |
| `Checks` | `src/checks` | Lute | [Checks](api/checks.md) |
| `Scenario` | `src/scenario` | Any | [Scenario](api/scenario.md) |
| `SimulatedPlayers` | `src/simulated-players.luau` | Any | [SimulatedPlayers](api/simulated-players.md) |

Examples use the package names in this table. Bind the packages that each example uses.
For a file under this checkout's `examples` directory, use:

```luau
local Core = require "../src/core"
local Bdd = require "../src/bdd"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Codec = require "../src/codec"
local Gate = require "../src/gate"
local Evidence = require "../src/evidence"
local Benchmark = require "../src/benchmark"
local Consumer = require "../src/consumer"
local AgentEval = require "../src/agent-eval"
local Checks = require "../src/checks"
local Scenario = require "../src/scenario"
local SimulatedPlayers = require "../src/simulated-players"
```

These are fragments unless the text says otherwise.
A name such as `host`, `benchmarkSpec` or `outputDirectory` is a caller-supplied input of the stated type.
Short type names refer to the defining module linked in each entry.
Use the root aliases when available.
Examples in one entry do not share local variables with another entry.
Transport examples use `lines`, `records` and `segments` from the preceding transport entries.
`report` is a standard report from a harness run.
`harness` is an open harness. `now` is a monotonic clock.
`waitOps` supplies `now` and `sleep`.
The [quickstart](quickstart.md) and [examples](../examples) provide complete programs.
The [laws](laws.md) own lifecycle and evidence requirements.

The page of a root owns its public signatures, return values and failure behavior.
`tools/check-public-surface.luau` checks the export headings of every page for missing, stale or repeated entries.
It checks coverage, not the correctness of prose or examples.

## Type imports

Types are declared beside their implementation. Root packages expose selected aliases.
For example, `Lute` exports `PlatformOptions`; `src/lute/studio.luau` declares `Options` and `HostOptions`.
Use a defining module only when its type is absent from the public root.
See the [terms](README.md#terms) for shared technical names.
