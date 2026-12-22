# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

## Unreleased

- A device profile has the true size of its device on both hosts. `desktop` and `console` are 1920 by 1080,
  `phone_portrait` is 390 by 763 and `phone_landscape` is 750 by 390. Before, the simulated engine held 1919 by 1080 for
  the first two, and both hosts held 389 by 762 and 749 by 389 for the phones. Studio reported those sizes because it
  shrank the device to its window and rounded it. A headless test now runs the Studio viewport commands of every profile
  unchanged.
- `Roblox.deviceProfiles` and `Lute.scenario.viewport` add `tablet_portrait` (820 by 1180) and `tablet_landscape` (1180
  by 820), recorded from the Studio device `ipad_10th_generation`.
- A profile viewport sets the scaling mode `ActualResolution`, so a frame no longer depends on the size of the Studio
  window. `Lute.studio.checkpoints` reads the scaling mode that Studio had and puts it back during cleanup, also after a
  failed run. `Lute.scenario.viewport` adds `scaling` and `scalingMode`, and `reset` accepts the mode to put back.
- The simulated `StudioDeviceSimulatorService` supports `SetScalingModeAsync` and `GetScalingModeAsync`, and holds every
  built-in Studio device except headsets, 41 in all. Before, it held four. A phone or tablet starts in the orientation that
  Studio gives it, which is Portrait for `iphone_14`. Before, `iphone_14` started in LandscapeLeft.
- In Portrait, `SetResolutionAsync` takes the long side first, as Studio does: `(844, 390)` gives a screen 390 wide. The
  simulated device follows this, and `Lute.scenario.viewport` sends its default request in this order. Before, a
  portrait viewport without a request size did not match in Studio.
- The simulated `StudioDeviceSimulatorService` ends a simulation as Studio does. `StopSimulationAsync()` and
  `SetDeviceAsync("default")` clear the device in every runtime. A runtime created without `client`, such as a booted
  place, gets back the viewport and input values that the device replaced. Before, that runtime kept the device.
  `GetDeviceAsync()` answers `default` when no device is simulated. Before, it raised `unsupported_method`.
- Simulated text has the measurements of engine 0.751 for all 28 recorded faces. The old recordings came from engines
  0.744 to 0.746 on a display at 150% scale, and differ from the current engine at most sizes. Positions now accumulate
  in 1/64 pixel over the whole text, and kerning, ligatures, script changes, wrapping and truncation follow the engine.
- The simulated engine measures unwrapped text with several lines, also below the label. TextScaled follows the engine
  with a size constraint, padding and each automatic size, from the room that the parent leaves at the position and
  anchor of the label.
