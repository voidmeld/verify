# Roblox place API

`Roblox` exports for mounting/booting Rojo projects and loading captured native content facts.

## Mounted place sources

`Roblox.createPlaceCache(host)`, `Roblox.buildPlaceTree(engine, projectPath, dependencies)`, `Roblox.createPlaceRuntime(engine, mounted, options)`, and `Roblox.bootPlace(config, dependencies)` mount and run a Rojo project in the simulated engine (proves no native rendering, input, asset access, or release acceptance).

- **Project mounting:** Resolves `$path` relative to project file; decodes implicit/tagged `Color3`, `Vector2`, `Vector3`, `CFrame`, enum, primitive wrappers, and `$attributes`. `emitLegacyScripts` defaults true (`false` uses `RunContext`; explicit `RunContext` overrides). Supports modern and legacy server/client script execution rules across `Workspace`, `ServerScriptService`, `ReplicatedStorage`, `ReplicatedFirst`, `ServerStorage`, and `PlayerScripts`.
- **Runtime services & globals:**
  - `debug.profilebegin`/`profileend`/`setmemorycategory` are accepted no-ops.
  - `HttpService:JSONEncode` encodes datatypes/Instances/functions/threads as `null`, array-part tables as arrays (holes → `null`), empty tables as `[]`, numeric dict keys as integer strings; cycles/buffers/nonfinite numbers fail.
  - `ReplicatedFirst:RemoveDefaultLoadingScreen()` is a no-op; `ContentProvider:PreloadAsync` accepts empty lists and rejects nonempty as `unsupported_place_asset`.
  - `Humanoid` tracks explicit state (`None` detached, `Running` in Workspace) and `SetStateEnabled` (`StateEnabledChanged`; `None` stays enabled).
  - `AudioEmitter` distance curves (<=400 points, clamped to `[0, 1]`, nonneg distances) and `ParticleEmitter:Emit(count? = 16)`/`Clear()` record diagnostics only.
  - `Attachment.WorldCFrame`/`WorldPosition` derive from nearest ancestral `PVInstance`/`Attachment` and stay coupled with local `CFrame`/`Position`.
  - `Model:ScaleTo` scales parts, pivots, attachments, joints, meshes, sounds, particles, beams, trails, ropes, humanoid metrics, and `AnimationConstraint`s (other constraints refuse before mutating).
  - `MemoryStoreService:GetHashMap()` returns cached handles for positive game IDs (ops need fakes).
  - `DataStoreService` stores deep-copied values in memory per name/scope/kind (`GetAsync`, `SetAsync`, `UpdateAsync`, `IncrementAsync`, `RemoveAsync`; invalid types raise `104:` or `unsupported_data_store_value`; other members raise `unsupported_method`).
  - `Players:GetPlayers()`, `GetPlayerByUserId`, `GetPlayerFromCharacter` work by default; `Workspace:GetServerTimeNow()` follows virtual clock; `UserInputService:GetLastInputType()` tracks dispatched input; `MeshPart` keeps URI-backed `Content` only.
- **Spatial queries (`WorldRoot` on `Workspace` and `WorldModel`):**

| Method | Behavior |
| --- | --- |
| `Raycast(origin, direction, params?)` | Segment (<=15,000 studs) vs boxes/uniform balls; ignores targets containing origin. |
| `Blockcast`, `Spherecast`, `Shapecast` | Sweeps box (<=512), sphere (<=256), or supported part (<=1,024 studs; skips initial overlaps; Terrain cannot be source). |
| `GetPartBoundsInBox`, `GetPartBoundsInRadius`, `GetPartsInPart` | Oriented box/sphere/part overlaps (inclusive contact; `MaxParts = 0` unlimited). |

  - Returns read-only `RaycastResult` (`Instance`, `Position`, `Normal`, `Distance`, `Material`). Filters use `FilterType`, `FilterDescendantsInstances`, `CanCollide`/`CanQuery`/`RespectCanCollide`/`BruteForceAllSlow`, and `PhysicsService` symmetric collision groups.
  - Blocks use boxes, uniform balls use spheres; cylinders/MeshParts/PartOperations/seats/spawns/trusses use oriented boxes; wedges and nonuniform balls raise `unsupported_content` on casts. Nonzero `Tolerance`/`Margin`/`SizeGradient` raise `unsupported`.
  - `Terrain` ray geometry models `FillBlock`, `FillBall`, `FillCylinder`, `WriteVoxels` (res 4, <=4,194,304 voxels), `ReplaceMaterial`, and `Clear` (`IgnoreWater` supported; shape casts/overlaps need `environment.poke` box proxy or raise `unsupported_content`).
