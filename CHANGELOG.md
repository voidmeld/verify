# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

## Unreleased

- A command that a signal killed no longer counts as passed. In every release from 0.1.0 to 0.20.0, `Lute.bounded` and
  the gate read exit code 0 when their watchdog shell was killed on macOS or Linux, so a gate could pass although the
  command never finished. The `tree` watchdog did the same for the command itself. Such a command now fails with exit
  code 128 plus the signal, for example 137. The host refuses the report of a killed worker, even a complete one, and an
  agent run fails when its recorder was killed. Rerun a gate whose machine killed processes, for example for lack of
  memory.
- The workers of a killed gate now end within seconds. Before, a kill of the gate left them running until their time
  limit, and on macOS and Linux often without any limit, because their timer ended when it wrote to the closed pipe of
  the gate. The Windows watchdog has the same check. Its tests use a stand-in for `taskkill` and have not run on Windows.
- A checkpoint drive takes `observers`. Each one installs Luau on the client or the server during the first hold and is
  read at a named hold or before Play stops. The outcome holds one entry per observer in `observations`, with its text or
  the reason that it was not read. A recorded scenario saves and seals each text and fails when an observer was not read,
  came too late or returned nothing. Before, a caller wrapped the session and the poll commands to do this.
- `Scenario.metrics` limits a value from below. A summary has `min`, and a limit takes `min` and `count`, the number of
  samples that the series needs. A limit now fails an empty series, a sample that is not a number and every part that a
  series breaks, not only the first. `decode` reads published summaries.
- A limit on `over` fails a series that was reduced without a threshold. Before, `over = 0` passed for any samples. A
  summary holds its `threshold`.
- `Scenario.checks` declares what a run must prove: check names with metric limits, and names that host code reports.
  `judge` compares numbers and rows and needs no host. A declared check that nothing reported fails, and so does a row
  that repeats or that no check declares. `Lute.scenario.record` and `sweep` take the declaration as `checks` and judge
  the `measurements` and `rows` that the caller's `judge` returns. The judgment then needs no `ok`.
- `Lute.scenario.record` writes `run.json` as soon as it reserves the directory, with the stage `started`. It replaces
  that with the reason and the step when the lock, attachment, place, build or preparation fails, and keeps the drive
  data when a later step fails. Before, such a run left an empty directory. A sweep entry for it now has a receipt, which
  names the step in `stage`.
- Every checkpoint that a drive saw needs a frame. Before, a missed hold or a failed capture passed when `expected` did
  not name the checkpoint. `Scenario.checkpoints` numbers its holds and the poll reports them, so a hold that began and
  ended between two polls also fails the receipt.
- `Scenario.runRecord.refusal` says why a receipt is no evidence: its drive did not finish, a check was not reported or
  something other than a check failed. A receipt lists those last reasons in `unusable`. Sweeps and
  `Lute.scenario.readRun`, which reads a saved receipt, both use this function.
- `detail` in a receipt and in a sweep entry lists every reason that a run failed. Before, a run that its judge rejected
  gave the detail `done`. A receipt returns its check rows in `checks`.
- `Lute.scenario.sweep` takes `axes`, such as an hour or a character, and records every combination with the viewports.
  Each callback gets the case as its last argument, and the receipt holds the values in `case`.
- `Scenario.checkpoints` calls `onHold` before it publishes the hold. Before, a driver could capture the scene while
  `onHold` still prepared it. A hold that raises writes its error to the run folder, and the driver ends the run with it.
- `emitter.activeNow()` is the checkpoint clock without the time spent in holds.
- A checkpoint whose hold ended before the driver released it is marked `late` and fails the receipt. Before, the driver
  accepted a frame that could show a scene that had moved on.
- A judge field that uses a reserved name or cannot be written as JSON, and a malformed judgment, fail the receipt with
  a reason. Before, they raised after the run and left no `run.json`.
