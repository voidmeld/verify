# Roblox reflection and fakes API

`Roblox` exports binding reflection, UI, input, devices, and engine fakes to the simulated environment.

## Reflection and explicit UI fakes

### Reflection

`Roblox.reflection.create { database, typeName, enumType?, classes?, referenceClass?, validateProperty? }` builds an environment from a reflection database (pass `Roblox.reflectionSnapshot.database(snapshot)` and `Roblox.typeName`).
- Inherits class defaults, rejects unknown/read-only writes, and validates native datatypes.
- `enumType(value)` returns the enum family name (with or without `Enum.`).
- `referenceClass(className, property)` narrows `Ref` targets; `classes` overlays events/methods; `validateProperty` adds fixture rules.

### Fixture bridge

`Roblox.fixtureBridge { database, typeName, enumType?, library?, classes?, referenceClass?, validateProperty?, defaultProperty?, handlerErrors?, computed?, undeclaredWrites?, functionDoubles?, ui?, layout?, scheduler? }` composes reflection, simulator events, UI fakes, and the engine seam. `Lute.fixture.bridge` takes the same options.
Returns `{ environment, engine, ui, layout, unavailable, faults, hasClass, observe, track, record, instanceHost, accounting, close }`.

- Missing DB classes for UI fakes appear in `unavailable`; `ui = false` omits UI fakes; `classes` replaces defaults.
- `ui.validate(className, property)` filters UI validation; `ui = { validate = false }` disables it. Validation runs only on `SelectedObject`.
- `ui.selection` is `"raise"` (default), `"ignore"`, or `"native"` (see [rejected selection](#rejected-selection)). `ui.requirePlayerGui = true` requires `PlayerGui` ancestry.
- `GuiService.GetGuiInset` requires an explicit `ui.methods["GuiService.GetGuiInset"]` returning both inset vectors; no inset is inferred from `TopbarInset`.
- `track()` lists created instances and cloned `{ source, copy }` pairs until `stop()`.
- `faults` wraps `failNext`; `assertConsumed` refuses unfired injections.
- `observe` and `record` report create, property, attribute, parent, and destroy ops with `object`, new `value`, and fault flags.
- `accounting` and `close` return live objects, live connections, and pending faults. `instanceHost(actor)` reuses the environment.

`layout = { roots, viewport, manualFrames?, origin?, screenArea?, projection?, read?, component?, vector?, measureBounds?, ignoreDecorativeWorldGui? }` enables simulated layout:
- `roots()` returns mounted roots; `viewport()` returns `{ X, Y }`; `screenArea(screenGui)` returns `{ x, y, width, height }` (pass `runtime.screenArea` for device insets).
- With `manualFrames = true`, measured reads return the last published geometry. Drive `layout.step` once per frame (for example via `beforeRender`). Listener writes affect geometry on the next pass. Explicit flushes and input operations can run extra passes. This models layout snapshots only, without simulating native render scheduling. By default, computed geometry reads flush only mounted roots containing that object (`bridge.layout.flush(object)`). `bridge.layout.step()` publishes a pass without advancing time. `environment.propertyOf` reads stored geometry without flushing.
- A pass writes all sizes/positions before firing signals; handler mutations trigger up to 64 re-passes in the same step.
- `layout.objectsAtPosition(root, x, y)` queries published rectangles front-to-back (Global/Sibling ordering, ancestor clipping disabled when clipper or ancestor is rotated, inclusive right/bottom edges, finite integer coords, later-registered ScreenGuis in front on equal `DisplayOrder`). Dispatches no events.
- Supports `UDim2`, anchors, scale, padding, size constraints, single-line/wrapped `UIListLayout` (with `UIFlexItem`, growth/shrink, `SpaceBetween`/`SpaceAround`/`SpaceEvenly`, cross-axis flex), `UIGridLayout` (directions, corners, sorting, alignment, cell padding, aspect constraints, multi-cell reservations), `UIAspectRatioConstraint`, `AutomaticSize` (fixed children, lists, grids, bounded relative children), and `StyleLink` via `read(instance, property)`.
- `BillboardGui` uses independent canvas space (`AbsolutePosition = (0,0)`, scale = studs projected at camera depth, offset = pixels, `StudsOffset`/`ExtentsOffset`/world variants, `MaxDistance` culling, disabled retention). `layout.ignoreDecorativeWorldGui = true` skips noninteractive world layers.
- `Roblox.UiProjectionHost` is `{ revision, camera, adornee }`, supplied by the bridge from `Workspace.CurrentCamera` and `BasePart` `CFrame`/`Size` (explicit `Adornee` wins).
- `ScrollingFrame.CanvasPosition` (screen pixels, including under `UIScale`) clamps when layout owns measured bounds; stale poked bounds that would clamp raise `unsupported_ui_layout`. Setting `GuiService.SelectedObject` scrolls measured enabled `ScrollingFrame` ancestors immediately; `close()` disconnects selection observers.
- Unsupported layouts/constraints (unresolved relative growth, padded relative positions, table/page layouts, other `LayerCollector`s, aspect constraints on automatic GUI objects, deprecated distance limits, missing projection) raise `unsupported_ui_layout` before publishing. Simulated behavior only—no native rendering or parity claim.

#### Text layout

`Lute.fixture.bridge` installs captured text metrics (28 Normal-style faces from engine 0.751 in [text-faces.luau](../../tools/lib/text-faces.luau), sizes 1–100; Heavy weight on SourceSansPro, BuilderSans, Fondamento, Michroma).
- `GetTextBoundsAsync` clamps size to 1–100 (whole part); `GetTextSize` fits whole lines within `frameSize.Y` (min 1 line) and returns full width.
- Plain wrapping breaks between words and before Japanese characters, drops trailing spaces on wrapped lines, and handles `AtEnd`/`SplitWord` truncation and `TextScaled` (largest unbroken fitting size; size 1 where max would be 2 unless constrained).
- Rich text supports underline, strikethrough, stroke, mark, comments, XML entities, `<br/>`, uppercase, font color/transparency, and bold/weight tags. Italic, smallcaps, and face/size changes are unsupported.
- `ContentText` on `TextLabel`/`TextButton`/`TextBox` strips tags/comments, decodes XML entities, and converts breaks to newlines immediately on read.
- `ui.measureBounds` / `ui.measureText` override defaults (`false` leaves unsupported); portable `Roblox.fixtureBridge` and `Roblox.reflectionSnapshot.bridge` require explicit providers. Optional `measureLineHeight(parameters, lines, spacing)` supplies float32 line block height; `unwrappedWidth` lets plain unwrapped text omit trailing space gaps when fitting.
- Native gate compares [text-label-cases.luau](../../tests/fixtures/text-label-cases.luau) with Studio (0.00001 px tolerance on flexed relative positions, 0.001 px on Legacy Arial). Unknown text metrics raise only on affected reads/containers/hit-tests.

| Unsupported text case | Error |
| --- | --- |
| Unrecorded face/char, >10,922 chars, invalid UTF-8, non-numeric size | `unsupported_text_metrics` |
| RichText + TextWrapped + TextTruncate not fitting, or wrapping with doubled spaces, or cut-off above hidden empty line | `unsupported_text_metrics` |
| `AtEnd` word ending near mid-line, or leading spaces with no fitting word; cut-off wrapped line with unbroken word/wide char/wide ligature/unfitting space | `unsupported_text_metrics` |
| `ß` among capitals in Nunito SemiBold/Bold | `unsupported_text_metrics` |
| TextScaled + TextTruncate not fitting at min size; TextScaled + RichText with AutomaticSize or fitting at 100; TextScaled + AutomaticSize in conflicting parent/layout; TextScaled between two font sizes | `unsupported_ui_layout` |
| `SplitWord` in overflowing TextBox or with `LineHeight ~= 1` on wide word; RichText + TextWrapped at fractional width with differing next integer width | `unsupported_ui_layout` |

For RichText + TextWrapped + TextTruncate, assert `TextFits` on max fitting text in the simulator, and assert `TextFits == false` in Studio or inspect a [checkpoint frame](../execution.md); pass `ui.truncateBounds` if only layout matters.

### Defaults that the database does not store

`defaultProperty(className, property)` resolves defaults for declared properties lacking DB/overlay defaults (order: DB default → overlay → hook → `nil`). `ResetPropertyToDefault(property)` restores that default, fires changed signals without re-validating, and raises on undeclared properties (also works on `Roblox.testEnvironment`).

### Reflection snapshots

Under Lute, a schema-v2 JSON reflection snapshot provides the database (other versions are refused).

| Field | Content |
| --- | --- |
| `classes` | `superclass`, `tags`, `properties` (`datatype`, `scriptability`, `tags`), tagged `defaults`, declared `events` (inherited from superclasses). |
| `enums` | Engine-ordered `{ name, value }` items per family. |
| `brickColors` | `colors` (`{ number, name, color }`) and 128 `palette` numbers. |
| `fonts` | `{ family, weight, style }` per `Enum.Font` item accepted by `Font.fromEnum`. |
| `engineVersion` | Studio version that captured the file. |

#### Use a snapshot

- `Lute.fixture.load(path?)` reads a snapshot (default: bundled Studio 0.744.0.7441077 capture, 933 classes, 652 enums).
- `Roblox.reflectionSnapshot.library(snapshot)` returns the cached [datatype library](roblox-environment.md#datatypes) bound to the snapshot.
- `Roblox.reflectionSnapshot.database(snapshot)` returns `{ GetClassNames, GetClass }` with bound defaults.
- `Roblox.reflectionSnapshot.engineLibrary(library)` builds the `library` option for `Roblox.fixtureBridge`.
- `Roblox.reflectionSnapshot.bridge(snapshot, options?)` and `Lute.fixture.bridge(path | snapshot | nil, options?)` compose these parts.
- Captured methods have no implementations and fail as unsupported unless simulated/faked; creation/access uses current/Plugin scope, events need Listen, methods need Call.

```luau
local snapshot = Lute.fixture.load()
local types = Roblox.reflectionSnapshot.library(snapshot)
local bridge = Lute.fixture.bridge(snapshot)
local label = bridge.environment.createInstance "TextLabel"
label.Size = types.UDim2.fromOffset(10, 20) + types.UDim2.fromScale(0.5, 0)
```

#### Run code under test with the library

`Lute.chunk.load(source, { name?, environment?, injectGlobals? })` compiles `source`; reads check `environment` then Lute globals (`injectGlobals = false` uses `environment` only), writes stay in the chunk. `Lute.chunk.check(source, name?)` syntax-checks without running. Put datatype members and `typeof = types.typeof` in `environment`.

#### Load a module tree under the library

`Lute.loader.new(options?)` returns `{ require(path), reference(path) }` for loading Roblox-targeted modules under Lute (`.luau` optional, directories load `init.luau`, cached per file; cycles/missing/unknown aliases raise).
- Module env provides datatype `typeof`, `warn(...)` (`[warn]` prefix), `getfenv(0)` / `getfenv(f)`, and `require` (`./`, `../`, `@self/`, longest-prefix `options.aliases`, `@std/`, `@lute/`, plus `loader.reference(path)` instances).
- `options.globals` injects globals (can override `typeof`/`warn`, read dynamically per access); `options.transform(path, source)` rewrites source; `options.files = { exists, readFile }` supplies in-memory files; `options.hostPaths` + `options.requireHost(module)` delegate prefixes to host require.

```luau
local loader = Lute.loader.new { aliases = { verify = "src" } }
local Package = loader.require "src/core"
```

### UI fakes

`Roblox.uiFakes.classes` declares UI method overlays; `uiFakes.validateProperty` validates `SelectedObject`.
- `Instance:GetStyled(property)` resolves the nearest linked `StyleSheet`: class/tag/name/compound selectors, `>` and `>>` combinators, comma alternatives, priorities, and attribute tokens. Nondefault raw properties override styles; resetting exposes the style again.
- `Instance:GetStyled(property, "::ClassName")` reads phantom `UIPadding`, `UICorner`, `UIStroke`, or `UIGradient` (physical components take precedence for layout).
- `GetStyledPropertyChangedSignal(property)` and `StyledPropertiesChanged` refresh on `controller.step()` (called by layout). `controller.styled(object, property)` and `controller.component(object, className, property)` expose effective/component reads.
- Style transitions (`SetPropertyTransition`, `SetPropertyTransitions`, `SetDefaultPropertyTransition`, `"*"` default, `TweenInfo` or attribute token) interpolate on `environment.now` for numbers, `Color3`, `UDim`, `UDim2`, `Vector2`, `Vector2int16`, `Vector3`, `Rect`, `CFrame`; booleans/enums switch at 0.5; others snap. `DelayTime` holds; `RepeatCount`/`Reverses` are ignored.
- Unsupported selectors/transitions (nested rules, state/query selectors, implicit space combinators, named/nested phantoms, derived sheets, multi-link scopes, equal-priority conflicts, unresolved tokens) raise `unsupported_ui_style`.
- `ScrollingFrame:GetScrollVelocity()` returns `Vector2.zero`; `ResetScrollVelocity()` keeps `CanvasPosition` (no inertial scrolling).
- `uiFakes.attach(environment, { measureText?, measureBounds?, methods? })` installs focus, style maps, video state, path-point storage, and instant page navigation, and registers `environment.onClone` (copies style/transition/derive/path state, never focus). Call `close()` to release resources.
- TextBox focus emits `TextBox` events before `UserInputService` events; direct transfer keeps the old box focused during its `FocusLost` handlers without `TextBoxFocusReleased`.
- `environment.observe(listener, filter?)` accepts `{ operations?, members? }` to filter events before constructing them.

#### Rejected selection

- `ui.selection = "native"`: accepts explicit `GuiService.SelectedObject` writes to hidden/inactive/unselectable controls (including disabled `ScreenGui`), raises outside `PlayerGui`.
- `ui.selection = "raise"` (default) / `"ignore"`: rejects hidden ancestors, disabled `ScreenGui`, or `Selectable == false`. `"ignore"` drops writes silently and logs `{ target, reason }` in `controller.rejectedSelections()`. Add `ui.requirePlayerGui = true` to enforce `PlayerGui` ancestry.
- Non-`GuiObject` values raise in all modes. A `validateProperty` returning `false` silently vetoes writes/`poke` (including `Parent`).

### Engine seam

`Roblox.environmentEngine(environment, library?)` exposes an environment as a structural scene engine (creation, heartbeat, clock, datatype constructors, destruction, property observation; omits `readProperty`/`writeProperty`/`phase`, adds no renderer).

### `Roblox.environmentEngine`

Source: [src/roblox/environment-engine.luau](../../src/roblox/environment-engine.luau).
`environmentEngine(environment: Environment, library: Library?) -> Engine`
Returns a structural engine over the same instances, signals, virtual clock, and datatype library. Unsupported environment ops raise.

### `Roblox.reflection`

Source: [src/roblox/reflection.luau](../../src/roblox/reflection.luau).
`create(options: Options) -> Environment`
Returns a simulated environment with reflection defaults, member restrictions, and datatype validation. Invalid metadata or unsupported members raise.

### `Roblox.reflectionSnapshot`

Source: [src/roblox/reflection-snapshot.luau](../../src/roblox/reflection-snapshot.luau).
`decode(value) -> Snapshot`; `library(snapshot) -> Library`; `database(snapshot) -> Database`; `engineLibrary(library) -> Library`; `bridge(snapshot, options?) -> Bridge`; `SCHEMA_VERSION: number`
Returns validated snapshot data, bound constructors, reflection DB, or a fixture bridge. Invalid snapshots, tagged defaults, or unknown enums raise.

### `Roblox.fixtureBridge`

Source: [src/roblox/fixture-bridge.luau](../../src/roblox/fixture-bridge.luau).
`fixtureBridge(options: Options) -> FixtureBridge`
Composes reflection, UI/layout controllers, engine binding, and accounting. Invalid options or unsupported metadata/geometry raise. Call `close()` to release controllers.

### `Roblox.uiFakes`

Source: [src/roblox/ui-fakes.luau](../../src/roblox/ui-fakes.luau).
`attach(environment, options?, selection?) -> Controller`; `selection(options?) -> Selection`; `validateProperty(className, property, value, operation) -> ()`; `classes: { [string]: ClassSpec }`
Returns a UI controller or selection policy; `classes` supplies overlays. Unsupported style/focus/measurement ops raise.

### `Roblox.teleportFakes`

Source: [src/roblox/init.luau](../../src/roblox/init.luau).
`setJoinData(environment, player, dictionary) -> ()`; `setLocalPlayerTeleportData(environment, teleportService, value) -> ()`
Installs copied arrival facts for a live `Player` or `TeleportService` (`nil` clears local arrival data). `TeleportOptions` `SetTeleportData`/`GetTeleportData`, `Player:GetJoinData`, and `TeleportService:GetLocalPlayerTeleportData` are registered automatically (deep-copied, retained on `Clone`, `false` is data). Cycles, mixed keys, sparse arrays, and engine references raise. No teleport transport or auth is simulated.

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

### `Roblox.instanceHost`

Source: [src/roblox/instance-host.luau](../../src/roblox/instance-host.luau).
`simulated(actor, environment?) -> Simulated`; `native(actor, borrowed?, codec?) -> Host`; `registry(options) -> Registry`; `property(decode) -> Operation`; `attribute(decode) -> Operation`
Typed instance operations (`create`, `parent`, `destroy`, `setProperty`, `setAttribute`, `inspect`) and host bindings. Unknown handles, invalid values, and unavailable members raise; `native` requires a Roblox engine.

### `Roblox.controllerHost`

Source: [src/roblox/controller-host.luau](../../src/roblox/controller-host.luau).
`simulated(engine)` enables kinematic `ControllerManager` motion (`MovingDirection`, `BaseMoveSpeed`, `MoveSpeedFactor`) and ground sensors via `Workspace.Raycast` + `GroundOffset`. Disconnect the returned connection to stop. No wall collision, gravity, or native physics.

Place runtimes also simulate `Player:LoadCharacterAsync` (`StarterCharacter` cloning, spawn placement, R15 joint retargeting), `RunService:BindToSimulation` (fixed deltas, frequencies, priorities), and `Stats.FrameTime` (virtual frame duration).

### `Roblox.pathfindingHost`

`Roblox.pathfindingHost.install(engine, compute)` enables `CreatePath`, `ComputeAsync`, and `GetWaypoints`. `compute(origin, destination, parameters)` returns finite `Vector3` waypoints (including endpoints) or `nil` (`NoPath`). Consumer supplies routing topology; no native navmesh or jump simulation.

### `Roblox.promptHost`

`Roblox.promptHost.simulated(engine, { player, visible })` enables distance-gated `ProximityPrompt` events and cancellable holds (`visible(prompt, origin, target)` supplies visibility policy). Heartbeats emit shown/hidden events; keyboard/`InputHoldBegin`/`InputHoldEnd` drive holds and `Triggered`. Disconnect the returned connection to stop. Defaults: service/prompt `Enabled = true`, `RequiresLineOfSight = true`, `HoldDuration = 0`, `MaxActivationDistance = 10`, keyboard `E`, gamepad `ButtonX`.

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

### `Roblox.experienceHost`

Source: [src/roblox/experience-host.luau](../../src/roblox/experience-host.luau).
`create(options) -> CaseHost`; `endpoint(decode, body, requires?) -> Endpoint`; `respond(registry, capabilities, now, actor, value) -> Response`; `remoteTransport(context, remote, actors, playerFor?) -> Transport`; `remoteResponder(registry, capabilities, now, actor, authorize) -> handler`; `nativeEngine() -> Engine`
Case host, endpoints, responses, and transport over explicit operations. Invalid requests, missing capabilities, and auth refusals fail or raise at the host boundary.

### `Roblox.multiplayer`

Source: [src/roblox/multiplayer.luau](../../src/roblox/multiplayer.luau).
`server(context, options) -> CaseHost`; `client(options) -> () -> ()`; `undeliverable(storage, reason, detail) -> boolean`; `DELIVERY_CHANNEL: string`
Coordinated server host and client disconnect. Missing roles, refused requests, and expired deadlines fail; caller owns role authorization.
`undeliverable` fires `reason` (`request_missing`, `run_id_mismatch`, `remote_missing`) and `detail` on `VerifyDelivery` (`false` if absent); the server runner ends the run on the first report. `ClientOptions.undeliverable` fires once on `run_id_mismatch`.

### `Roblox.reportChannel`

Source: [src/roblox/report-channel.luau](../../src/roblox/report-channel.luau).
`envelope(runId, report) -> Envelope`; `receive(value, runId) -> Report`; `publish(runId, report, encode, emit) -> ()`; `collect(bytes, runId, decode) -> Report`
Run-bound report envelopes and framed line transport. Wrong run IDs, invalid reports, and incomplete/conflicting chunks raise.

### `Roblox.playerEntry`

Source: [src/roblox/player-entry.luau](../../src/roblox/player-entry.luau).
`launch(raw, decode) -> Launch?`; `run(launch, factory, encode, emit) -> Report`
Decodes `Player:GetJoinData().LaunchData` from the [Player host](../execution.md#published-player-execution) into `{ runId, entry?, caseIds? }` (`nil` if missing/oversized/malformed/duplicate), then runs `factory("player", runId) -> { cases, options, now }` and emits framed report lines. Depends only on core and report channel. Authorize the player before running; a launch grants nothing.

### `Roblox.progressChannel`

Source: [src/roblox/progress-channel.luau](../../src/roblox/progress-channel.luau).
`publisher(runId, token, emit) -> RunProgress`; `collect(rows, token, runId) -> Collected`; `read: string`; `readPage(token, afterSequence) -> string`; `LOGGER: string`
Run-bound progress publisher, validated log collector (preserving diagnostics for refused events), and Studio log-read source.

### `Roblox.uiAudit`

Source: [src/roblox/init.luau](../../src/roblox/init.luau).
`collect(options?) -> Dump`; `decode(value) -> Dump`; `analyze(dump, options?) -> Report`; `contrastRatio(left, right) -> number`; `isAbove(dump, left, right) -> boolean`; `SCHEMA_VERSION: number`; `RULES: { [string]: Severity }`
UI facts, validated dump, rule findings, contrast, and stacking checks. `CanvasGroup` records styled `groupTransparency` and cumulative `opacity` (default opaque; decoding derives descendant opacity and rejects contradictions). Contrast flattens group contents before applying transparency; transparent groups skip text findings but stay active input targets. Findings do not replace visual review.
