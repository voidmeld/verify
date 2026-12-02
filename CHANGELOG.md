# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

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
