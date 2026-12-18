# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

## Unreleased

## 0.18.2

- On macOS and Linux, Verify now stops the timeout timer when a bounded command finishes early. Large test runs no longer leave idle timer processes running until their deadlines.

## 0.18.1

- Attached Studio captures now specify the edit or client data model so hosts that require it can return images.

## 0.18.0

- `studio-scenario.record` records an attached Studio scenario as sealed checkpoint evidence: it checks the caller-held lock, prepares the build and commands, sets up a bounded device viewport with separate requested and observed sizes, and judges the run with its frames, clips and verdict together. `run` keeps its return values, and with no viewport configured the simulator stays untouched.

## 0.17.0

- `Lute.cloudChecks` runs an explicit set of side-effect-free specs and journeys from one Open Cloud model.
  `trial`, `observe` and `register` record a parity registry from a local run and two matching cloud runs;
  `select` admits only registered files whose digests still match. `plan` packs the groups into batches within
  per-task limits, `build` writes the entry, module tree and binary model, `dispatch` sends them through one
  bundle host call, and `reports` returns validated reports by group with failing verdicts kept. `deliver` checks
  one whole-spec report for a worker batch. Before, a caller that offloaded gate specs to the
  [bundle host](docs/execution.md#bundle-host) wrote its own bundler, packer and report checks.
  See [cloud checks](docs/execution.md#cloud-checks).
- The bundle host input takes optional `onBatch(index, result)`, called as each batch settles, including faults.
  A callback error raises after in-flight batches settle and never resubmits a task.
- `Checks.countBaseline` reports totals and rejects new or increased counts per file.
  `Checks.exemptions` requires a reason of a caller-selected length for each allowance.
  `Checks.sourceHost` connects the portable source scanner to the Lute filesystem.

## 0.16.0

- `Lute.studio.launch` takes `device`. It sets the Studio device simulator in Edit and checks the readback, as
  `Lute.studio.run` does, so a checkpoint scenario can run on a phone or console profile. A device that does not read
  back stops the launch.

## 0.15.0

- `Checks.agentic` counts skill descriptions per skills folder and charges the cold-context budget only the largest
  folder. A skills folder is the directory that holds the `<name>/SKILL.md` folders, such as `.agents/skills` and
  `.claude/skills`. Before, a skill advertised from two folders was charged twice, although a harness discovers
  skills in one folder. A policy with one skills folder gets the same total as before. Every other skill rule still
  applies to each listed skill in every folder.
- The `cold-context` line names the charged folder and its bytes, as in
  `cold-context 2039/4096 bytes with .agents/skills descriptions 75`. A `cold-budget` finding lists each skills
  folder as `<folder> descriptions <bytes> charged` or `not charged` in place of one entry per skill. The returned
  cold context gains `skills = { folder, bytes }`.
- This repository adds `CLAUDE.md`, which imports `AGENTS.md`, and a `.claude/skills/verify/SKILL.md` pointer to the
  consumer skill. The package does not ship either file.

## 0.14.0

- A benchmark spec accepts `host = { load, maximumLoadPerCore? }`, a guard against a busy host. `load()` returns
  `{ average, cores }`, or nil when the host cannot tell. Verify reads it before the warmup and after the samples.
  A load above `cores * maximumLoadPerCore` (default 1) leaves the case unsupported with
  `measurement:host_contended`, which prints the load, the core count, the limit and the next step in place of a
  budget verdict. A host that is contended before the warmup skips the workload. A wall-clock budget on a shared
  machine failed changes that touched no measured code; such a case now states the real reason and still does not
  pass. A spec without `host`, or a probe that returns nil, behaves as before.
  See [host contention](docs/experience.md#host-contention).

## 0.13.1

- The Codex judge binding defaults to `gpt-6.3-astra` instead of `gpt-6.2-sol`, so a judge run that names no
  model uses the current generation. Pass `model` to keep another one; `DEFAULT_CODEX_EFFORT` stays `medium`.

## 0.13.0

- Open Cloud tasks accept a reusable binary input and can download binary output.
  The [bundle host](docs/execution.md#bundle-host) runs batches from one model upload on
  exact place versions and returns run-bound reports, failure logs and attempt timings.

- Every InputObject answers `IsModifierKeyDown(Enum.ModifierKey)` instead of raising `unsupported_method`, so a
  handler that reads Shift, Ctrl, Alt or Meta can run. An open simulated input host answers from its held keys;
  without one the answer is false. `Environment.provideModifierKeys` lets another input source answer instead.
- The simulated input host feeds InputActions from mouse, wheel, keyboard, gamepad and touch input as Studio 0.749
  measured. `MousePosition`, `MouseLeftButton`, `MouseRightButton`, `MouseWheel`, `TouchPosition`, `TouchDelta` and
  `TouchPinch` bindings no longer raise `unsupported_simulated_input`. The right mouse button is supported, with
  MouseButton2 click events on buttons. `secondFinger` drives a second touch.
- Only presses are consumed: an action whose press reached it is released when a focused TextBox or native selection
  takes the key-up, and composites and modifiers ignore presses that did not reach actions.
- Escape no longer reaches InputActions, and Tab reaches them only with the PlayerList CoreGui disabled. W, A, S and D
  move native selection like the arrows. ButtonR2 is consumed while a GuiObject is selected and clicks the selected
  button. The place runtime's `StarterGui` keeps `SetCoreGuiEnabled` state.
- Unmeasured set-ups raise: a right press on GUI other than a button, two-finger touches involving GUI with touch
  actions bound, and pointer or touch bindings on an action of the wrong Type.

## 0.3.2

- A Studio checkpoint drive ends at once with status `refused` when its poll reports `refused`, instead of polling a
  scenario that can never start until the deadline.

## 0.3.1

- The base simulated environment answers `Players:GetPlayers`, `GetPlayerByUserId` and `GetPlayerFromCharacter` from the
  service's Player children. Before, only a place runtime did, and a bare environment raised `unsupported_method`.
  A configured fake or method double still wins. The place runtime now relies on the shared default.

## 0.3.0

- `Core.steps` runs dependent steps on one subject. With collection on, a failed step is recorded,
  later steps that need it are skipped with the blocker named, and a recovery callback chooses to
  continue, continue on a replaced subject (each later row is marked unsafe), or stop. A consumer that
  ran a long scripted session kept its own copy of this bookkeeping.

## 0.2.2

- The Player host works on a Mac where Roblox keeps its idle tray Player running. That process takes the deep link
  itself, so no new process appeared and every launch was refused. The launcher now adopts the one idle Player
  when no new process appears within five seconds, reads each Player log it opened since the launch, and closes it.

## 0.2.1

- The command-line Player host no longer copies the Player's raw log into the run directory. A Player log can hold
  account session details, and the report it needs is already extracted in memory. `Lute.player.run` still takes
  `logPath` for a caller that asks for it.

## 0.2.0

- `Roblox.playerEntry` lets a published test place answer the Player host: `launch` reads the launch data the host
  sent, and `run` runs the selected cases and emits the run-bound report. Each consumer wrote this parsing and
  framing itself, so a place that missed one rule produced a report the host refused.

## 0.1.1

- The package publishes the consumer skill (`.agents/skills/verify`).
- `gate --rerun` reads an earlier outcome that contains `build` or `benchmark` producers. The
  outcome parser accepted only `command`, `tests` and `native`, so such a gate could not rerun.

## 0.1.0

- First versioned release. Verify is a `lute pkg` package: `pkg.luau` declares the package, and
  consumers install it with `lute pkg install --vendor`.
- Requires Lute `1.0.1-nightly.20261120` or newer.