- The scenario types fit strict code in a Roblox place. `Scenario.checkpoints.attributesOf` takes a real `Folder`, a
  `Clock` takes `task.wait` as `sleep`, and names, fields, limits, declarations, observers and clips may be frozen
  tables. The gate type-checks a place script against the engine's signatures. From luau-lsp 1.71.0, a table that leaves
  out optional fields needs its type on the variable, for example `local CLOCK: Scenario.Clock = { ... }`.
- The type that `Roblox.environmentEngine` returns names the optional `readProperty`, `writeProperty` and `phase`, so the
  engine fits a scene library that declares them.
- The gate runs on Lute `1.0.1-nightly.20261219`, luau-lsp 1.71.0, StyLua 2.7.0 and Rojo 7.8.1. Lute
  `1.0.1-nightly.20261120` stays the oldest supported version.
- The native gate drives a small scenario in a launched Studio: a client and a server observer, a read during a hold, a
  release that comes too late and the active clock. The same commands run against the simulated place in every gate.
- `Lute.studio.attach` accepts `now` with a custom `transport`. Every session deadline then uses that clock.
- The deadline of a Studio MCP call now bounds its pipe write. Before, a write that took more than three seconds on a
  loaded machine failed as `unsent`, although part of it could have reached the child. A write that was cut off is now
  `possibly_sent`, and the next call starts a new child. A write to a child that exits ends at once with
  `sessionLost = true`.
- An observer's `install` can return `not_ready` or `not_ready|<reason>` when what it needs does not exist yet. Verify
  asks again at each poll, keeps the first checkpoint held and fails with the last reason when it never becomes ready.
- `Scenario.readback.instances(Instance.new, ReplicatedStorage)` gives a ready-made sink for `Scenario.readback.write`.
  Before, each place wrote its own functions for the folder and its values.
- `Scenario.pathWalk` walks a path that the caller computes. It plans again after a stall or when the target moves, stops
  at a stand-off and keeps to a time budget. It asks for shorter paths when a request times out or when a far target is
  unreachable, for example because its ground is not loaded yet.
- `Scenario.control` presses a control only at a free, visible point once it rests, scrolls it into view and confirms
  the effect. It reads the effect again before each press. `hold` does the same for a prompt. `Roblox.guiTarget` reads
  the control from a GuiObject.
- `Lute.frames` reads a saved still or clip into pixel frames through a decoder that the caller supplies.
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
- `Checks.publicSurface` accepts a list of reference documents in `docs`, and reports an export that two of them
  document.
- `Checks.lintRules.badStringEscape` accepts `\{` in an interpolated string, where it escapes the brace. Before, it
  reported a valid escape.
