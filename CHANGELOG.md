# Changelog

Verify follows [semantic versioning](https://semver.org). While the version is `0.x`, a minor
release may change a public contract.

## Unreleased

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
- Fixed: `Orientation`, `Rotation` and `Position` of a part or an attachment stay in step with its `CFrame`, and
  `Changed` names them in the order of the engine. Before, only `Position` did.
- Fixed: modules that require each other raise `Requested module was required recursively`, as in Studio. Before, their
  scripts stopped without a message.
- Fixed: the datatype constructors, such as `Vector3` and `CFrame`, are readonly as in the engine. Before, one actor of
  a place could change them for the others.
- `DataStoreService` in a simulated place keeps what the code saves until the place closes, so a player who rejoins gets
  the values that `PlayerRemoving` saved. Before, every read gave nil without a word. A value that cannot be stored and
  every member without a model raise by name.
- Fixed: `task.wait` and `wait` return the simulated time that passed, as in the engine. Before, they returned the
  requested number, so `while t < 1 do t += task.wait() end` never ended.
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
- Fixed: simulated input reaches stacked GuiObjects as in Studio. A mouse press goes through an Active cover to the
  button behind it in the same ScreenGui. A touch gives nested and covered buttons their own events, and a click only to
  a button that the touch reached at its start and its end. An Active object keeps hover, presses and text focus from
  the ScreenGuis behind its own. `MouseButton1Up` fires on the button below the pointer. Before, an Active cover blocked
  the button for the mouse, and a touch clicked a button through its Active child.
- Fixed: a module that place code first requires inside its own `coroutine.wrap` or `coroutine.resume` loads at once, as
  in Studio. Before, it arrived some frames later when the machine was busy.

Migration:

- A headless boot that checks `report.lines` or `engine.diagnostics` can now report errors that handlers and delayed
  callbacks raised before without a trace. Fix the script, or expect the line.
- A place test that relied on a cancelled task still running must stop cancelling it.
- `Scenario.inputLog.VERSION` is 2. Code that compares a header with it must accept version 1 too.
- A simulated test that sends `VirtualInput` mouse input and reads the result at once must step one frame first.
- A simulated test that expects an Active Frame to block mouse clicks on a button of the same ScreenGui now sees the
  click, as a player would. Put the cover in a ScreenGui with a higher `DisplayOrder`, or use a button as the cover.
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
- `task.wait` returns the simulated time until it resumed, and at least the time asked for. In a loop at 60 frames per
  second, `task.wait()` gives about 0.017. A wait that ends in the frame in which it began, for example at the start of
  a script or in `RenderStepped`, still gives 0. A test that compared the result with the requested number must allow
  for one frame.
- A simulated `DataStoreService` now remembers. A test that saves and then expects an empty store must use another name,
  `RemoveAsync` or a new place. `OnUpdate`, which did nothing, raises `unsupported_method`. `runtime.dataStore` is gone.
  Use `environment.fake("DataStoreService.GetDataStore", ...)` to give your own store.
- Code that adds a field to a datatype constructor, such as `Vector3.half = ...`, must keep it in its own table.
- One write of `CFrame`, `Position`, `Orientation` or `Rotation` of a part now fires `Changed` for all four, as in
  Studio. A write that changes nothing fires nothing. A handler that counts changes must check the name.
- A test that read an old character right after a respawn must expect it to stay without a parent for one second.
- A test that relied on the old frame order must follow the new one. A value that a bound render step writes is now
  ready in `RenderStepped`, `Stepped` and `Heartbeat` of the same frame. A hand-written engine that declares the events
  of `RunService` must also declare `PreAnimation`.
- A test that relied on handlers running oldest first must not: the engine runs the newest first. A handler that must
  run before another belongs in the same function. Joined messages of `handlerErrors = "raise"` follow the same order.
- A `Changed` handler of an `IntValue`, `StringValue` or other value object gets the new value, not `"Value"`.
- A test that writes more than 10,000 lines in one frame must step the place between them.
- Nothing else is removed. `createPlaceRuntime`, `bootPlace` and the input backends keep their signatures.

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
