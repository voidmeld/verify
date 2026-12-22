# Verify contributor guide

Verify is a testing library for Luau. It owns host-neutral cases, execution and reports.

## Where things are

| Task and owner | Search from the repository root |
| --- | --- |
| Run and report cases · [API](docs/api.md), [implementation](src/core/init.luau), [specification](tests/adapters.lute.verify.luau) | `rg -n "runCases" src/core` |
| [Plan execution](docs/execution.md) · [source](src/core/execution.luau), [check](tests/execution.verify.luau) | `rg -n "execute" src/core/execution.luau` |
| [Validate provenance](docs/laws.md) · [source](src/evidence/init.luau), [check](tests/evidence-provenance.lute.verify.luau) | `rg -n "seal|validate" src/evidence/init.luau` |
| [Evaluate agents](docs/agent-eval.md) · [source](src/agent-eval/init.luau), [check](tests/agent-eval-model.lute.verify.luau) | `rg -n "decodeSuite|judge" src/agent-eval/init.luau` |
| [Run host checks](docs/running.md) · [source](src/lute/init.luau), [check](tests/loader.lute.verify.luau) | `rg -n "evidenceStore|player" src/lute/init.luau` |
| [Inspect engine observations](docs/experience.md) · [source](src/roblox/init.luau), [check](tests/ui-audit.verify.luau) | `rg -n "bootPlace|buildPlaceTree" src/roblox/init.luau` |
| [Drive scenarios](docs/scenarios.md) · [source](src/scenario/init.luau), [check](tests/scenario-checkpoints.lute.verify.luau) | `rg -n "hold|sweep" src/scenario/checkpoints.luau src/lute/studio-scenario.luau` |
| [Declare scenario checks](docs/scenarios.md#declare-the-checks) · [source](src/scenario/checks.luau), [check](tests/scenario-checks.verify.luau) | `rg -n "define|judge" src/scenario/checks.luau` |
| [Walk, press and compare runs](docs/scenarios.md) · [source](src/scenario/control.luau), [check](tests/scenario-control.verify.luau) | `rg -n "^local function (run|press|compare)" src/scenario` |
| [Plant faults](docs/scenarios.md#prove-that-the-checks-can-fail) · [source](src/lute/faults.luau), [check](tests/faults.lute.verify.luau) | `rg -n "uncaught" src/lute/faults.luau` |
| [Check repository rules](docs/checks.md) · [source](src/checks/init.luau), [check](tests/checks.lute.verify.luau) | `rg -n "require" src/checks/init.luau` |
| Adopt the library · [quickstart](docs/quickstart.md), [consumer skill](.agents/skills/verify/SKILL.md), [task index](README.md) | `ls examples` |
| Change contributor instructions · [policy](tools/agentic.policy), [check](src/checks/agentic.luau) | `lute run tools/check-agentic.luau tools/agentic.policy` |
| Validate a change · [Gate](tools/gate.luau) | `lute run tools/gate.luau` |

## Rules

Follow the [contribution rules](CONTRIBUTING.md#rules) before editing.

## Repository

Follow the [submission procedure](CONTRIBUTING.md#pull-requests).
