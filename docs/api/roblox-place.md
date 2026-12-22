# Roblox place API

These `Roblox` exports mount and boot a project, and hold captured native content.

## Mounted place sources

`Roblox.createPlaceCache(host)` shares source and compiled bytes. Each load uses its own environment. `Roblox.buildPlaceTree(engine, projectPath, dependencies)` mounts a project with the given engine and file host. `Roblox.createPlaceRuntime(engine, mounted, options)` runs source modules in separate client and server contexts. `Roblox.bootPlace(config, dependencies)` controls the bounded boot stages. These checks do not prove native rendering, input, asset access or release acceptance.

Project properties accept implicit Color3, Vector2, Vector3 and flat CFrame components. They also accept explicit datatype values. Primitive properties accept explicit type wrappers. `$attributes` sets attributes on the root, services and child instances. The environment validates each attribute value.

Project `emitLegacyScripts` defaults to true. Set it to false to mount client and server sources as Scripts with `RunContext`. An explicit `RunContext` property overrides this choice. Boot uses each script context and disabled state. Modern server Scripts run in Workspace, ServerScriptService, ReplicatedStorage, ReplicatedFirst and ServerStorage. Modern client Scripts run in Workspace, ReplicatedStorage, ReplicatedFirst and PlayerScripts. Legacy server Scripts run in Workspace and ServerScriptService. Legacy LocalScripts run in ReplicatedFirst and PlayerScripts. The shared Studio and simulator assertions check both modes, context overrides and disabled sources in the five services.

The place runtime accepts `debug.profilebegin`, `debug.profileend` and `debug.setmemorycategory`. These calls collect no performance or memory measurements. The debug table keeps the host inspection functions. It does not change the host table.

The runtime's `HttpService.JSONEncode` writes engine datatypes, Instances, functions and threads as JSON null. Tables with an array part encode that part and ignore dictionary entries. Holes inside the array part become null. Empty tables become empty arrays. Numeric dictionary keys become integer strings. Cyclic tables fail. The host still encodes strings and numbers. The default host does not model buffer and nonfinite-number encodings, and dictionary keys other than strings and numbers remain unsupported.

`ReplicatedFirst:RemoveDefaultLoadingScreen()` is accepted without rendering a loading screen. Arrival logic can continue, but native loading-screen visibility requires a Studio or Player observation.

The scheduler applies explicit Humanoid state changes. It then emits `StateChanged`. A detached Humanoid reports `None`. A Humanoid in a Model in Workspace starts in `Running`. This behavior does not simulate automatic movement, state physics or network ownership.

Humanoid state-enable flags default to true and reset on cloning. `SetStateEnabled` emits `StateEnabledChanged` even for repeated writes; `None` remains enabled and ignores writes. Flags describe configured state-machine policy; the simulator has no automatic state machine.

The reflected environment gives Workspace and WorldModel these `WorldRoot` methods. Queries read current descendants of that world. A nested WorldModel is a separate world. Queries do not advance physics or move the source part.

| Method | Geometry and result |
| --- | --- |
| `Raycast(origin, direction, params?)` | Finite segment against oriented boxes and uniform balls; nearest hit or nil. Origins inside a target do not hit that target. Direction magnitude is at most 15000 studs. |
| `Blockcast(cframe, size, direction, params?)` | Translates an oriented box against boxes and balls; nearest hit or nil. |
| `Spherecast(position, radius, direction, params?)` | Sweeps a sphere against boxes and balls, including rounded edge and corner contacts; nearest hit or nil. |
| `Shapecast(part, direction, params?)` | Sweeps the source part's supported geometry and excludes that part. Terrain cannot be a source. Optional frame/size overrides refuse as unsupported. |
| `GetPartBoundsInBox(cframe, size, params?)` | Returns parts whose oriented bounding boxes overlap the oriented query box, including contact. |
| `GetPartBoundsInRadius(position, radius, params?)` | Returns parts whose oriented bounding boxes intersect the query sphere, including contact. |
| `GetPartsInPart(part, params?)` | Returns parts intersecting the source's supported volume, excluding the source. The source must belong to the queried WorldRoot. |