- Text whose size in Studio is not known raises an error that names the properties, so a check of it cannot pass by
  accident. This covers rich text with TextWrapped and TextTruncate that does not fit, some cut-off plain text and some
  TextScaled labels. See [text layout](docs/api/roblox-fakes.md#text-layout).
- `ui.measureBounds` can return a second value, `{ whole, ink }`, which tells TextScaled whether a word broke and how
  wide the text is without trailing spaces. A provider that returns one value works as before. A
  `ui.truncateBounds` provider now also answers for rich text with TextWrapped.
- The simulated engine measures SourceSansPro, BuilderSans, Fondamento and Michroma at Heavy weight. A missing GUI font
  family at Heavy weight measures as SourceSansPro Heavy. Before, both raised `unsupported_text_metrics`.
- A text face covers every combination of its recorded characters. Before, a symbol that was recorded alone raised
  `unsupported_text_metrics` next to a letter.
- `lute run tools/capture-native-facts.luau <capture-directory>` records text faces, label readings and every built-in
  simulator device from one Studio launch, and resumes an incomplete capture. `tools/pack-native-facts.luau` writes the
  capture into the repository. The native gate measures every recorded fact again and fails on any difference. Before,
  it printed how many text measurements differed and passed. See
  [record native facts](docs/running.md#record-native-facts).
- `Lute.studio.attach` accepts `now` with a custom `transport`. Every session deadline then uses that clock.
- `Checks.publicSurface` accepts a list of reference documents in `docs`, and reports an export that two of them
  document.
- `Checks.lintRules.badStringEscape` accepts `\{` in an interpolated string, where it escapes the brace. Before, it
  reported a valid escape.
- The API reference has one page per root under [docs/api](docs/api.md#shared-setup). `docs/api.md` keeps the task
  index, the shared setup and the type imports.
- The benchmark example counts work steps instead of reading a clock, so it prints the same result on every machine.
  Add `--wall` to measure elapsed time. Specifications of gates, processes and attached sessions prove their deadlines
  with a supplied clock or an event, so a busy machine no longer fails them.

Migration:

- A test with its own fake `transport` that uses a profile viewport, for example with `Lute.scenario.sweep`, must answer
  one more command. Before it sets the viewport, Verify sends `Lute.scenario.viewport.scaling(view)` through
  `execute_luau`. Reply with the text `viewport-scaling:FitToWindow`, or another scaling mode name after the colon.
  Without it, the run stops with `viewport scaling mode is unknown`. The cleanup command is then
  `Lute.scenario.viewport.reset(view, "FitToWindow")` instead of `reset(view)`, and its reply stays `viewport-reset`.
  The simulated engine answers both.
- A check that pins the size of a profile must take the new size: 1920 for 1919, 390 by 763 for 389 by 762 and 750 by
  390 for 749 by 389. A frame that was recorded on a phone profile has the old size, so record it again before you
  compare it with a new one.
- A frame from a profile viewport is as large as the device: `desktop` gives 1920 by 1080. Before, the Studio window set
  the size, for example 1356 by 763. Measure every threshold in pixels again that reads a saved frame: positions, crop
  boxes, minimum widths, heights and areas, and counts of differing pixels. Shares of the frame and colours keep their
  meaning. The capture tool limits a tall frame: `tablet_portrait` gives 750 by 1080. To keep the old frames, copy the
  profile viewport and set `scalingMode` to `FitToWindow`, with `width` and `height` as Studio then reports them.
- A simulated check that pins `TextBounds`, `GetTextBoundsAsync`, `GetTextSize`, an automatic size or a scaled text size
  must take the new value. Read it from the failure or from Studio on a display at 100% scale.
- A cut-off label can be a few pixels wider, because it keeps the space at the end of a line as Studio does. A label
  that now raises `unsupported_text_metrics` or `unsupported_ui_layout` had a size that did not come from Studio. Assert
  `TextFits` for the longest text that must show in full, and check the cut-off text in Studio. To keep a fixed width,
  give a `ui.truncateBounds` provider.
- A simulated check that sets `iphone_14` without an orientation gets 390 by 763. Set `LandscapeLeft` for 750 by 390.
- A call of `SetResolutionAsync` in Portrait that gave the width first must give the long side first.
- A test that expects `unsupported_text_metrics` for a Heavy face or for a recorded symbol next to a letter must expect
  a size.
- A simulated check that expects `GetDeviceAsync()` to raise without a device must expect `default`.
- Links to `docs/api.md` anchors move to the page of the root and keep their anchor. For example,
  `docs/api.md#cases-and-sessions` is now `docs/api/core.md#cases-and-sessions`. The anchors `shared-setup` and
  `type-imports` stay.

  | Sections | Page |
  | --- | --- |
  | Cases and sessions, Assertions and spies, Reports and transport, Execution plans, Host observations | `docs/api/core.md` |
  | `Bdd` entries | `docs/api/bdd.md` |
  | `SimulatedPlayers` entries | `docs/api/simulated-players.md` |
  | Simulated environment | `docs/api/roblox-environment.md` |
  | Reflection and explicit UI fakes | `docs/api/roblox-fakes.md` |
  | Mounted place sources, Native content facts | `docs/api/roblox-place.md` |
  | Host adapters, every `Lute` entry | `docs/api/lute.md` |
  | Scenarios | `docs/api/scenario.md` |
  | Declarative gates | `docs/api/gate.md` |
  | Evidence provenance | `docs/api/evidence.md` |
  | Benchmarks | `docs/api/benchmark.md` |
  | Codecs | `docs/api/codec.md` |
  | Consumer diagnostics | `docs/api/consumer.md` |
  | Agent evaluation | `docs/api/agent-eval.md` |
  | Repository checks | `docs/api/checks.md` |

## 0.20.0

- A missing GUI font family at Heavy weight now follows engine 0.751, which draws it with SourceSansPro Heavy. Before,
  the simulated engine used SourceSansPro Bold, which the engine no longer does. Verify holds no captured metrics for
  SourceSansPro Heavy, so the simulated engine raises
  `unsupported_text_metrics: font rbxasset://fonts/families/SourceSansPro.json/Heavy/Normal` for that label, including
  a RichText Heavy weight on it. Regular and Bold fall back to SourceSansPro Regular and Bold as before.
- The native rich text raster case names what a missing GUI family resolves to. A failure gives the first weight,
  size, width and wrapping that differ, both measurements, and every probed SourceSansPro, BuilderSans and Arimo
  weight that agreed within the probe window. Before, it reported only that the metrics differed.
- The recorded symbol measurements are from engine 0.751. On that engine, a symbol that a family lacks takes its width
  from SourceSansPro at the requested weight. Before, the simulated engine used the Regular width at every weight. The
  SemiBold and Bold faces of BuilderSans, Fondamento, Michroma and Nunito and the Bold face of GothamSSm now measure
  `◉` one or two pixels narrower at most sizes. Fondamento, Michroma and Nunito also change for `→`, `■`, `▲`, `▶` and
  `◆`. Heights are unchanged.
- The native text metrics check compares every recorded symbol measurement of a face before it fails. The failure
  gives the count, the first string and size with both readings, and each string that differs. Before, it stopped at
  the first differing number and named neither the string nor the size.
- `lute run tools/capture-text-measurements.luau <capture-directory>` measures the recorded symbol strings again in
  Studio and writes every face with the native widths, heights and engine version, ready for
  `tools/pack-text-metrics.luau`.
- Migration: a simulated GUI check that measures a missing font family at Heavy weight now fails with
  `unsupported_text_metrics`. Give the label a family that exists, or a weight other than Heavy. A simulated check
  that pins the width of one of the symbols above at SemiBold or Bold must take the new width.

## 0.19.0

- `Scenario` (`src/scenario`) and `SimulatedPlayers` (`src/simulated-players.luau`) are package exports. `Lute.scenario`
  holds `run`, `record`, `sweep`, `checkLock`, `matches`, `missingImages`, `sources` and `viewport`.
  `Core.scenarioResult` and `Core.captureStream` hold the report review and the console capture collector. Before,
  the guides named module paths that the package did not export.
- `Scenario.checkpoints` is the place half of the checkpoint handshake that `Lute.scenario.sources` polls. `hold(name)`
  pauses until the driver acknowledges that name, releases on a timeout or an error, and refuses a repeated name.
  `released()` and `unacknowledged()` report each outcome, so a hold that timed out is never taken for a capture.
  `FIELDS` gives both halves one set of attribute names. Before, each place wrote this handshake by hand.
- `Roblox.deviceProfiles` names simulator devices: `phone_portrait`, `phone_landscape`, `desktop` and `console`.
  `apply` sets one on the simulated device service, `fakes` builds `Roblox.deviceFakes` options, and
  `Lute.scenario.viewport.profile(name)` gives the Studio viewport, so one name selects one device on every host. The
  `desktop` and `console` viewports send `SetResolutionAsync` with 1920 by 1080 and expect the camera to report
  exactly that size. Studio keeps its own camera size for the phone device, so `phone_landscape` and `phone_portrait`
  send no request: their viewports take the new `deviceResolution = true` and expect 749 by 389 and 389 by 762. The
  simulated engine reports 1919 by 1080 for the desktop and console profiles, one pixel under Studio. The simulated
  `StudioDeviceSimulatorService` answers `GetDeviceAsync`. The native conformance run reads back every profile twice
  in sorted order and reports every result.
- `Lute.scenario.sweep` records one scenario across a list of viewports and returns every receipt with the names that
  failed.
- `Scenario.route` runs named waypoints in order over a caller-supplied leg, holds each waypoint checkpoint after
  arrival and lists the checkpoints that were not acknowledged. `traversal` builds the leg from
  `Scenario.walkTraversal`.
- `Scenario.pixels` measures luminance, contrast, chroma and saturation of a decoded frame and the difference between
  two frames. `Scenario.motion` measures range, speed, acceleration, jerk and planted-foot slide over sampled poses.
  They return measurements; the caller sets every limit.
- `Scenario.inputLog` defines version 1 of a line-delimited JSON input log for keys, controller buttons and one touch
  point, and reads, writes, records and replays it. A replay releases every input that the log left held.
- New examples run in the gate: `examples/place-boot.luau`, `examples/simulated-players.luau` and
  `examples/studio-scenario.luau`, which rehearses both halves of a recorded scenario against a scripted Studio
  session. The documentation index lists every guide and example. The laws, the agent evaluation guide and the checks
  guide gain worked material.

Migration:

- `src/scenario/walk-traversal` changed shape as it became public. It was a function, called as
  `require(path)(precisionRadius).run(context, maxSeconds, tickWait, tolerance, arrivalPersistsAfterRelease)`. It is
  now a table: call `Scenario.walkTraversal.run(context, { precisionRadius, maxSeconds, tickWait, tolerance,
  arrivalPersistsAfterRelease })` and `Scenario.walkTraversal.travelSeconds(studs, speed, precisionRadius)`. The walk
  itself is unchanged. This affects only code that required that module path directly.
- Nothing else is removed or renamed. The module paths `src/lute/studio-scenario`, `src/lute/scenario-readback`, the
  other `src/scenario/*` modules, `src/core/scenario-result` and `src/core/capture-stream` still load with unchanged
  functions; prefer the roots above. The `Names` and `Fields` types of `src/lute/scenario-readback` are now the
  `Scenario` root types and accept the same tables.
- `src/benchmark-case.luau`, `-check`, `-store` and `-types` stay as compatibility shims for `src/benchmark`; require
  the `Benchmark` root in new code.
- A simulated place that called `StudioDeviceSimulatorService:GetDeviceAsync()` got `unsupported_method` before and
  now gets the device id while a device is set.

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
