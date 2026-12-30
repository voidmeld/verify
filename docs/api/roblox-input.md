# Roblox device and input API

`Roblox` device fakes, device profiles and the simulated or native input driver. See [reflection and fakes](roblox-fakes.md) for the environment they act on.

## Devices and input

### `Roblox.deviceFakes`

Source: [src/roblox/device-fakes.luau](../../src/roblox/device-fakes.luau).
`configure(engine: Engine, options: Options) -> ()`
Applies `{ preferredInput, touch, keyboard, mouse, gamepad, topLeft, bottomRight, topbar }` to `UserInputService` and `GuiService` after validation (preferred input must be enabled; finite nonnegative `Vector2` insets; finite `Rect` topbar). Installs all-buttons-up input query baselines and `InputObject:IsModifierKeyDown` (tracks live Shift/Ctrl/Alt/Meta/Super while an input host is open, else `false`). For captured Studio device profiles and `ScreenGui` areas, use `StudioDeviceSimulatorService` on a [place runtime](roblox-place.md#robloxcreateplaceruntime) or `Roblox.deviceProfiles.fakes(name, datatypes)`.

### `Roblox.deviceProfiles`

Source: [src/roblox/device-profiles.luau](../../src/roblox/device-profiles.luau).
`get(name) -> DeviceProfile`; `apply(engine, name) -> DeviceProfile`; `fakes(name, datatypes) -> Options`; `NAMES: { string }`
Stable names for Studio simulator devices using `ActualResolution` (from [recorded Studio facts](../running.md#record-native-facts); unknown names raise). `apply` configures simulated `StudioDeviceSimulatorService`; `fakes` builds [`Roblox.deviceFakes.configure`](#robloxdevicefakes) options; [`Lute.scenario.viewport.profile(name)`](lute.md#lutescenario) builds the Studio viewport.

| Name | Device | Orientation | Camera size | Studio request |
| --- | --- | --- | --- | --- |
| `phone_portrait` | `iphone_14` | `Portrait` | 390 x 763 | none |
| `phone_landscape` | `iphone_14` | `LandscapeLeft` | 750 x 390 | none |
| `tablet_portrait` | `ipad_10th_generation` | `Portrait` | 820 x 1180 | none |
| `tablet_landscape` | `ipad_10th_generation` | `LandscapeLeft` | 1180 x 820 | none |
| `desktop` | `hd_1080` | | 1920 x 1080 | 1920 x 1080 |
| `console` | `xbox` | | 1920 x 1080 | 1920 x 1080 |

Studio readback fails if the observed size mismatches. Use an explicit [checkpoint viewport](../execution.md#checkpoint-viewport) for unlisted devices. Proves nothing about physical hardware.

### `Roblox.inputHost`

Source: [src/roblox/input-host.luau](../../src/roblox/input-host.luau).
`simulated(environment, options) -> Simulated`; `native(options?) -> InputDriver?`; `device(driver) -> InputDevice`; `registry(backend) -> Registry`; `screenCenter(target) -> { x, y }`.
Returns an input binding, native driver (`nil` if unsupported), scenario device, operation registry (`key`, `pointer`, `text`, `move`, `wheel`, `touch`, `gamepad`, `stick`, `trigger`), or screen center (needs native `GetGuiInset` and positive area).

- **Touch & pointer:** When `TouchEnabled` and not `MouseEnabled`, pointer input creates persistent touch contacts (`GetInsetArea(None)` origin; 0.5s long press cancelled by >=5 px move; `UIDragDetector` capture). Pointer focus passes through Frames/TextLabels, stops at buttons, focuses read-only TextBoxes, supports `ClearTextOnFocus`, byte-offset cursor, and UTF-8 Backspace (interior/wrapped/rotated caret unsupported).
- **Queries & selection:** `IsKeyDown`, `IsGamepadButtonDown`, `IsMouseButtonPressed`, `GetKeysPressed`, and `IsNavigationGamepad` accept enum item/name/value (`Enum.KeyCode.Unknown` = `None`). Directional selection prioritizes overlapping perpendicular spans.
- **Gamepad & virtual controller:** `virtualController = true` maps keyboard keys to Studio controller emulation (`GetGamepadState`, D-pad/left-stick selection, ButtonA activation on release with `gameProcessedEvent = true`, ButtonB/right-stick unprocessed). `connectGamepad()` / `disconnectGamepad()` toggle `GamepadEnabled` and `GamepadConnected`/`GamepadDisconnected`; gamepad input sets `PreferredInput = Gamepad`. Closing restores prior state.

#### Input drivers

`simulated` and `native` return the same driver; `device(driver)` adapts it for `Scenario.player` and `Scenario.inputLog`.

| Driver call | Device call | Effect |
| --- | --- | --- |
| `key { code, down }` | `key(code, down)` | Keyboard key. |
| `pointer { x, y, button, down }` | `mouse(button, x, y, down)` | Left/right/middle mouse button at `(x, y)`. |
| `move { x, y }` | `move(x, y)` | Mouse move (drag if button held). |
| `wheel { x, y, delta }` | `wheel(x, y, delta)` | Wheel notches (positive scrolls up). |
| `touch { id, x, y, phase }` | `finger(id, x, y, phase)` | Multi-touch (`begin`, `move`, `end`). |
| | `touch(x, y, down)` | Single touch (finger 0). |
| `gamepad { button, down }` | `gamepad(button, down)` | Controller button by key code name. |
| `stick { stick, x, y }` | `stick(name, x, y)` | `Thumbstick1`/`Thumbstick2` (`-1..1`). |
| `trigger { trigger, value }` | `trigger(name, value)` | `ButtonL2`/`ButtonR2` (`0..1`). |
| `text(value)` | | Text for focused TextBox. |

- Mouse/touch/controller calls require matching device capability or connected gamepad. `close()` releases held inputs.
- Simulated engine: `VirtualInput` buttons/moves arrive after Heartbeat (moves coalesce last); moves fire `MouseMoved` → `InputChanged` → `MouseLeave`/`InputEnded` → `MouseEnter`/`InputBegan`.
- Stacking (Studio 0.751): mouse presses hit front-to-first-button in one `ScreenGui` (Active in front does not block buttons). Touch `InputBegan`/`Changed`/`Ended` stop at the first Active object; buttons still get Down/Up, and get Activated/Click only if reached at start and end. Active blocks behind `ScreenGui`s.
- Raises `unsupported_simulated_input` for unmeasured cases: partial stick/trigger on bound direction actions (`Deadzone`) or with a selected `GuiObject`, middle press on `GuiObject`, or two mouse buttons at once. Also raises for two fingers in a `ScrollingFrame` or with gesture listeners, and three-finger or post-lift touch actions.
- Studio `native` uses `VirtualInput` and raises `unsupported_native_input` for multi-touch without `SendTouch` or controller without Controller Emulator + `controller = true` (emulator supports only `-1/0/1` sticks, `0/1` triggers, no `DPadUp`).
- [src/roblox/native-input.luau](../../src/roblox/native-input.luau) exports `native`, `device`, and `screenCenter` without the simulated engine (safe where `getfenv` is refused).

#### Input actions from device input

Automatic `InputBindings` follow Studio 0.749 measurements ([input-measured-actions.lute.verify.luau](../../tests/input-measured-actions.lute.verify.luau)): only presses are consumed; an action receiving a press always receives its release.
- Contexts above the first sinking priority and at equal priority fire; `PrimaryModifier` fires alongside plain bindings. Already-held keys/buttons are ignored when enabled and release immediately when disabled.
- Focused `TextBox`, `Escape`, and `Tab` (unless `StarterGui:SetCoreGuiEnabled(PlayerList, false)`) block new action presses. Selected `GuiObject` consumes arrows, WASD, Return, D-pad, left stick, ButtonA, ButtonR2 (ButtonR2 clicks/activates selected buttons on release).
- `MousePosition` tracks all moves; `MouseLeftButton` fires outside buttons/TextBoxes/Active; right-click on a button fires `MouseButton2*` without `Activated` and blocks `MouseRightButton`; `MouseWheel` feeds `Direction1D` over world/non-Active GuiObjects (`delta / dt`, then `0` next frame).
- Touch mode: `TouchPosition` reports full-device pixels (`(-1,-1)` on lift/second finger); `TouchDelta`/`TouchPinch` are pixel rates; touches starting on Active/button/TextBox/ScrollingFrame do not reach actions. `secondFinger({ x, y, down })` drives a second touch (service events only).
- **Known divergences:** Multi-ScreenGui events interleave by event kind, and `UIDragDetector` `DragContinue` ordering differs. Rate actions arrive on the next `heartbeat`, pre-held direction keys do not move selection, and the first wheel notch over a GuiObject arrives as `InputChanged`.
- **Modelling choices:** `TouchPinch` resets next frame, and Direction2D/modifiers count pre-held keys. Wheel in `ScrollingFrame` delivers nothing, actions fire after service events, and WASD repeats like arrows. Disconnecting gamepad or closing host keeps held actions; unsimulated `GetCoreGuiEnabled` defaults PlayerList on.
- Raises `unsupported_simulated_input` for: right press on non-button GuiObject; lifting finger 1 while finger 2 is down with touch actions/`secondFinger`; finger 2 with `TouchDelta` or invalid `TouchPosition`/`TouchPinch` targets; wrong action `Type`; `MouseDelta`/`MouseX`/`MouseY`/`MouseNoButton` bindings.