Casts return a read-only `RaycastResult`. It contains `Instance`, contact `Position` in world coordinates, outward unit `Normal`, traveled `Distance` and target `Material`. Shape casts skip targets that intersect or touch the initial shape. Direction length must not exceed 1024 studs. Each size must not exceed 512 studs. Sphere radius must not exceed 256 studs. A zero direction misses. Sizes must be positive. An overlap radius can be zero. Nonfinite inputs and CFrames without orthonormal axes fail. Simultaneous hits and overlap arrays use descendant order. Roblox does not guarantee this order. A box contact can have several valid points. Verify returns a point in that contact region.

Both parameter types use `FilterType` and `FilterDescendantsInstances`. Filters include the listed roots and their descendants. `IncludeInstances=nil` adds no restriction. An empty table includes nothing. `ExcludeInstances` takes priority over inclusion. Legacy and modern filters combine. With default flags, a part is eligible when `CanCollide` or `CanQuery` is true. Set `CanCollide=false` before you use `CanQuery=false` to exclude a part. `RespectCanCollide=true` uses only `CanCollide`. `CanTouch` has no effect. `BruteForceAllSlow` bypasses part collision flags and group masks. Instance filters still apply.

Collision groups use symmetric masks. Configure them with `PhysicsService.RegisterCollisionGroup`, `UnregisterCollisionGroup`, `IsCollisionGroupRegistered`, `CollisionGroupSetCollidable` and `CollisionGroupsAreCollidable`. PhysicsService and Workspace share the environment workspace rules. The corresponding WorldRoot methods keep separate WorldModel rules when the snapshot declares them. Unregistered groups use the default collidable mask. Group IDs, renaming and other unimplemented methods raise the usual unsupported-method error. `MaxParts=0` gives unlimited results. Positive values limit overlap results. Negative values fail. Verify validates every eligible candidate, even after it reaches the limit. A partial result cannot hide unsupported content.

Block Parts use box geometry. Uniform Ball Parts use sphere geometry. Cylinders, MeshParts, PartOperations, seats, spawn locations and trusses use their oriented `CFrame` and `Size` box. PartOperations include unions. Bounds queries use boxes for every BasePart. This model has no mesh triangles, concavity, union decomposition or cylinder curvature. Other collision shapes raise `unsupported_content`. These include wedges and nonuniform balls. Bounds queries can inspect their boxes.

Terrain ray geometry comes from `FillBlock`, `FillBall`, `FillCylinder`, `WriteVoxels`, `ReplaceMaterial` and `Clear`. Fills overwrite earlier occupied volumes, including carving with Air. Blocks and cylinders follow their CFrame; cylinders use local Y as their axis. Later fills survive earlier replacements. Replacements affect matching occupied material within the region, including replacement with Air; replacing Air does not create terrain. Clear removes all edits. WriteVoxels and ReplaceMaterial require resolution 4 and grid-aligned Region3 bounds of at most 4,194,304 voxels. Voxel arrays must match all three dimensions, with finite occupancy in `[0, 1]`. Validation finishes before edits apply. Input tables are copied into geometry. Each occupied voxel is a box filled upward from its bottom by its occupancy fraction. This analytic model preserves disconnected layers and supports rays in any direction; it does not implement native smooth-terrain meshing or voxelization of fill boundaries.

Terrain rays share ordinary instance filters, the Default collision group and nearest-part selection. IgnoreWater excludes water volumes. Authored terrain shape casts raise `unsupported_content`; overlap queries still need an explicit box proxy. For a uniform terrain proxy without edits, use `environment.poke` to provide `CFrame`, `Size` and `Material`. Queries use that box. Missing proxy facts raise `unsupported_content`. `Shapecast` cannot cast a Terrain source.

Nonzero `OverlapParams.Tolerance`, `RaycastParams.Margin` and `RaycastParams.SizeGradient` raise `unsupported`. Verify does not silently change the requested volume. Margin and SizeGradient accept validated values, then fail explicitly during a query. Spatial results prove only this geometry model. They do not prove native physics or floating-point parity. The query fails when it cannot resolve a box contact numerically.

