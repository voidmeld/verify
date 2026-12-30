# Roblox environment API

`Roblox` exports simulating instances, properties, signals, and datatypes in plain Luau without an engine.

## Simulated environment

`Roblox.testEnvironment(options?)` is an optional plain-Luau simulated engine for headless tests (do not mount in released places).

### What the simulator proves

Proves Luau logic over the declared surface, ordering, and disposal—not rendering, physics, replication, animation, audio, input devices, or player capacity.

| Layer | Behavior source | Engine parity |
| --- | --- | --- |
| `Roblox.testEnvironment` | Built-in/declared classes and explicit fakes (`unsupported_method` otherwise). | None. |
| `Roblox.reflection` / `Roblox.fixtureBridge` | Class defaults and property types from reflection DB; behavior only where declared/injected. | Metadata only. |
| `Lute.fixture.bridge` | Serialized Studio reflection snapshot + bound datatype library. | Snapshot metadata/defaults/enums/colors/fonts; simulated behavior. |
| Native Studio or Player | The engine ([execution](../execution.md#native-studio-execution)). | Native engine. |

### Defaults and opt-in conveniences

| Behavior | Default | Option |
| --- | --- | --- |
| Handler errors | Collected in `errors` (engine-true). | `handlerErrors = "raise"` |
| Unknown member / undeclared write or read | Raises (engine-true). | `fakeOn`, `functionDoubles`, `undeclaredWrites`, `undeclaredReads = "nil"` |
| Selection of hidden/unselectable control | `"raise"` (convenience); `"ignore"` drops. | `ui.selection = "native"` |
| Selection outside `PlayerGui` | Allowed (convenience). | `ui.selection = "native"` or `ui.requirePlayerGui = true` |
| Property with no stored default / derived prop | Reads `nil` / stored value. | `defaultProperty`, `computed` (`writable = true` to allow writes) |
| `GetStyled` / `GetStyledPropertyChangedSignal` | Bounded flat style cascade + virtual transitions. | No native rendering. |

### Options and result

Options:
- `classes`: `{ super?, creatable?, properties, events, methods = { name = fn | true }, access? }`. Built-ins include `Instance`, `Folder`, `Model`, parts, `GuiObject`, `Frame`, `CanvasGroup`, `ScrollingFrame`, `TextLabel`, `TextBox`, buttons, `UIListLayout`, `UIPadding`, `ScreenGui`, `Humanoid`, `Animation`, `Animator`, and `AnimationTrack` (`builtins = false` omits them).
- `fakes`, `limits` (`attributeNameLength` default 100, `attributeStringLength`), `handlerErrors` (`"collect"`|`"raise"`), `computed`, `undeclaredWrites`, `undeclaredReads`, `scheduler` (shared clock), `functionDoubles`, `defaultProperty`, `validateProperty`.

Result members:
- `root`, `createInstance(className, props?)` (array part accepts children), `createEngineInstance` (bypasses creatability only), `createEngineObject` / `releaseObject` (for non-Instance `Object`s), `defineClass`, `newSignal`, `heartbeat`.
- `task` (`spawn`/`defer`/`delay`/`wait`/`cancel`), `scheduler` (`block(register)` suspends with cleanup), `step(seconds)`, `now`.
- Inspection: `childrenOf`, `parentOf`, `descendantOrderOf(ancestor, object)`, `propertyOf` (inspects stored values and declared callbacks), `attributeOf`, `isAlive`, `liveObjects`, `liveConnections`, `connectionsOf`, `firesOf`, `connectionsOfInstance`, `snapshot(object)`.
- `storedOf(object, key)` returns a raw value and never raises on a withheld property. `authoredOf(object, key)` returns the value and whether it differs from the default. `listenersOf(object, event)` counts connections without creating a signal.
- Mutation/faults: `poke`, `fire`, `withhold(object, key, reason)`, `failNext(op)`, `clearFailures`, `errors`, `fake(member, fn)`, `fakeOn(object, name, fn)`, `scopeMethods(classes)`, `provideModifierKeys(provider)`, `onHandlerError`, `onMutation`, `onCreate`, `factsOf`/`adopt`, `hiddenOf`/`hide`/`hiddenChanged`, `defaultClassProperty`.

`Roblox.isInstance`, `Roblox.assertInstance` (retains identity after destruction; rejects lookalikes, native instances, and Object-only values), and `Roblox.typeName` (returns `"Object"` for non-Instance Objects) identify simulated values. Exports `Environment`, `EnvironmentOptions`, `EnvironmentDefineOptions`, `EnvironmentSnapshot`, `EnvironmentMethod`, `Signal`, `Connection`, `VirtualScheduler`, `VirtualTask`, `VirtualCallback`.

### Datatypes

`Roblox.datatypes` is a pure-Luau userdata copy of Roblox datatypes (`type(v) == "userdata"`, read-only, value-equal, 32-bit float components, 32-bit int `UDim` offsets, engine error messages).

| Datatype | Members |
| --- | --- |
| `Vector2`, `Vector3` | `new`, `zero`, `one`, axes, `X/Y/Z`, `Magnitude`, `Unit`, `Lerp`, `Dot`, `Cross`, `Abs/Ceil/Floor/Sign/Max/Min/Angle/FuzzyEq`, arithmetic; `Vector3.FromNormalId`/`FromAxis`. |
| `Vector2int16`, `Vector3int16` | `new`, `X/Y/Z`, wrapping 16-bit arithmetic. |
| `CFrame` | `new`, `identity`, `Angles`, `fromEulerAnglesXYZ/YXZ`, `fromOrientation`, `fromAxisAngle`, `fromMatrix`, `lookAt/lookAlong`, `Rotation`, `GetComponents`, `Inverse`, `Lerp`, `Orthonormalize`, `ToWorldSpace/ToObjectSpace`, `PointTo*/VectorTo*`, `ToEulerAngles*/ToOrientation/ToAxisAngle`, `FuzzyEq`, `*`/`+`/`-`. |
| `Color3` | `new`, `fromRGB`, `fromHSV`, `fromHex`, `toHSV`, `R/G/B`, `Lerp`, `ToHSV`, `ToHex`. |
| `UDim`, `UDim2`, `Rect` | Constructors, fields, `UDim2:Lerp`, arithmetic. |
| `Ray`, `Region3` | Origin/direction/unit/closest point/distance; center/size/grid expansion. |
| `Random` | `new`, `NextNumber`, `NextInteger`, `NextUnitVector`, `Shuffle`, `Clone` (reproducible stream, not Roblox's PRNG). |
| `RaycastParams`, `OverlapParams` | Mutable filters (copied on read/write), collision group/flags, water/limit/tolerance. |
| `NumberRange`, `NumberSequence`, `ColorSequence` | `new`, `Min`, `Max`, `Keypoints`, `Time`, `Value`, `Envelope`. |
| `BrickColor`, `Font` | Constructors, `palette(0..127)`, `random`, properties (`Font.Family/Weight/Style/Bold` writable). |
| `TweenInfo`, `Content`, `FloatCurveKey`, `Path2DControlPoint` | Engine constructors and defaults (`TweenInfo`: `1, Quad, Out, 0, false, 0`; `Content`: `fromUri/fromAssetId/fromObject/none`). |
| `Enum` | Families, items, `Name`, `Value`, `EnumType`, `IsA`, `GetEnumItems`, `FromName`, `FromValue`, `Enum:GetEnums()`. |

Helpers: `typeName(v)`, `typeof(v)` (use instead of builtin `typeof`), `enumType(item)`, `readCFrame(cf)`, `create(catalog)`. Default library has a permissive `Enum` and no catalog; `create(catalog)` / [reflection snapshots](roblox-fakes.md#reflection-snapshots) are strict and interoperate across libraries. `Animator:LoadAnimation` returns a track with `Play`/`Stop`/`AdjustSpeed`/`Stopped`/`Ended` (no frame blending).

### Instance behavior

- Supports `Parent`, `Name`, `GetFullName` (omits DataModel), `tostring`, `WaitForChild(name, timeout?)` (nonpositive timeout raises; positive returns `nil` on expiry; `nil` waits indefinitely without warning), `Destroy`, `Clone` (remaps internal refs, copies attributes/tags, omits non-archivable descendants, drops signals), `FindFirstChildWhichIsA`, ancestor lookups, and tags.
- Event ordering matches Studio 0.751 (client & server): `DescendantAdded` before `ChildAdded`; `AncestryChanged` leaves-up before `Changed`; `Changed` before property signal (`Value` only on value objects); `AttributeChanged` before attribute signal; `CollectionService:GetTagged` updated before added signal.
- Signals run Immediate, newest listener first, on separate coroutines (`connectFirst` runs first; `Wait()` yields until next fire; `Once()` disconnects before first run). `signalOf(object, event)` exposes `{ fire, connections, fires }`.
- Attributes accept primitives, `nil`, `Instance`, and supported value datatypes (refuses tables, functions, buffers).
- Unknown reads fall back to first child of that `Name`, else raise `"is not a valid member"`. `defineClass(name, spec, { replace = true })` replaces a class; methods declared `true` raise `unsupported_method` until faked.

### Reflection and behavior adapters

Use [reflection and UI adapters](roblox-fakes.md#reflection-and-explicit-ui-fakes) for standard integration. Custom environments accept `defaultProperty(className, property, fallback)` and `validateProperty(className, property, value, operation)` (`"set"` or `"poke"`). `environment.defaultClassProperty(className, property)` reads defaults without allocating.

### Handler errors

Default `handlerErrors = "collect"` appends handler errors to `errors`. `handlerErrors = "raise"` runs all handlers, then clears and rethrows collected errors after the outer operation completes (direct operation errors take precedence).

### Method doubles

- `fakeOn(object, name, handler)` installs a per-instance method override and returns idempotent cleanup (raises on properties, events, `ClassName`, `Parent`; never cloned).
- `functionDoubles = true` allows `object.Name = function(self, ...) end` for undeclared members.
- Callback members (`OnInvoke`, `OnServerInvoke`, `OnClientInvoke`, `ShouldDeliverCallback`) and `access = { Member = "read"|"write"|"none"|"callback" }` enforce read/write restrictions (`propertyOf` still inspects stored callbacks).

### Computed reads

`computed = { ["Class.Property"] = fn | { get = fn, writable = true } }` computes derived properties (inherited by subclasses, readable via `GetPropertyChangedSignal`). Writes raise unless `writable = true`; `propertyOf` and `snapshot` read stored values only.

### Undeclared writes

`undeclaredWrites = true` lets writes/`poke` store and signal undeclared properties (events, methods, `ClassName` still refuse). `undeclaredReads = "nil"` returns `nil` for unknown keys.

### Hierarchy events

`AncestryChanged`, `DescendantRemoving` (root before descendants, before detachment; reparenting during removal fails), and `DescendantAdded` notify only left/entered ancestors. Same-parent writes emit nothing. `task.defer` enforces the 80-level re-entrancy limit.

### Held selection navigation

`GuiService:Select(parent)` picks the eligible descendant with lowest `SelectionOrder` inside `PlayerGui` (excludes hidden/nonselectable/noninteractable/off-screen; parent outside `PlayerGui` raises). Held arrow keys repeat after 0.5s, then >=0.12s intervals (blocked by focused `TextBox`). `UserInputService:GetGamepadState()` returns 24 idle controls per `Gamepad1`–`Gamepad8` slot.

### Input action state

`InputAction:Fire(value)` and `InputBinding:Fire(value)` (Scriptable only) validate action type, suppress repeats, and emit `Pressed`/`Released` before `StateChanged`. Enabled automatic `InputBinding` with `UIButton` fires Bool actions on pointer press/release (non-Bool raises `unsupported_simulated_input`). Actions require enabled DataModel + `InputContext` ancestry; disabling/reparenting resets state.

### Haptic requests without motor hardware

`HapticService:IsVibrationSupported()` and `IsMotorSupported()` return `false`. `HapticEffect:Play()`/`Stop()` are no-ops; `SetWaveformKeys()` requires `Custom` type and accepts empty/negative/duplicate/out-of-range keys as observed in Studio.

### `Roblox.testEnvironment`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).
`testEnvironment(options?) -> Environment` — isolated engine double with virtual time, declared classes, and resource accounting; invalid schemas/options or undeclared ops raise.

### `Roblox.isInstance`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).
`isInstance(value) -> boolean` — `true` for registered simulated `Instance`s (including destroyed); `false` otherwise.

### `Roblox.assertInstance`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).
`assertInstance(value) -> Instance` — returns the registered simulated `Instance` or raises for native instances, lookalikes, and Object-only values.

### `Roblox.typeName`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).
`typeName(value) -> string` — returns simulated datatype/instance type name, or host type name.

### `Roblox.datatypes`

Source: [src/roblox/datatypes/init.luau](../../src/roblox/datatypes/init.luau).
`create(catalog) -> Library`; `typeName(value) -> string?`; `typeof(value) -> string`; `enumType(item) -> string?`; `readCFrame(value) -> twelve numbers` — catalog-bound datatype library and helpers; invalid components or unknown strict members raise.

### `Roblox.value`

Source: [src/roblox/value.luau](../../src/roblox/value.luau).
`value(item) -> Value`; `read(value, key) -> Value`; `write(value, key, item) -> ()`; `invoke(value, ...unknown) -> ...Value` — VM value wrappers and table/call helpers.
