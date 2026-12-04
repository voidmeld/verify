# Verify contributor guide

Verify is a testing library for Luau. It owns host-neutral cases, execution and reports.

## Where things are

| Task and owner | Search from the repository root |
| --- | --- |
| Run and report cases · [API](docs/api.md), [implementation](src/core/init.luau), [specification](tests/adapters.lute.verify.luau) | `git ls-files 'src/core/init.luau' 'tests/adapters.lute.verify.luau'` |
| [Plan execution](docs/execution.md) · [source](src/core/init.luau), [check](tests/execution.verify.luau) | `git ls-files 'src/core/init.luau' 'tests/execution.verify.luau'` |
| [Validate provenance](docs/laws.md) · [source](src/evidence/init.luau), [check](tests/evidence-provenance.lute.verify.luau) | `git ls-files 'src/evidence/init.luau' 'tests/evidence-provenance.lute.verify.luau'` |
| [Evaluate agents](docs/agent-eval.md) · [source](src/agent-eval/init.luau), [check](tests/agent-eval-model.lute.verify.luau) | `git ls-files 'src/agent-eval/init.luau' 'tests/agent-eval-model.lute.verify.luau'` |
| [Run host checks](docs/running.md) · [source](src/lute/init.luau), [check](tests/loader.lute.verify.luau) | `git ls-files 'src/lute/init.luau' 'tests/loader.lute.verify.luau'` |
| [Inspect engine observations](docs/experience.md) · [source](src/roblox/init.luau), [check](tests/ui-audit.verify.luau) | `git ls-files 'src/roblox/init.luau' 'tests/ui-audit.verify.luau'` |
| [Check repository rules](docs/checks.md) · [source](src/checks/init.luau), [check](tests/checks.lute.verify.luau) | `git ls-files 'src/checks/init.luau' 'tests/checks.lute.verify.luau'` |
| Adopt the library · [quickstart](docs/quickstart.md), [consumer skill](.agents/skills/verify/SKILL.md), [task index](README.md) | `git ls-files 'examples/*.luau'` |
| Change contributor instructions · [policy](tools/agentic.policy), [checker](tools/check-agentic.luau) | `rg -n 'missing-route' tools/check-agentic.luau` |
| Validate a change · [Gate](tools/gate.luau) | `rg -n 'agentic' tools/gate.luau` |

## Rules

Follow the [contribution rules](CONTRIBUTING.md#rules) before editing.

## Repository

Follow the [submission procedure](CONTRIBUTING.md#pull-requests).