AudioEmitter distance curves copy inputs, outputs and cloned state. Negative finite distances become zero. Finite volumes stay within `[0, 1]`. These rules match the native setters. Invalid keys or values fail before the curve changes. The simulator accepts at most 400 points. It does not simulate audibility or audio output.

The ParticleEmitter method double accepts finite nonnegative integer Emit counts, defaulting to 16, and Clear requests. These produce `effect` diagnostics recording the request only. No particles, visibility, lighting or rendering are simulated or proved.

Fixture engines compute Attachment.WorldCFrame and WorldPosition from local CFrame and the nearest ancestral PVInstance or Attachment, through intervening folders. BasePart ancestors use CFrame rather than PivotOffset; other PVInstances use their pivot. Detached attachments use their local frame. Parent movement and reparenting affect subsequent reads. World-space writes convert to local coordinates, and Position/CFrame writes stay coupled. Position writes preserve rotation. This covers static attachment transforms, not animated bone transforms, constraint solving or native property-change event parity.

`Model:ScaleTo` scales about the current pivot and keeps nested model factors and cloned scale state. Supported geometry includes part sizes and pivot offsets, attachment frames, joint C0/C1, mesh offsets and file-mesh scale. It includes sound rolloff distances and particle size, speed and acceleration. It also includes beam widths and curves, trail minimum and maximum length, and rope length and thickness. Supported Humanoid properties are hip height, speed, jump height and jump power. AnimationConstraint translation scales linearly and its maximum force and torque scale cubically; strength and damping remain unchanged. Motor6D/Bone animated transforms and light range remain unchanged. Edited properties become the new basis for later scaling; unchanged property sizes keep their original basis. Part positions use floating-point transformations. Constraints other than ropes and animation constraints refuse before geometry changes; constraint dynamics and other geometric properties require an explicit host or native execution.

Lute consumers use `Lute.fixture.host` for filesystem reads, compilation, environment-bound loading and JSON, and `Lute.fixture.files` for project traversal. Both tables are frozen; clone the host when injecting fixture sources. `Lute.FixturePlaceHost` is its exported type. Consumers keep project paths and game-specific setup rather than copying this platform wiring.

Project `$path` values resolve relative to the project file's directory. Absolute paths remain absolute. Project properties decode Rojo's tagged Color3, Vector3, CFrame and enum values through the engine's datatype library. Malformed components and unknown enum values fail before assignment.

The modeled `ContentProvider.PreloadAsync` accepts an empty request without callbacks. It rejects nonempty requests as `unsupported_place_asset`; it does not fetch assets or report a fabricated asset status.

`PlaceRuntimeEngine.environment` owns the simulated environment. The binding gives the runtime its DataModel, instance constructor, service lookup, datatypes and source diagnostics. Runtime and boot use public environment operations for properties, events and method doubles. The engine contract has no mutable `stateOf` or `serviceMethods` table.

Construct it with `Lute.fixture.bridge().placeEngine()`. Use `engine.environment.scheduler` for time, `environment.fire(instance, event, ...)` for events and `environment.fake` or `fakeOn` for explicit method doubles. `Position`, `Orientation` and `Rotation` of a part or an attachment stay in step with its `CFrame`. One write that moves or turns a part fires `Changed` for all four, in the order of the engine. A write that changes nothing fires nothing. The reflected environment models pivots, descendant placement and oriented model bounds; it does not simulate joints, collisions or physics. Set a model's primary part or world pivot when its orientation matters; an unset pivot uses the largest descendant part as its basis.

Runtime options are `{ aliases, cache, host, methodDoubles?, client?, beforeRender? }`. `methodDoubles` selects classes for the existing runtime method doubles. Omit it to use the standard simulation. Give an explicit list to restrict the methods. An empty list installs none. The runtime applies this selection to existing and new instances. Call each function in `runtime.closeHandlers` when the host closes. This stops registration. Unselected media and physics methods get no behavior.

Runtime defaults preserve methods configured before runtime creation. `environment.hasFake(instance, member)` finds object overrides, inherited class fakes and class handlers. Closing removes only runtime overrides and listeners. It keeps caller methods.