- **Engine & stepping:** Construct via `Lute.fixture.bridge().placeEngine()` (cached `PlaceRuntimeEngine` owning `DataModel`, `Position`/`Orientation`/`Rotation`/`CFrame` sync, and `diagnostics`). `Lute.fixture.host` (`Lute.FixturePlaceHost`) and `Lute.fixture.files` provide frozen host/file helpers.
  - Runtime options: `{ aliases, cache, host, methodDoubles?, client? ({ name, userId, viewport }), beforeRender? }`. Preserves pre-existing fakes; call `runtime.closeHandlers` on teardown.
  - `runtime.step(seconds)` runs Studio frame order: virtual input → bound render steps → `RenderStepped` → `PreRender` → `PreAnimation` → `Stepped` → `PreSimulation` → `PostSimulation` → due `task.wait`/`delay` → `Heartbeat` (with `task.defer` queues after each stage).
  - `StudioDeviceSimulatorService` simulates 41 captured non-headset devices (`SetDeviceAsync`, `SetResolutionAsync`, `SetScalingModeAsync`, `GetDeviceAsync`, `StopSimulationAsync`; see [`Roblox.deviceProfiles`](roblox-fakes.md#robloxdeviceprofiles)); `runtime.device()` and `runtime.screenArea(screenGui)` expose current insets.
  - Runaway guards raise `runaway_output` (>10,000 lines) or `runaway_threads` (>100,000 waiting). `Player:LoadCharacterAsync()` destroys old characters after 1s. Module results/errors cache per context; recursive requires raise or hang if yielding.

### `Roblox.buildPlaceTree`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).
`buildPlaceTree<B>(engine, projectPath, dependencies) -> Mounted` — mounts project tree and source facts; invalid projects, values, or host errors raise.

### `Roblox.createPlaceCache`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).
`createPlaceCache<B, C>(host) -> Cache<B, C>` — shared source/compilation cache with isolated execution environments.

### `Roblox.createPlaceRuntime`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).
`createPlaceRuntime(engine, mounted, options) -> PlaceRuntime` — separate client/server module caches, stepping, device facts, close handlers, and `loadFixture(path, anchor)` (runs fixture with `script` bound to mounted `anchor`).

### `Roblox.bootPlace`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).
`bootPlace<B>(config, dependencies) -> Report` — runs bounded boot stages (`settleEarly = true` stops early after warmup once quiescent) and returns stages, diagnostics, and observed roots ([headless place boot](../experience.md#headless-place-boot), [example](../../examples/place-boot.luau)).

### `Roblox.groundSampler`

Source: [src/roblox/place-boot.luau](../../src/roblox/place-boot.luau).
`groundSampler(engine, options?) -> GroundSampler`

Casts straight down in the simulated `Workspace` of a booted place or a fixture engine. It uses the spatial queries above and has their limits.
- `at(x, z)` returns `{ y, slopeDegrees, instance, material }`, or `nil` without ground.
- `survey({ minX, maxX, minZ, maxZ, step })` returns `{ samples, misses, lowest?, highest?, steepest? }`.
- `GroundOptions` is `{ top? (4096), depth? (8192), ignore?, only?, includeWater?, respectCanCollide?, collisionGroup? }`. Setting both `ignore` and `only` raises.

### `Roblox.bootMultiplayerPlace`

Source: [src/roblox/multiplayer-place.luau](../../src/roblox/multiplayer-place.luau). See [multiplayer guide](../multiplayer.md) and [example](../../examples/multiplayer-place.luau).
`bootMultiplayerPlace<B>(config, dependencies) -> MultiplayerPlace`

Boots one server with isolated clients (`config`: `{ projectPath, identity, aliases, engineProvidedInput, clients?, network?, seed?, frameSeconds?, settleSeconds?, layoutEachFrame?, streaming?, observe? }`; `dependencies`: `{ newBridge, cache, host, files }`). Script errors stay in `lines()`/`diagnostics()`; invalid config, unmodelled settings, unsettled clients, `outside_place` waits, unfinished `BindToClose`, and post-close calls raise.

| Member | Signature |
| --- | --- |
| `server` | `MultiplayerPlaceActor` (`{ actor, engine, runtime, bridge, run, scripts }`) |
| `clients`, `client` | `() -> { MultiplayerPlaceClient }`; `(actor) -> MultiplayerPlaceClient` |
| `join`, `rejoin` | `(subject) -> MultiplayerPlaceClient`; `(actor, subject?) -> MultiplayerPlaceClient` |
| `disconnect`, `respawn`, `close` | `(actor) -> ()`; `(actor) -> ()`; `() -> ()` |
| `settle`, `step`, `sleep`, `now` | `(seconds?) -> ()`; `(seconds?) -> ()`; `(seconds) -> ()`; `() -> number` |
| `diagnostics`, `lines`, `host` | `() -> { { actor, kind, text, source } }`; `() -> { string }`; `(options?) -> CaseHost` |

`MultiplayerPlaceClient` adds `{ subject, player, playerGui, camera, serverPlayer, input, device, stage, network }` (`input` is the [simulated input driver](roblox-fakes.md#input-drivers)). `MultiplayerSubject` is `{ name, userId, device?, viewport?, network?, joinData? }`; `MultiplayerNetwork` is `{ seed?, delaySeconds?, unreliableLoss? }`.

### `Roblox.guiTarget`

Source: [src/roblox/gui-target.luau](../../src/roblox/gui-target.luau).
`of(find, services: { playerGui, guiService }) -> ControlTarget` — builds a [`Scenario.control`](scenario.md#scenariocontrol) target from a GuiObject lookup (viewport pixels + GUI inset, clipping/visibility/`Interactable`/`Active` checks, hit-occlusion by buttons/TextBoxes/Active objects).

## Native content facts

### `Roblox.contentFacts`

Source: [src/roblox/content-facts.luau](../../src/roblox/content-facts.luau).
`requests(value) -> { Request }`; `validate(value) -> Capture`; `attach(environment, capture, library?) -> ()`

Loads caller-supplied schema-v1 native captures (`{ schemaVersion, engineVersion, placeId, placeVersion, gameId, rows }`) into the simulated engine via `Lute.fixture.bridge(snapshot, { content = { facts = decoded } })` or `attach`.
- `requests` validates `{ kind = "model", key, version }` (pinned version only), `{ kind = "mesh", key, id }`, and `{ kind = "animation", key, id }` (positive safe integers, unique keys).
- Captures reconstruct `Model`, `BasePart`, `MeshPart` (optional `hasSkinnedMesh`, Box fidelity), `SurfaceAppearance`, `SpecialMesh`, `Attachment`, `Bone`, `Motor6D`, `AnimationConstraint`, `KeyframeSequence`, `Keyframe`, and `Pose` nodes.
- Installs `InsertService:LoadAssetVersion`, `AssetService:CreateMeshPartAsync` (URI `Content`, empty/nil options only), and `KeyframeSequenceProvider:GetKeyframeSequenceAsync` (`rbxassetid://`). Partial reconstructions destroy objects before raising; scripts stay disabled; proves no native mesh collision or playback.
