---
name: verify
description: Use when authoring, running or interpreting Verify workloads in a consumer.
---

# Verify consumer guide

Verify provides the lifecycle and the reports.
The consumer owns the work, locator resolution, host operations, external changes and credentials.
A capability describes what a host can observe. It grants no permission.
The [terms](../../../docs/README.md#terms) define each word that this guide uses.

## Start

1. Find the public root that you need. The [API setup](../../../docs/api.md#shared-setup) lists every root.
2. Find the committed manifest or plan and a nearby specification.
3. Read the gate instructions of the consumer and the relevant [documentation entry](../../../README.md#documentation).
4. Run `lute run tools/verify-check.luau --ruleset <generic|roblox> <source-root>` when the consumer provides that command.

## Never

- Do not import internal modules.
- Do not infer undocumented APIs.
- Do not use suffix discovery as a gate.
- Do not call an unsupported or narrowed run a pass.

## Route by task

| Task | Document |
| --- | --- |
| Run cases | [Run cases](../../../docs/running.md). Use the shared command. Do not copy launcher or report glue into the consumer. |
| Write a case | [API](../../../docs/api.md) |
| Build a plan, host, worker, retry, fixture or selection policy | [Execution](../../../docs/execution.md) |
| Run the same case locally and in Roblox | [One case model](../../../docs/experience.md#one-case-model). Do not create a second case authoring model. |
| Test Roblox UI or engine code under Lute | [Reflection snapshots](../../../docs/api/roblox-fakes.md#reflection-snapshots) and [datatypes](../../../docs/api/roblox-environment.md#datatypes). Supply a captured snapshot from Studio. Load code under test with `Lute.loader`, which gives it the datatype `typeof`. |
| Assert on a built model or place | [Model files](../../../docs/api/lute.md#lutemodel). Build the XML format. |
| Drive or record a Studio scenario | [Scenarios](../../../docs/scenarios.md) |
| Boot a Rojo project headless | [Place boot](../../../docs/experience.md#headless-place-boot) |
| Test several clients headless | [Multiplayer places](../../../docs/multiplayer.md) |
| Coordinate native clients | [Multiplayer](../../../docs/running.md#multiplayer) |
| Simulate several players | [`SimulatedPlayers.run`](../../../docs/api/simulated-players.md#simulatedplayersrun) |
| Implement a host | [Host boundary](../../../docs/execution.md#host-boundary) |
| Seal or judge host observations | [Host observations](../../../docs/api/core-reports.md#host-observations) and [evidence provenance](../../../docs/api/evidence.md#evidence-provenance) |
| Judge a player-visible shot or motion clip | [Player-visible review](../../../docs/api/evidence.md#player-visible-review) |
| Check a capture against a design document | [`Evidence.design`](../../../docs/api/evidence.md#evidencedesign) |
| Limit file and repository growth | [Bloat policy](../../../docs/checks.md#bloat-policy) |
| Read a report or its claim | [API](../../../docs/api.md) and [laws](../../../docs/laws.md) |
| Evaluate coding agents or audit a Roblox interface | [Agent evaluation](../../../docs/agent-eval.md). Supply the tasks, arms, hidden checks and thresholds. Own execution and acceptance in the consumer. |

## Finish

1. Run focused checks for the assigned claim.
2. Run the complete gate of the consumer once on the final bytes. Do not repeat an unchanged gate.
3. Check provenance, source-loading failures, declared capabilities and limitations.
4. If a capability or a setup is missing, do not claim the affected result. Report the cause.
5. Report the exact checks and exit codes, the report path, the covered claims and the remaining gaps.

A passing count alone does not prove a complete claim.