`MemoryStoreService:GetHashMap()` gives cached handles with native structure when the game ID is positive. Reads, writes, expiry, contention and sharing across servers need explicit injected behavior. Handle creation proves none of these operations.

`DataStoreService` opens one store for each name, scope and kind, and keeps values until the place closes. `GetAsync`, `SetAsync`, `UpdateAsync`, `IncrementAsync` and `RemoveAsync` answer at once and copy every value. A value that the engine cannot store raises `104: Can't store ... in DataStore.` Tables with gaps or mixed keys and numbers that are not finite raise `unsupported_data_store_value`. Every other member raises `unsupported_method`. Budgets, failures, versions, metadata and other servers have no model. Use `environment.fake` for them.

Signals call their handlers inside `Fire`. The `SignalBehavior` of the project changes nothing in this model.

`Players:GetPlayers()`, `GetPlayerByUserId(id)` and `GetPlayerFromCharacter(character)` are simulated by default over the Player children of the service, with no place runtime. A configured fake or method double for any of them replaces the default; the other two still call `GetPlayers`.

`Workspace:GetServerTimeNow()` follows the virtual scheduler clock, starting at simulated epoch zero. `UserInputService:GetLastInputType()` starts at `None` and follows dispatched input events; close handlers disconnect its listeners. These are controlled simulation inputs, not OS input or wall-clock synchronization. The mesh-part double keeps URI-backed `Content` and refuses empty or object-backed content; it performs no asset load and proves no asset access or appearance.

`bridge.placeEngine()` returns one cached engine for runtime and boot. The engine uses the bridge environment and reflection metadata. It owns a DataModel. Its service lookup creates only reflected services. Script construction restrictions still apply. The boot report keeps source diagnostics and observed roots. No separate diagnostic adapter is necessary.

The optional `client = { name, userId, viewport = { x, y } }` creates a Player, PlayerGui and camera. Viewport dimensions must be positive and finite. This sets `runtime.localPlayer` and `Players.LocalPlayer`. It does not start scripts or create a character. `runtime.step(seconds)` advances the clock and runs one frame. It calls `beforeRender()` before render events. Hosts can use `bridge.layout.step` there. The frame follows the order measured in Studio: virtual input, bound render steps, `RenderStepped`, `PreRender`, `PreAnimation`, `Stepped`, `PreSimulation`, `PostSimulation`, the due threads of `task.wait` and `task.delay`, `Heartbeat`. Threads of `task.defer` run after `PreRender`, `PreAnimation`, `PreSimulation`, `PostSimulation`, the due threads and `Heartbeat`. A thread in `Signal:Wait()` resumes inside the fire. Reader errors stop execution before render publication. These frames do not prove native rendering or physics.