- The API reference has one page per root under [docs/api](docs/api.md#shared-setup). `docs/api.md` keeps the task
  index, the shared setup and the type imports.
- The benchmark example counts work steps instead of reading a clock, so it prints the same result on every machine.
  Add `--wall` to measure elapsed time. Specifications of gates, processes and attached sessions prove their deadlines
  with a supplied clock or an event, so a busy machine no longer fails them.
- `Roblox.bootMultiplayerPlace` boots one Rojo project once as a server and connects isolated clients to it. Each client
  has its own data model, LocalPlayer, PlayerGui, scripts, module results, camera, device, input and remote callbacks.
  Clients join late, disconnect, rejoin and respawn. Before, a multiplayer rule in place scripts needed a hand-written
  authority or a real Studio. The [multiplayer guide](docs/multiplayer.md) lists what is isolated, shared and refused.
- A multiplayer place runs on one deterministic scheduler. `seed` and `network` repeat a run with delays, reordering
  between clients and lost unreliable events. Behaviour without a model raises `unsupported_replication`,
  `unsupported_remote` or `unsupported_remote_argument`, also when place code catches the error.
- Clients of a multiplayer place get creations, moves, removals, changes, reliable events and replies as one ordered
  stream, in the order that Studio showed. A script stops when it leaves a place where it may run, and starts again
  when it returns. Joining, spawning and leaving follow the measured order of events.
- `examples/multiplayer-place.luau` runs the same server, client and case files in the simulated place and in Studio,
  and prints each observation that differs. The native gate runs it. A spec compares the simulated place with 24
  repeatable random runs, in which clients also join and rejoin half way.
- The input drivers of `Roblox.inputHost` send mouse moves, the wheel, the middle button, analog sticks and triggers,
  controller buttons and several touches with ids, in the simulated engine and through Studio's `VirtualInput`.
  `Roblox.inputHost.device(driver)` gives the matching `Scenario` device. `native` raises `unsupported_native_input`
  for an input that Studio cannot send. `lute run tools/native-input-driver.luau` checks the rows in Studio.
- `Scenario.player` gains `click`, `drag`, `scroll`, `stick`, `trigger`, `swipe` and `pinch`. The new members of its
  device are optional.
- `Scenario.inputLog` version 2 records mouse, wheel, stick, trigger and finger events. It reads version 1 logs, and
  `encode` still writes version 1 when a log needs nothing newer.
- An engine record for `Roblox.experienceHost` and `Roblox.multiplayer` accepts `simulated = true`. Such a host reports
  itself as `roblox-simulator`, not as a Player.
- Fixed in every place runtime: errors of event handlers and delayed callbacks now reach `engine.diagnostics` and the
  boot report, with the script that owns them. Before, they were lost.
- Fixed: `task.cancel` in place code cancels the thread. Before, it did nothing.
- Fixed: `RunService:BindToRenderStep` callbacks run by priority, in the context of the script that bound them. Before,
  the order was undefined and `RunService:IsClient()` was false inside a client callback. A coroutine that waits also
  keeps its script context.
- Fixed: `UserInputService:IsGamepadButtonDown` reports held buttons of the simulated controller. Before, it was always
  false. `Scale` and `Vector2Scale` of an InputBinding now apply to a simulated thumbstick.
- Fixed: simulated input queries take the arguments that the engine takes. An enum item, its name or its value answers,
  for any code and kind, and `false` means not held. Another value raises `Unable to cast UserInputType to KeyCode` or
  `Argument 1 missing or nil`. A place without an input driver answers `IsKeyDown`, `IsMouseButtonPressed`,
  `GetKeysPressed` and `IsNavigationGamepad`. Before, they had no simulation there. `Enum.KeyCode.Unknown` is `None`.
- `src/roblox/native-input.luau` is a small module with the Studio input driver, its `Scenario` device and
  `screenCenter`. It needs 4 files and 509 lines. The input host before needed 78 files and 20,383 lines, because it
  also loaded the simulated engine. A mounted game script, a Studio tool command that refuses `getfenv`, headless Lute
  and each isolated client of a multiplayer place can load it.
- Fixed: `Roblox.inputHost.native()` and `screenCenter` work where `getfenv` is not available.
- Fixed: simulated virtual mouse input follows Studio. A sent button or move reaches the place after the Heartbeat
  handlers of the frame. Buttons keep their order. Moves of one frame become one move, which arrives last. A press at a
  new position changes `GetMouseLocation` and fires no `MouseEnter` before the pointer moves.
- Fixed: a `LogService.MessageOut` handler that raises or prints no longer stops the place. The simulated engine now
  follows Studio: output from inside such a handler is not logged and does not fire the event again. Before, the
  handler called itself without an end.
- Fixed: `GetFullName` no longer starts with `DataModel.`. The engine gives `Workspace.Part`.
- A simulated place stops with an error when it runs away inside one frame. More than 10,000 lines raise
  `runaway_output` with the last line and its script. More than 100,000 waiting threads raise `runaway_threads`. Before,
  such a place ran until the memory of the machine was full.
- Fixed: `step` runs the signals of a frame in the order of the engine: `BindToRenderStep`, `RenderStepped`,
  `PreRender`, `PreAnimation`, `Stepped`, `PreSimulation`, `PostSimulation`, `Heartbeat`. Before, bound render steps ran
  last, `RenderStepped` ran after the simulation signals, and `PreAnimation` never fired.
- Fixed: tasks resume between the signals of a frame, as measured in Studio. A `task.defer` thread runs before the next
  signal, except between `RenderStepped` and `PreRender` and between `Stepped` and `PreSimulation`. Due threads of
  `task.wait` and `task.delay` run between `PostSimulation` and `Heartbeat`. Tweens advance after `PreRender` on a
  client and after `Heartbeat` on a server. Before, such threads ran only at the start or the end of a frame.
- Fixed: a place waits for a `host.load` that suspends, for example one that reads a file. Before, other scripts ran
  first and the loaded script went on outside the place.
- Fixed: a callback such as `OnClientInvoke` runs in the context of the script that set it. When that script goes, the
  callback raises the message of the engine.
- Fixed: `Orientation`, `Rotation` and `Position` of a part or an attachment stay in step with its `CFrame`. Before,
  only `Position` did.
- Fixed: an old character is destroyed one second after a respawn, as in Studio. Before, it was destroyed at once.
- Fixed: hovering with the mouse and moving a finger fire `MouseMoved`, `MouseEnter`, `InputBegan`, `InputChanged`,
  `InputEnded` and `MouseLeave` in the order of the engine. Before, `MouseMoved` never fired.
- Fixed: simulated events follow the order measured in Studio with engine 0.751, on the client and the server. The order
  is the same with Immediate and Deferred signals. No live server was measured. Roblox promises no order between
  handlers, so code must not depend on it. The newest handler of a signal runs first, and a thread in
  `Signal:Wait()` resumes inside the fire. `DescendantAdded` fires before `ChildAdded`. `AncestryChanged` fires from
  the leaves up, before `Changed`. `Changed` fires before the property signal, and `AttributeChanged` before the
  attribute signal. `Changed` of a value object gives the new value, and fires for `Value` alone.
  `CollectionService:GetTagged` lists a new instance once its added signal fires.
- Fixed: `tostring` of a simulated instance gives its name. Before, it gave a table address.
- `lute run tools/native-event-order.luau` checks the frame order and the event order in Studio, on the client and the
  server, with Immediate and with Deferred signals. The native gate runs it, so a change in the engine shows there.
- `environment.connectFirst(signal, handler)` connects a handler that runs before the others, for a fake of an engine
  service.

Migration:

- A hold that ended before its release now fails the receipt. Raise `timeoutSeconds` of `Scenario.checkpoints.new`, or
  the timeout of that `hold`, above the time that your machine needs for a capture and the reads at that checkpoint.
- `onHold` of `Scenario.checkpoints.new` now runs before the hold is published. It ran after that before. Move code out
  of `onHold` that reads the checkpoint attributes or waits for the driver.
- A metric limit now fails a series without samples. Set `count = 0` for a series that may be empty. For a limit on
  `over`, pass the threshold to `reduce` or `reduceAll`, and update the place and the host together.
- `Judgment.metrics` is now `markdown`. The earlier name still works for text. `MetricBar` is now `MetricLimit`, and the
  earlier type name still works. Failure texts say `over the limit` instead of `over the bar`.
- The receipt field names `stage`, `checks`, `unreported`, `unusable`, `case`, `observations` and `measurements` are now
  reserved. A judge field with one of these names needs another name.
- A hold that began and ended between two polls now fails the receipt, also when `expected` does not name it. Raise its
  timeout, or do not hold where no frame is needed. A poll of your own reports these holds in `holds`.
- `Scenario.metrics.line` and `report` add the minimum as a last field, `FIELDS` names it and the table of `format` has
  a `min` column. Code that splits these lines by position still finds the earlier fields in place.
- Strict code that builds a `MetricSummary`, a `CheckpointEmitter`, a `StudioCheckpointOutcome` or a `ScenarioReceipt` by
  hand must add `min`, `activeNow`, `observations` or `status`.
- A run whose lock was refused now uses up its run id. Wait until `Lute.scenario.checkLock` passes before you call
  `record`, or choose a new run id for each attempt.
- `Lute.scenario.sources(...).release` can answer `late|<checkpoint>`. A caller that drives without
  `Lute.studio.checkpoints` and compares the reply must treat it as a hold that ended too early.
- Strict code that changes a field of a value typed as `Clock`, `ReadbackNames`, `ReadbackSink`, `ScenarioPlace`,
  `ScenarioLock` or a clip must build a new table. Code that calls the `sleep` of a `Clock` can no longer rely on it to
  return nothing.
- Clip names must differ by more than case, because each one names a file.
- A check that pins the size of a profile must take the new size: 1920 for 1919, 390 by 763 for 389 by 762 and 750 by
  390 for 749 by 389. A frame that was recorded on a phone profile has the old size, so record it again before you
  compare it with a new one.
- A frame from a profile viewport is as large as the device: `desktop` gives 1920 by 1080. Before, the Studio window set
  the size, for example 1356 by 763. Measure every threshold in pixels again that reads a saved frame: positions, crop
  boxes, minimum widths, heights and areas, and counts of differing pixels. Shares of the frame and colours keep their
  meaning. The capture tool limits a tall frame: `tablet_portrait` gives 750 by 1080. To keep the old frames, copy the
  profile viewport and set `scalingMode` to `FitToWindow`, with `width` and `height` as Studio then reports them.
- A custom `transport` or a script of expected Studio commands sees one more command before the viewport is set, which
  reads the scaling mode. The simulated engine answers it.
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
- A headless boot that checks `report.lines` or `engine.diagnostics` can now report errors that handlers and delayed
  callbacks raised before without a trace. Fix the script, or expect the line.
- A place test that relied on a cancelled task still running must stop cancelling it.
- `Scenario.inputLog.VERSION` is 2. Code that compares a header with it must accept version 1 too.
- A simulated test that sends `VirtualInput` mouse input and reads the result at once must step one frame first.
- Text that a test compares with `GetFullName`, or with the script name in a diagnostic, loses its `DataModel.` prefix.
- `Signal:Wait()` resumes inside the fire. `PreRender:Wait()` followed by `Heartbeat:Wait()` now ends in the same frame.
  Wait for the same signal twice to reach the next frame.
- `task.wait` and `task.delay` resume just before `Heartbeat`. A test that expected them before the render signals of
  the frame must step once more, or connect to the signal that it needs.
- Newest first also applies to `newSignal()` in a plain `testEnvironment`. A fake that connected first in order to run
  first must use `connectFirst`.
- Two frame handlers can now act in one frame. A test that pokes positions by hand must move them when the frame
  scrolls, not one frame later.
- A simulated press at a new position arrives before the pointer moves, as in Studio. No `MouseMoved` or `MouseEnter`
  comes before it. Move the pointer first when the code under test needs the hover.
- A test that defines its own `GuiObject` class must declare the events `MouseMoved` and `InputChanged`.
- A test that read an old character right after a respawn must expect it to stay without a parent for one second.
- A test that relied on the old frame order must follow the new one. A value that a bound render step writes is now
  ready in `RenderStepped`, `Stepped` and `Heartbeat` of the same frame. A hand-written engine that declares the events
  of `RunService` must also declare `PreAnimation`.
- A test that relied on handlers running oldest first must not: the engine runs the newest first. A handler that must
  run before another belongs in the same function. Joined messages of `handlerErrors = "raise"` follow the same order.
- A `Changed` handler of an `IntValue`, `StringValue` or other value object gets the new value, not `"Value"`.
- A test that writes more than 10,000 lines in one frame must step the place between them.
- Nothing is removed. `createPlaceRuntime`, `bootPlace` and the input backends keep their signatures.
- The device of `Scenario.player` has new optional members. From luau-lsp 1.71.0, strict code that keeps an own
  `{ key, touch, gamepad }` table in a variable gives it the type: `local device: Scenario.Device = { ... }`.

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
