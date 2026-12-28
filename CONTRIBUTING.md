# Contributing to Verify

Thank you for your interest in Verify. This guide explains how to set up a
checkout, how to check a change and how to send it.

## Setup

1. Install [Rokit](https://github.com/rojo-rbx/rokit).
2. Run `rokit install` in the repository root. This installs the pinned tools
   from `rokit.toml`: Lute, luau-lsp, StyLua and Rojo.
3. Run `lute setup` to install the Luau SDK type definitions.

## Rules

Apply the [agentic standard](https://github.com/voidmeld/execute/blob/main/docs/AGENTIC-STANDARD.md) to every instruction file, and run `lute run tools/check-agentic.luau` after editing one.

Consumers own discovery, authorization, host operations, destinations and release acceptance.
For public contracts, read only the task area in the [API reference](docs/api.md).

The repository owner sets the scope of each change. [Laws](docs/laws.md) own lifecycle and evidence. Each fact has one owning document.

- Make the smallest useful change. Test real success and failure boundaries.
- Before you remove a surface, inspect its executable, dynamic, generated, CLI and documented consumers. Its tests and exports alone do not justify keeping it.
- Repair a current consumer before you add machinery.
- Use `@self/child` inside directory modules. Use sibling-relative imports in portable leaves.
- Core imports only core siblings. Core has no host services.
- Add no source comments except compiler and tool directives.
- Add no third-party source and no dependencies. `pkg.luau` is the package manifest; keep its `dependencies` empty.
- Keep consumer identity, credentials, policy and milestones out of this repository. Keep comparisons with other frameworks out of this repository.

### Repository

Do not change verified bytes after the gate. Reuse evidence while its inputs stay unchanged.
Report the changed behavior, the validation and the limits.
A narrowed run is not the gate. A headless pass proves no engine, media, input or release claim.

Preserve the [MIT provenance](PROVENANCE.md). Keep history append-only unless the Owner authorizes a rewrite.
Consumers follow the [Verify skill](.agents/skills/verify/SKILL.md).

Every maintained Luau file requires `--!strict`, zero explicit `any` and zero type assertions
(`::`), including concrete casts. The required gate rejects violations without a baseline or exemptions.

## Check a change

- While you edit, run `lute run tools/gate.luau --tier fast`, or one
  specification with `lute run tools/gate.luau --only specs --file tests/name.verify.luau`.
- In a specification, boot a simulated client with `tests/client-probe.luau` and use the
  small helpers in `tests/brief.luau`. Do not copy their code into the specification.
- After you add or remove a specification, run
  `lute run tools/check-test-manifest.luau --write`.
- Commit the change. Then run `lute run tools/gate.luau` once on the clean
  commit. The full gate includes a fresh-clone check, so it must run on a
  committed tree. A change to a launcher or to the engine also needs
  `lute run tools/gate.luau --native`, which uses a Roblox Studio host.

[The repository gate](docs/running.md#repository-gate) describes each check and
its limits.

## Pull requests

- Open a pull request against `main`. Do not push to `main` directly.
- The required `Gate` check must pass before a pull request can merge.
- Follow the [pull request template](.github/pull_request_template.md).
  A list of changed files is not a description.
- Keep one change in one pull request.

## License

Verify is licensed under the [MIT License](LICENSE). By contributing, you agree
that your contributions are licensed under the same license.