`StudioDeviceSimulatorService:SetDeviceAsync(id)` applies captured Studio facts for the 41 built-in devices that are not headsets, such as `iphone_14`. A phone or tablet starts in the orientation that Studio gives it, which is Portrait for `iphone_14`. In Portrait, `SetResolutionAsync` takes the long side first, so `(844, 390)` gives a screen 390 wide. `SetScalingModeAsync` stores the mode that `GetScalingModeAsync` answers and changes no size. `GetDeviceAsync()` returns the current id, or `default` when no device is simulated. `StopSimulationAsync()` and `SetDeviceAsync("default")` end the simulation. The client viewport returns, or in a runtime without `client` the values that the device replaced. [`Roblox.deviceProfiles`](roblox-fakes.md#robloxdeviceprofiles) names the common ones. `runtime.device()` returns current device facts. `runtime.screenArea(screenGui)` returns the device area for that ScreenGui and its `ScreenInsets`. `IgnoreGuiInset` selects `DeviceSafeInsets` or `CoreUISafeInsets`, as in Studio.

The runtime records every error of a script, an event handler or a delayed callback in `engine.diagnostics`, with the script that owns it. `task.cancel` cancels the scheduled thread. `task.wait` and `wait` return the simulated time until they resumed, and at least the time asked for, so a loop that adds it up ends. A wait that ends in the frame in which it began gives 0. Render-step callbacks run by priority, then by name, in the context of the script that bound them. A coroutine that waits keeps the context of the script that started it. A callback such as `OnClientInvoke` runs in the context of the script that set it, and raises the message of the engine when that script is gone.

A place that runs away inside one frame stops with an error. More than 10,000 lines raise `runaway_output`, with the last line and its script. More than 100,000 waiting threads raise `runaway_threads`.

`host.load` may suspend, for example to read a file. The place then waits, also in a coroutine of its own, and the loaded script runs before any other.

`Player:LoadCharacterAsync()` takes the old character out of the tree and destroys it one second later, as Studio does.

ModuleScript results are cached by instance and execution context. Relative requires use the mounted source tree. Runtime and compile failures stay in the cache. Another require raises the same failure. Modules that require each other raise `Requested module was required recursively`; if one of them waits first, for example in `task.wait`, both requires hang without a message, as in Studio.

### `Roblox.buildPlaceTree`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).

`buildPlaceTree<B>(engine: PlaceRuntimeEngine, projectPath: string, dependencies: TreeDeps<B>) -> Mounted`

Returns: The mounted project tree and source facts.

Failures: Invalid projects, unsupported values and file host failures raise.

```luau
local mounted = Roblox.buildPlaceTree(placeEngine, projectPath, treeDependencies)
```

### `Roblox.createPlaceCache`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).

`createPlaceCache<B, C>(host: PlaceBootHost<B, C>) -> Cache<B, C>`

Returns: A shared source and compilation cache. Module execution environments remain separate.

Failures: Read and compilation failures propagate through the cache operations.

```luau
local cache = Roblox.createPlaceCache(Lute.fixture.host)
```

### `Roblox.createPlaceRuntime`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).

`createPlaceRuntime(engine, mounted, options) -> PlaceRuntime`

Returns: A runtime with separate client/server module caches, stepping, device facts and close handlers.

`runtime.loadFixture(path, anchor)` runs fixture source with the place's engine globals and binds `script` to the mounted anchor. Relative imports resolve from that anchor and use the current context's ordinary module cache. Fixture execution returns a VM value and requires an anchor mounted in this runtime.

Failures: Invalid bindings or unsupported operations raise. Module and compile failures stay cached.

```luau
local runtime = Roblox.createPlaceRuntime(placeEngine, mounted, runtimeOptions)
runtime.step(1 / 60)
for _, close in runtime.closeHandlers do
    close()
end
```

### `Roblox.bootPlace`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).

`bootPlace<B>(config: Config, dependencies: Deps<B>) -> Report`

Returns: A bounded boot report with stages, diagnostics and observed roots.

Failures: An invalid boot configuration raises. Boot operation errors propagate, so a missing project file raises the file host's error and returns no report. The returned report retains recorded source diagnostics.

[Headless place boot](../experience.md#headless-place-boot) describes the configuration, the dependencies, the report and cleanup. The [place boot example](../../examples/place-boot.luau) is a complete program.

```luau
local boot = Roblox.bootPlace(bootConfig, bootDependencies)
```

### `Roblox.bootMultiplayerPlace`

Source: [src/roblox/multiplayer-place.luau](../../src/roblox/multiplayer-place.luau). The [multiplayer guide](../multiplayer.md) owns the behaviour, the limits and the cost. The [shared example](../../examples/multiplayer-place.luau) is a complete program.

`bootMultiplayerPlace<B>(config: MultiplayerPlaceConfig, dependencies: MultiplayerPlaceDeps<B>) -> MultiplayerPlace`

Returns: A booted server with its connected clients, after every client in `config.clients` settled.

Failures: Invalid configuration, an unmodelled place setting and a client that does not settle raise. `step`, `sleep`, `settle`, `run` and `close` raise `unsupported_` messages for refused behaviour, prefixed with the actor. `close` also raises, after it has released everything, when a `BindToClose` callback did not finish. A call that waits outside `run` raises `outside_place`. Script errors do not raise. They appear in `lines()` and `diagnostics()`. After `close()`, every other call raises.

`MultiplayerPlaceConfig` is `{ projectPath, identity, aliases, engineProvidedInput, clients?, network?, seed?, frameSeconds?, settleSeconds?, layoutEachFrame?, streaming?, observe? }`. `identity`, `aliases` and `engineProvidedInput` mean the same as for `bootPlace`. `observe(stage, view)` receives `{ actor, engine, runtime, player? }`.
`MultiplayerPlaceDeps` is `{ newBridge, cache, host, files }`. `newBridge(options: ReflectionSnapshotOptions, actor: string) -> FixtureBridge` must build a new bridge with the given `scheduler` and `layout`.
`MultiplayerSubject` is `{ name, userId, device?, viewport?, network?, joinData? }`. `joinData` answers `Player:GetJoinData()`. Two connected clients cannot share a `userId`.
`MultiplayerNetwork` is `{ seed?, delaySeconds?, unreliableLoss? }`. `delaySeconds` is a number or `{ minimum, maximum }`.

`MultiplayerPlace` has these members:

| Member | Signature |
| --- | --- |
| `server` | `MultiplayerPlaceActor`, `{ actor, engine, runtime, bridge, run, scripts }` |
| `clients`, `client` | `() -> { MultiplayerPlaceClient }`; `(actor: string) -> MultiplayerPlaceClient` |
| `join`, `rejoin` | `(subject) -> MultiplayerPlaceClient`; `(actor, subject?) -> MultiplayerPlaceClient` |
| `disconnect`, `respawn` | `(actor) -> ()` |
| `settle`, `step`, `sleep` | `(seconds?) -> ()`; `(seconds?) -> ()`; `(seconds) -> ()` |
| `now` | `() -> number` |
| `diagnostics`, `lines` | `() -> { { actor, kind, text, source } }`; `() -> { string }` |
| `host` | `(MultiplayerPlaceHostOptions?) -> CaseHost`, where the options are `{ server?, client?, capabilities?, capture? }` |
| `close` | `() -> ()` |

A `MultiplayerPlaceClient` adds `{ subject, player, playerGui, camera, serverPlayer, input, device, stage, network }` to the actor fields. `input` is the [simulated input driver](roblox-fakes.md#input-drivers) and `device` its scenario device. `network()` counts the unreliable messages that the network dropped and those that no listener received.

```luau
local place = Roblox.bootMultiplayerPlace(multiplayerConfig, multiplayerDependencies)
local late = place.join { name = "Cy", userId = 3, device = "console" }
place.settle()
assert(late.stage() == "character")
place.close()
```

### `Roblox.guiTarget`

Source: [src/roblox/gui-target.luau](../../src/roblox/gui-target.luau).

`of(find: () -> unknown, services: GuiTargetServices) -> ControlTarget`

Returns: The [`Scenario.control`](scenario.md#scenariocontrol) target of the GuiObject that `find` returns. `find` runs again for every reading, so a control that is rebuilt stays usable.

Failures: Reading raises when the object or a service lacks the members of the engine class.

`GuiTargetServices` is `{ playerGui, guiService }`. Positions are viewport pixels with the GUI inset added, as input devices expect them. Clipping ancestors and the ScreenGui limit the shown part. A hidden ancestor or a disabled ScreenGui hides the control. `Interactable` set to false disables it, and so does `Active` set to false on a button.
A press reaches the control when no other button, text box or active object lies above it at that point. Labels and inactive frames let it through.

```luau
local target = Roblox.guiTarget.of(function()
    return playerGui:FindFirstChild("Buy", true)
end, { playerGui = playerGui, guiService = game:GetService("GuiService") })
assert(target.see(), "the shop has no buy button")
```

## Native content facts

### `Roblox.contentFacts`

Source: [src/roblox/content-facts.luau](../../src/roblox/content-facts.luau).

`requests(value: unknown) -> { Request }`; `validate(value: unknown) -> Capture`; `attach(environment: Environment, capture: unknown, library: DatatypeLibrary?) -> ()`

Returns: Validated requests, a validated capture, or no value after installing captured-content fakes.

Failures: Invalid IDs, schemas and captured fields raise. Missing IDs and captured refusals raise during a load.
Partial reconstruction destroys its objects before it raises.

```luau
local requests = Roblox.contentFacts.requests { { kind = "model", key = "item", version = 123 } }
assert(#requests == 1)
```

`Roblox.contentFacts.requests(value)` checks a nonempty request array. Each request has a unique `key` and a `kind`. Use `{ kind = "model", key = "item", version = 123 }` for a pinned asset version. Use `{ kind = "mesh", key = "item", id = 123 }` for a mesh. Use `{ kind = "animation", key = "item", id = 123 }` for an animation or keyframe sequence. IDs must be positive safe integers. A model request cannot use an asset ID.

Load caller-supplied captures with the schema below. Verify retains captured facts and reconstruction; capture generation belongs to the caller.

`Roblox.contentFacts.validate(value)` checks a decoded capture and returns it. Use `Lute.fixture.host.decodeJson(text)` to decode a file into plain tables. Schema version 1 has `schemaVersion`, `engineVersion`, `placeId`, `placeVersion`, `gameId` and `rows`. Each row has `request`, `ok` and either `facts` or `refusal`. Successful facts are an array of nodes. A node has `className`, `name` and an optional `parent` index. The root has no parent. Each parent precedes its children. Reference indices point into the same array.

| Class | Captured fields |
| --- | --- |
| Model | `pivot`, `box`, `size`, optional `primaryPart` |
| BasePart | `cframe`, `pivotOffset`, `size`, `canCollide`, `canQuery`, `material`, `materialVariant` |
| MeshPart | `meshId`, `textureId`, `meshSize`, `collisionFidelity`, optional `hasSkinnedMesh` |
| SurfaceAppearance | `colorMap`, `normalMap`, `metalnessMap`, `roughnessMap`, `alphaMode` |
| SpecialMesh | `meshId`, `textureId`, `scale`, `offset` |
| Attachment | `cframe` |
| Bone | `transform` in addition to attachment fields |
| Motor6D | `c0`, `c1`, `transform`, optional `part0`, `part1` |
| AnimationConstraint | `transform`, optional `attachment0`, `attachment1` |
| KeyframeSequence | `loop`, `priority` |
| Keyframe | `time` |
| Pose | `cframe`, `weight`, `easingStyle`, `easingDirection` |

An optional `hasSkinnedMesh` boolean on a MeshPart sets its read-only `HasSkinnedMesh`. A capture without it leaves `HasSkinnedMesh` false; Verify never infers it from bones.

Vectors have three finite components. Frames have the twelve components from `CFrame:GetComponents()`. Enum fields use member names. Map fields contain durable URI strings. An empty string means no map. Mesh capture uses Box collision fidelity. It records native Size and MeshSize. Its part frame and Size define its bounds. Model `box` and `size` record the native bounding box. Animation parent indices retain nested poses. The capture loads sequences through KeyframeSequenceProvider. It does not sample playback.

Pass `{ content = { facts = decodedCapture } }` to `Lute.fixture.bridge` to use the capture in the engine double. Do not also supply `assetVersion`. The bridge uses its own datatype library. For a standalone environment, call `Roblox.contentFacts.attach(environment, decodedCapture, library?)`. The optional library is a `Roblox.datatypes` library for that environment.

The consumer installs InsertService.LoadAssetVersion, AssetService.CreateMeshPartAsync and KeyframeSequenceProvider.GetKeyframeSequenceAsync fakes. Each load builds new instances and remaps references. Model loads go under InsertService. Mesh loads accept URI Content values and no options or an empty options table. Options that could change geometry fail. Animation loads accept `rbxassetid://` strings. GetKeyframes, GetPoses and GetSubPoses return captured children. Missing IDs and captured refusals raise errors. Partial reconstruction destroys its objects before it raises an error.

Captured bounds stay in the fact file. Model methods use the engine double's geometry rules over rebuilt parts. These methods do not simulate mesh collision or deformation. The capture keeps imported content outside a running hierarchy and never requires an imported module. It records no source. Rebuilt scripts are disabled. This format covers the listed fields. It is not a complete place serializer, an asset rights record or native playback proof.
