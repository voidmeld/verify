# Roblox environment API

These `Roblox` exports simulate instances, properties, signals and datatypes without an engine.

## Simulated environment

`Roblox.testEnvironment(options?)` is the optional simulated engine for headless tests. It is plain Luau. It depends on no consumer and reads no generated paths. Do not mount it in a released place.

### What the simulator proves

The simulator proves Luau logic over the declared surface, ordering and disposal. It does not prove rendering, physics, replication, animation, audio, input devices or player capacity. Check a supported behavior against the real engine before you rely on it.

| Layer | Behavior comes from | Engine parity |
| --- | --- | --- |
| `Roblox.testEnvironment` | Built-in and declared classes, and the explicit fakes that you supply. | None. A method that is declared but not implemented raises `unsupported_method`. |
| `Roblox.reflection` and `Roblox.fixtureBridge` | Class defaults and property types from a reflection database. Events, methods, layout, rendering, input and physics exist only where you declare or inject them. | None. The database provides metadata only. |
| `Lute.fixture.bridge` | A serialized reflection snapshot, exported from Studio, and the datatype library bound to it. | Metadata, defaults, enums, brick colors and fonts from the engine that exported it. Behavior stays simulated. |
| Native Studio or Player host | The engine. | The engine. See [execution](../execution.md#native-studio-execution). |

### Defaults and opt-in conveniences

| Behavior | Default | Option |
| --- | --- | --- |
| A handler error only prints, so the environment collects it | Engine-true. | `handlerErrors = "raise"` is a test convenience. |
| A signal count for any signal | Added metering. | None. |
| An unknown member raises | Engine-true. | `fakeOn` and `functionDoubles = true` are test doubles. |
| Selection of a hidden or unselectable control | `"raise"` is a test convenience; `"ignore"` drops the write. | `ui.selection = "native"` accepts the write, as Studio does. |
| Selection outside a `PlayerGui` | Allowed as a test convenience. | `ui.selection = "native"` or `ui.requirePlayerGui = true` rejects the write. |
| `TweenInfo`, `FloatCurveKey` and `Path2DControlPoint` fields | Engine-true values and defaults. | None. |
| A property with no stored default reads `nil` | Engine metadata only. | `defaultProperty` gives the engine value. |
| A derived property such as `TextBounds` | Reads as stored. | `computed` is a test convenience. A computed property is read-only unless it declares `writable = true`. |
| An undeclared write raises | Engine-true. | `undeclaredWrites = true` is a test convenience. |
| An undeclared read raises | Engine-true. | `undeclaredReads = "nil"` is a test convenience. |
| `GetStyled` and `GetStyledPropertyChangedSignal` | Bounded flat style cascade, virtual-time transitions and style notifications. | No native rendering. |

### Options and result

`options` has these fields:

- `classes`: a table of `{super?, creatable?, properties = {name = default}, events = {names}, methods = {name = function | true}}`.
  The built-in classes are `Instance`, `Folder`, `Model`, parts, `GuiObject` (size, position, color, anchor), `Frame`, `CanvasGroup`, `ScrollingFrame`, `TextLabel`, `TextBox`, buttons, `UIListLayout`, `UIPadding`, `ScreenGui`, `Humanoid`, `Animation`, `Animator` and `AnimationTrack`.
- `builtins = false` omits the built-in classes.
- `fakes`.
- `limits`: `attributeNameLength` (default 100) and `attributeStringLength` (unbounded unless set).
- `handlerErrors`: `"collect"` (default) or `"raise"`. See [handler errors](#handler-errors).
- `computed`: a table of `["Class.Property"] = function(object) -> value`. See [computed reads](#computed-reads).
- `undeclaredWrites = true` accepts a write to a property that the class does not declare. See [undeclared writes](#undeclared-writes).
- `scheduler`: a scheduler to use instead of a new one, so that several environments run on one clock.
- `functionDoubles = true` lets a function assignment install a method double. See [method doubles](#method-doubles).

The result has these members:

- `root`, `createInstance(className, props?)`, `defineClass`, `newSignal`, `heartbeat`.
- `createEngineInstance(className, props?)` creates a known engine-owned Instance class, including a class whose metadata forbids script construction. It bypasses only creatability; defaults, property validation, creation hooks and lifetime accounting remain active. Script constructors still use `createInstance` and keep their restrictions. Use `poke` for engine-owned read-only properties.
- `createEngineObject(className, props?)` uses the same allocation path for a known Object class. An Object that does not inherit Instance has no Instance hierarchy, name, attributes or destruction methods. `releaseObject(object)` releases an owned Object or Instance and its signal connections. It is an environment cleanup operation, not a simulated native Object method or garbage collector. Creation hooks and fixture tracking receive Objects.
- `task` with `spawn`, `defer`, `delay`, `wait` and `cancel` on virtual time. Also `scheduler`, `step(seconds)` and `now`.
- `scheduler.block(register)` suspends the current task. The registration may return a cleanup function. The scheduler calls it once when the task resumes or is canceled, then releases it. Cleanup failures enter `scheduler.failures`; cancellation still closes the task.
- Inspection: `childrenOf`, `parentOf`, `descendantOrderOf`, `propertyOf`, `attributeOf`, `isAlive`, `liveObjects` and `liveConnections`.
- `descendantOrderOf(ancestor, object)` returns the registration order within that ancestor, or nil when the object is not its descendant. Moving within the ancestor preserves the order. Leaving and reentering gives a later order. ScreenGui hit testing uses this order to resolve equal DisplayOrder values.
- `propertyOf` can inspect a declared callback. The script-side instance getter still rejects callback reads. Method doubles and undeclared callback names are not exposed by `propertyOf`.
- `poke` and `fire`, which apply an engine-side change and an engine-side event.
- `withhold(object, key, reason)` makes every read of a property raise `reason` until the property is written again.
- `failNext(operation)` and `clearFailures`.
- `errors`, the handler errors that the engine would only print.
- `snapshot(object)`, which returns class, name, set properties, attributes and children as a table for debugging.
- `fake(member, handler)` and `fakeOn(object, name, handler)`.
- `scopeMethods(classes)` takes a map of class names to method handlers. It returns an installer for individual objects and a cleanup function. Objects enrolled in the same scope share their class defaults. An existing method implementation or explicit double takes precedence.
- `provideModifierKeys(provider)` makes every InputObject answer `IsModifierKeyDown` through `provider(name)`, where `name` is `Shift`, `Ctrl`, `Alt` or `Meta`. It returns cleanup. With no provider the answer is false. The simulated input host installs one while it is open.
- `connectionsOf(signal)`, `firesOf(signal)` and `connectionsOfInstance(object)`.
- `onHandlerError(hook)` calls the hook with each handler error that `"collect"` keeps, in the context of the connected handler. It returns a connection.
- `onMutation(hook)` calls the hook after each change with the object, the kind of change (`property`, `attribute`, `tag`, `parent`, `destroy` or `hidden`) and the member, before any signal fires. It returns a connection.
- `factsOf(object)` returns the class, the properties that differ from their defaults, the attributes, the tags and the state that the simulated engine keeps beside properties, such as terrain edits. `adopt(facts)` creates an unparented instance from them, without that side state.
- `hiddenOf`, `hide` and `hiddenChanged` serve that side state. The simulated engine owns them.

`createInstance` takes children in the array part: `createInstance("Model", {Name = "m", childA, childB, Parent = root})`. `Roblox.isInstance(value)` and `Roblox.typeName(value)` identify instances and datatypes. `Roblox.assertInstance(value: unknown)` returns the registered simulated `Instance`. It raises an error for other values. Use it when an unknown or native type contains a simulated instance. It keeps identity after destruction. It rejects lookalike tables, native instances and Object-only values. The weak registry does not keep instances. `isInstance` rejects Objects that do not inherit Instance. `typeName` returns `Object` for those Objects. A Studio Client capture, version `0.744.0.7441077`, confirmed this identity for VirtualInput, its distinct factory objects and its Object-only members.

The package exports the types `Environment`, `EnvironmentOptions`, `EnvironmentDefineOptions`, `EnvironmentSnapshot`, `EnvironmentMethod`, `Signal`, `Connection`, `VirtualScheduler`, `VirtualTask` and `VirtualCallback`. Instance properties and per-class methods are dynamic schema boundaries. Their values still need the class contract of the consumer. Assigning a method dictionary does not prove its signatures.

### Datatypes

`Roblox.datatypes` is a pure Luau copy of the Roblox datatypes. It needs no engine. Each value is a userdata, as in the engine. `type(value)` is `"userdata"`, and table functions refuse it. Values are read-only, compare by value and print with the engine format. So are the constructors: a script cannot add a field to `Vector3` or `CFrame`. Components are rounded to 32-bit floats, and `UDim` offsets are truncated to 32-bit integers, as in the engine. Arithmetic and member errors use the engine messages.

| Datatype | Members |
| --- | --- |
| `Vector2`, `Vector3` | `new`, `zero`, `one`, the axis constants, `X`, `Y`, `Z`, `Magnitude`, `Unit`, `Lerp`, `Dot`, `Cross`, `Abs`, `Ceil`, `Floor`, `Sign`, `Max`, `Min`, `Angle`, `FuzzyEq`, `+`, `-`, `*`, `/`, `//` and unary `-`. `Vector3.FromNormalId` and `Vector3.FromAxis`. |
| `Vector2int16`, `Vector3int16` | `new`, `X`, `Y`, `Z`, `+`, `-`, `*`, `/` and unary `-`. Components wrap to 16 bits. |
| `CFrame` | `new` (position, look-at, quaternion and 12-number forms), `identity`, `Angles`, `fromEulerAnglesXYZ`, `fromEulerAnglesYXZ`, `fromOrientation`, `fromAxisAngle`, `fromMatrix`, `lookAt`, `lookAlong`, the position and vector members, `Rotation`, `GetComponents`, `Inverse`, `Lerp`, `Orthonormalize`, the `ToWorldSpace`, `ToObjectSpace`, `PointTo...` and `VectorTo...` methods, `ToEulerAnglesXYZ`, `ToEulerAnglesYXZ`, `ToOrientation`, `ToAxisAngle`, `FuzzyEq`, `*`, `+` and `-`. |
| `Color3` | `new`, `fromRGB`, `fromHSV`, `fromHex`, `toHSV`, `R`, `G`, `B`, `Lerp`, `ToHSV` and `ToHex`. |
| `UDim`, `UDim2` | `new`, `fromScale`, `fromOffset`, `Scale`, `Offset`, `X`, `Y`, `Width`, `Height`, `UDim2:Lerp`, `+`, `-` and unary `-`. |
| `Rect` | `new` with four numbers or two `Vector2` values, `Min`, `Max`, `Width` and `Height`. |
| `Ray`, `Region3` | Ray origin, direction, unit ray, closest point and distance; region center, size and grid expansion. |
| `Random` | `new`, `NextNumber`, `NextInteger`, `NextUnitVector`, `Shuffle` and `Clone`. Seeded streams are reproducible and clones advance independently. The generator reuses Verify's agent-evaluation stream; sequences do not match Roblox's generator. `Shuffle` operates on a dense array without invoking metamethods and keeps hash entries. |
| `RaycastParams`, `OverlapParams` | Mutable filters, include/exclude arrays, collision group and collision flags; ray water filtering; overlap limit and tolerance. Filter arrays copy on assignment and read. These values configure the WorldRoot query double described above; they do not give a physics engine. |
| `NumberRange`, `NumberSequence`, `ColorSequence` and their keypoints | `new` in each engine form, `Min`, `Max`, `Keypoints`, `Time`, `Value` and `Envelope`. The engine rules for keypoints apply. |
| `BrickColor` | `new` with a number, a name, a `Color3` or three numbers, `palette` (0 to 127), `random`, the named constructors, `Number`, `Name`, `Color`, `r`, `g` and `b`. |
| `Font` | `new`, `fromName`, `fromId`, `fromEnum`, `Family`, `Weight`, `Style` and `Bold`. `Family`, `Weight`, `Style` and `Bold` are writable, as in the engine. |
| `TweenInfo`, `Content`, `FloatCurveKey`, `Path2DControlPoint` | The engine constructors and fields. `Content` has `fromUri`, `fromAssetId`, `fromObject` and `none`. |
| `Enum` | Families, items, `Name`, `Value`, `EnumType`, `IsA`, `GetEnumItems`, `FromName`, `FromValue` and `Enum:GetEnums()`. |

The library also has these functions:

- `typeName(value)` returns the datatype name, or nil for other values.
- `typeof(value)` returns the datatype name, or the result of the builtin `typeof`.
  Luau gives no other way to name a userdata, so code under test must call this function instead of the builtin.
  `Roblox.typeName(value)` also names simulated instances.
- `enumType(item)` returns the family name of an enum item.
- `readCFrame(cframe)` returns `x, y, z` and the nine rotation numbers.
- `create(catalog)` returns a new library bound to `{ enums?, brickColors?, fonts? }`.

The default library has no catalog. Its `Enum` is permissive: any family and any item name exist, and items have no `Value`. `BrickColor`, `Font.fromEnum` and `Font.Bold` need a catalog. A library from `create` or from a [reflection snapshot](roblox-fakes.md#reflection-snapshots) is strict. An unknown family or item raises the engine error. Values from different libraries interoperate. Enum items of the same family and name are equal.

`TweenInfo.new` defaults to 1, `Enum.EasingStyle.Quad`, `Enum.EasingDirection.Out`, 0, false and 0. `FloatCurveKey` tangents default to nil and are writable. `Path2DControlPoint` tangents default to `UDim2.new(0, 0, 0, 0)`.

`tests/datatypes.lute.verify.luau` compares more than 100 probes with results that Studio recorded. A probe that declares a tolerance compares its numbers with that relative tolerance. Floating-point geometry probes declare their tolerances; other probes match exactly.

`Animator:LoadAnimation` returns a track. `Play`, `Stop` and `AdjustSpeed` change `IsPlaying` and `Speed` and fire `Stopped` and `Ended`. The simulator blends no frames. The package exports selected `Datatype...` aliases, plus `DatatypeLibrary` and `DatatypeCatalog`. The defining datatype module declares the other types. These types describe the values for the type checker. At run time each value is a userdata.

### Instance behavior

- Instances support `Parent`, `Name`, children events, find and ancestor lookups and `GetFullName`. The full name leaves out the DataModel, for example `Workspace.Part`. `tostring` gives the name of an instance.
- `WaitForChild(name, timeout?)` returns an existing direct child without yielding. Otherwise it waits on the virtual scheduler until a child is added or renamed to `name`. A positive timeout returns nil when it expires; nil waits indefinitely. Nonpositive timeouts raise before the existing-child lookup. The simulator does not print the engine's infinite-yield warning.
- `Destroy` locks the parent, destroys the descendants and disconnects the signals of the instance.
- Attributes have change signals. Property change signals fire only on change.
- One change fires its events in the order of engine 0.751 in Studio, on the client and the server. No live server was measured.
  `DescendantAdded` fires before `ChildAdded`. `AncestryChanged` fires from the leaves up, before `Changed`.
  `Changed` fires before the property signal, and `AttributeChanged` before the attribute signal.
  `Changed` of a value object gives the new value, and fires for `Value` alone.
  `CollectionService:GetTagged` lists a new instance once its added signal fires.
- Signals start the newest listener first, on separate scheduler coroutines. Engine 0.751 does this in Studio, for Immediate and Deferred signals. Roblox promises no order, so code must not depend on it. The simulated engine runs every signal as Immediate. `connectFirst(signal, handler)` runs its handler before the others, which a fake of an engine service needs. A yielding listener does not suspend the emitter or other listeners. A connection that disconnects before its listener starts is skipped; a started listener may finish after disconnection.
- `signal:Wait()` yields through the existing scheduler until the next fire and returns its complete argument tuple. It ignores previous fires. Resumption and task cancellation release the wait listener.
- `signal:Once(handler)` connects a listener that disconnects before its first run and returns the connection. Disconnecting it earlier skips the listener.
- `signalOf(object, event)` returns `{ fire, connections, fires }` for one event.
  A test can fire the event and count its live connections and fires.
- `connectionsOf(signal)` and `firesOf(signal)` count any signal that the environment made.
  That includes `GetPropertyChangedSignal` and `GetAttributeChangedSignal` results, `heartbeat` and `newSignal()` results.
  A signal from another source raises.
  `connectionsOfInstance(object)` totals the live connections on the event, property and attribute signals of one instance.
  These counts are test conveniences. They change no engine behavior.
- `onCreate(hook)` sees every new instance, including clone copies.
- Attributes accept string, number, boolean, nil, BrickColor, CFrame, Color3, ColorSequence, EnumItem, Font, Instance, NumberRange, NumberSequence, Rect, TweenInfo, UDim, UDim2, Vector2 and Vector3.
  The simulator refuses every other value, including tables, functions and buffers, by type name.
  It judges native userdata by its `typeof` name against the same list.
- A read of a name that is not a property, event or method returns the first child with that `Name`, as the engine does.
  A property, event or method of that name wins.
- Any other unknown read and every unknown write raises the engine error "is not a valid member".
- `defineClass` refuses an existing class, including a built-in class. Call `defineClass(name, spec, {replace = true})` to replace it.
  The new spec replaces the old spec for instances that you create afterward. It is not merged.
- A method declared as `true` has no behavior.
  A call raises `unsupported_method: Class.Method ...` unless a function is given in `methods`, in `options.fakes` or through `fake("Class.Method", handler)`.
  A schema that describes an API is never an implementation. A test that needs a result provides it explicitly.
- `Clone()` remaps instance references inside the clone, and copies attributes and tags.
  It omits nonarchivable descendants and leaves external references external. It does not copy signals.
- The environment includes recursive `FindFirstChildWhichIsA`, exact and inherited ancestor lookup and instance tag methods.

### Reflection and behavior adapters

The built-in schemas are a small declared test surface. They are not a complete reflection database. Use the [reflection and UI adapters](roblox-fakes.md#reflection-and-explicit-ui-fakes) for standard integration.

A custom environment can give two functions:

- `defaultProperty(className, property, fallback)`. A returned `false` is a real default. Return `fallback` for an unmapped property.
- `validateProperty(className, property, value, operation)`. `operation` is `set` for an authored assignment and `poke` for a simulated engine change.

A class property that you declare as `false` has no default and reads `nil`. Reflection declares every database property that way. A property for which the database stores no default reads `nil`, unless the consumer overlay declares a value. A stored `false` stays `false`. Validation runs before mutation. Explicit fakes do not establish native rendering or input fidelity.

`environment.defaultClassProperty(className, property)` reads the same default without allocating an object. It includes inherited properties and the configured default provider. An unknown class or property raises.

### Handler errors

The engine prints an error that a handler raises. It does not raise the error to the caller. The default `handlerErrors = "collect"` matches the engine. The environment appends each message to `errors`.

`handlerErrors = "raise"` is an opt-in test convenience. After a property write, `poke`, `Parent` change, attribute change, method call, `fire` or `Signal:Fire`, the environment rethrows. It joins every message that the operation collected with a newline, removes them from `errors` and raises the result. Every handler still runs first. A nested operation inside a handler does not raise on its own. An error from the operation itself wins and leaves the handler messages in `errors`. Any other value of `handlerErrors` raises when you create the environment.

### Method doubles

A class declares each member that an instance has. A read of any other member raises. A test sometimes needs a member that the schema omits, such as `GetFocusedTextBox` or `IsKeyDown`.

- `fakeOn(object, name, handler)` installs `handler` for that instance only. It returns idempotent cleanup that restores the previous active override. Out-of-order cleanup does not restore an already disposed handler. Later explicit method assignments remain in place. Overrides use the instance's existing method-double storage.
  The call passes the instance as `self`. A second call replaces the first.
  It raises for a property, an event, `ClassName` and `Parent`. It never reaches another instance or a clone.
- `functionDoubles = true` lets `object.Name = function(self, ...) end` do the same.
  A function written to a declared property still goes through validation.
  Without the option, a function assignment to an undeclared member raises "is not a valid member".

Both forms are test doubles, not engine behavior. The engine has no such assignment.

Callback members are `OnInvoke`, `OnServerInvoke`, `OnClientInvoke` and `ShouldDeliverCallback`. They accept assignments but always raise errors on reads. Assignment does not check callability. Use a function for a callable handler. Use nil to clear it. `propertyOf` inspects the stored value without a native member read. Reflected Write and None members also reject reads. This includes computed getters and method doubles. Class specifications can declare inherited restrictions with `access = { Member = "read" | "write" | "none" | "callback" }`. The option is off by default because it would turn a mistyped assignment into a silent member. `fakeOn` is explicit and always available. A double wins over a declared method of the same name. A reference that you read before a replacement keeps the earlier handler.

### Computed reads

`computed = { ["TextLabel.TextBounds"] = function(object) return value end }` answers a read of a derived property. The key is a class name and a property name. A getter on a class also applies to its subclasses. It also makes an undeclared name readable, and `GetPropertyChangedSignal` accepts it. A write or a `poke` to a computed property raises. Declare `{ get = fn, writable = true }` instead of the function to opt in to writes. A write or a `poke` then stores the value and notifies as a normal write does. A read returns the getter result, or the stored value when the getter returns nil. `Clone` copies the stored value of a writable computed property. The getter runs on every read. Fire the changed signal with `poke` on a stored property that it depends on. `propertyOf` and `snapshot` return stored values only. This is a test convenience. It does not compute layout or text metrics. The getter you give does.

### Undeclared writes

The engine refuses a write to a property that the class does not have. The default matches. `undeclaredWrites = true` is an opt-in test convenience. Set `undeclaredReads = "nil"` to return `nil` for unknown keys. A known key can name a property, event, method, child or method double. Unknown keys include values that are not strings. `undeclaredWrites` still controls writes. A write or `poke` then stores the value, fires the property signals and makes the name readable and cloneable. A read of a name that nobody wrote still raises. Events, methods and `ClassName` still refuse a write. Validators still run. The reflection adapter still checks every declared property.

### Hierarchy events

- The events are `AncestryChanged`, `DescendantRemoving` and, for a subtree, `DescendantAdded`.
- Moving a subtree notifies the ancestors that it leaves or enters. A common ancestor receives neither event.
- Removal runs before detachment, with the root before its descendants.
- An ancestry callback on the moved instance or its descendants receives the moved instance and its new parent.
- A same-parent assignment emits no events.
- Reparenting the removing instance from its removal callback fails.
- The simulator dispatches immediately. A native deferred signal mode can expose different callback timing and observed state.
- `task.defer` keeps the engine re-entrancy limit. A thread deferred from a deferred thread is one level deeper. Deferring past 80 levels in one resumption raises `Maximum re-entrancy depth (80) exceeded calling task.defer`.
- The order across events beyond these guarantees is not a contract.

### Held selection navigation

`GuiService:Select(parent)` chooses the eligible descendant with the lowest SelectionOrder inside the input host's PlayerGui. It excludes hidden, nonselectable, noninteractable and off-screen objects. Active does not affect eligibility. A parent with no eligible descendants leaves SelectedObject unchanged. A parent outside the PlayerGui raises an error.

The simulated input host repeats held arrow-key selection after 0.5 seconds, then at intervals of at least 0.12 seconds. Release stops the repeats. A repeat moves the current selection without another `InputBegan` event. A focused TextBox prevents selection movement. The shared Studio case checks the initial delay, repeat movement, release, key events and the end of a collection.

`UserInputService:GetGamepadState()` returns the 24 idle controls for each Gamepad1–Gamepad8 slot, including disconnected slots. Each InputObject identifies its slot and key, with End state and zero position. Other UserInputType values return an empty array. Each call returns a separate array. This initial-state model does not inject gamepad input.

### Input action state

`InputAction:Fire(value)` and `GetState()` share state with simulated keyboard dispatch. The value must match the action type: boolean, number, Vector2 or Vector3. Repeated values emit no event. Boolean transitions emit `Pressed` or `Released` before `StateChanged`. Other types emit only `StateChanged`.
`InputBinding:Fire(value)` on a Scriptable binding feeds its parent InputAction with the same type and enabled rules as `InputAction:Fire`. It raises for any other binding type.
An enabled automatic `InputBinding` whose `UIButton` is a clicked GuiButton fires its Bool action true on the pointer press and false on release. A non-Bool action raises `unsupported_simulated_input`. Touch dispatch to UIButton bindings is not simulated. Pointer, wheel and touch bindings follow [Input actions from device input](roblox-fakes.md#input-actions-from-device-input).

An action must belong to a DataModel and be enabled. Its nearest InputContext must also be enabled. Disabling either resets the state. A parent change resets affected actions, and a type change publishes the new zero state. Clones start at zero. The shared Studio sequence checks these transitions, duplicate suppression and destruction. This model does not establish physical input delivery.

### Haptic requests without motor hardware

The default environment has no haptic motors. `HapticService:IsVibrationSupported()` and `IsMotorSupported()` return false. `HapticEffect:Play()` and `Stop()` accept requests but produce no motor output or `Ended` event. This matches the observed Studio host without haptic hardware. `SetWaveformKeys()` accepts FloatCurveKey arrays only when the effect type is Custom. Native request validation also accepts empty arrays, negative key times, repeated times and values outside 0–1. This model does not simulate waveform playback on supported hardware.

### `Roblox.testEnvironment`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).

`testEnvironment(options: EnvironmentOptions?) -> Environment`

Returns: An isolated engine double with virtual time, declared classes and resource accounting.

Failures: Invalid schemas and options raise. Undeclared or unsupported operations raise when used.

```luau
local environment = Roblox.testEnvironment()
local folder = environment.createInstance("Folder", { Name = "Example" })
folder:Destroy()
assert(environment.liveConnections() == 0)
```

### `Roblox.isInstance`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).

`isInstance(value: unknown) -> boolean`

Returns: True for a registered simulated Instance, including a destroyed one.

Failures: Other values return false.

```luau
assert(Roblox.isInstance(environment.root))
```

### `Roblox.assertInstance`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).

`assertInstance(value: unknown) -> Instance`

Returns: The same registered simulated Instance.

Failures: Native instances, lookalikes and Object-only values raise.

```luau
local instance = Roblox.assertInstance(environment.root)
```

### `Roblox.typeName`

Source: [src/roblox/environment.luau](../../src/roblox/environment.luau).

`typeName(value: unknown) -> string`

Returns: A simulated datatype or instance type name, or the host type name.

Failures: It does not validate a class contract.

```luau
assert(Roblox.typeName(environment.root) == "Instance")
```

### `Roblox.datatypes`

Source: [src/roblox/datatypes/init.luau](../../src/roblox/datatypes/init.luau).

`create(catalog: Catalog) -> Library`; `typeName(value) -> string?`; `typeof(value) -> string`; `enumType(item) -> string?`; `readCFrame(value) -> twelve numbers`

Returns: A catalog-bound datatype library or type/component observations. Constructors listed above return simulated datatype values.

Failures: Invalid components and unknown strict catalog members raise. Catalog-dependent operations fail without a catalog.

```luau
local vector = Roblox.datatypes.Vector3.new(1, 2, 3)
assert(Roblox.datatypes.typeof(vector) == "Vector3")
```

### `Roblox.value`

Source: [src/roblox/value.luau](../../src/roblox/value.luau).

`value(item: unknown) -> Value`; `read(value: Value, key: unknown) -> Value`; `write(value: Value, key: unknown, item: Value) -> ()`; `invoke(value: Value, ...unknown) -> ...Value`

Returns: VM values and the results of table reads or function invocation.

Failures: Invalid VM operations and invoked function errors propagate.

```luau
local wrapped = Roblox.value.value({ count = 1 })
Roblox.value.write(wrapped, "count", Roblox.value.value(2))
local count = Roblox.value.read(wrapped, "count")
```
