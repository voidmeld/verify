# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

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
