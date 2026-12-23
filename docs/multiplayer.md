# Multiplayer places

`Roblox.bootMultiplayerPlace(config, dependencies)` boots one Rojo project as a server with isolated simulated clients (separate data models, scripts, input, cameras, devices; clients communicate only through the server).

| Need | Tool |
| --- | --- |
| One client in one place | [Headless place boot](experience.md#headless-place-boot) |
| Plain server authority rule | [Simulated players](experience.md#simulated-players) |
| Real clients, physics, rendering, network | [Coordinated native clients](experience.md#coordinated-native-clients) |

## Boot a place

Pass `config` (`projectPath`, `identity`, `aliases`, `engineProvidedInput`, `clients` with `device` from [`Roblox.deviceProfiles`](api/roblox-fakes.md#robloxdeviceprofiles) or `viewport`) and `dependencies` (`newBridge(options, actor)` forwarding `scheduler`/`layout`, `cache`, `host`, `files`).
- Server runs 4 frames before `clients` join in order as `client-1`..`client-N`.
- Always call `place.close()` (runs `BindToClose` up to 30 simulated seconds, stops scripts, releases connections; raises on unfinished `BindToClose` or deferred refusals).

## Drive the place

- `place.step(seconds?)` steps server then each client; `place.sleep(seconds)` steps until duration elapses. Signals run Immediate regardless of `Workspace.SignalBehavior`.
- `place.server` and each client expose `engine`, `runtime`, `bridge`, `run(body, seconds?)`, and `scripts`. Yielding calls (`task.wait`, `Signal:Wait()`) must run inside `run` (else `outside_place`).
- Clients add `player`, `playerGui`, `camera`, `input`, `device` ([`Scenario.player`](api/scenario.md#scenarioplayer) / [input logs](scenarios.md#replay-recorded-input)), `subject`, `serverPlayer`, and `stage()`.
- `place.lines()` lists warnings/errors with actor; `place.diagnostics()` includes prints.

## Join, leave and respawn

| Call | Effect |
| --- | --- |
| `place.join(subject)` | Adds an unloaded client immediately. |
| `place.settle(seconds?)` | Steps until all clients load and have living characters; raises with stalled stages. |
| `place.disconnect(actor)` / `rejoin(actor, subject?)` | Disconnects client and removes server player/character; reconnects as a fresh client. |
| `place.respawn(actor)` | Loads a new character on the server. |

- **Load stages (`server` → `player` → `client` → `character`):** `PlayerAdded` → `ReplicatedFirst` (`IsLoaded() == false`) → remaining containers + `game.Loaded` + `StarterPlayerScripts` → character load (unless `CharacterAutoLoads == false`).
- **Respawn order:** `CharacterRemoving` + unparent → refill `Backpack` + `CharacterAdded` → `CharacterAppearanceLoaded` → replace `ResetOnSpawn` GUIs → parent character to `Workspace` (old character destroyed 1s later).
- **Leave order:** `CharacterRemoving` → unparent → `Character = nil` → remove `PlayerGui` → `PlayerRemoving` → remove `Player`.
- Zero health fires `Died` and respawns after `RespawnTime`; `Player:Kick` disconnects at frame end; disabled/removed scripts stop threads and disconnect signals (restart from top if re-entered). `DataStoreService` persists across rejoins until `close()` ([place sources](api/roblox-place.md#mounted-place-sources)).

## What a client sees

Server replicates once per frame as an ordered stream (applied on clients next frame at earliest):
- Creates, moves, removals, changes (coalesced per frame at first-change slot with final value), reliable events, and replies keep server order.
- Instances leaving replicated containers are removed on clients (returning restores server values without attribute signals; client-added children remain). Changes to `ReplicatedFirst` after join do not replicate.
- Client edits persist locally until overwritten by server; clients replicate `CFrame`/velocity for own character parts and `SetNetworkOwner` parts.
- Remotes copy tables without metatables/functions; missing instances arrive as `nil`; reliable events queue for listeners, unreliable events drop with engine error on drops 1, 2, 4, 8….

## Isolated and shared

| Isolated per client | Shared |
| --- | --- |
| DataModel, instances, signals, `LocalPlayer`, `PlayerGui`, `PlayerScripts` | One scheduler/clock (for determinism) |
| Module results, `_G`, `shared`, camera, device, input, focus, selection | Immutable source text, bytecode, reflection, datatypes |
| Remote callbacks/queues, RNG, unique IDs, `os.clock` (offset per actor; use `GetServerTimeNow()`) | Place identity, job ID, network model |

## Refused behaviour

Refused operations raise immediately and re-raise on the next `step`/`sleep`/`settle`/`run`/`close` (so `pcall` cannot hide them):
- Refused: `Workspace.StreamingEnabled` (unless `streaming = "everything"`), mixed/sparse/unsupported remote or DataStore values, remotes destroyed >1s ago, unreliable payloads near 1000 bytes, and missing peer remotes. Also refused: client writes to auto-owned unanchored parts, client edits to own character/Backpack/health, object-backed `Content`, and unmodeled layouts (unless `layoutEachFrame = false`; unknown text raises only on [reads](api/roblox-fakes.md#text-layout)).
- Errors use `unsupported_replication`, `unsupported_remote`, `unsupported_remote_argument`, or layout errors. Runaway scripts hit [frame limits](api/roblox-place.md#mounted-place-sources). Chat, prompts, tool equipping, animation replication, physics, and voice are unmodeled.

## Network conditions

`network = { seed?, delaySeconds? (number | { minimum, maximum }), unreliableLoss? }` (config-wide or per-subject) adds per-direction delay (default 1 frame). Reliable events stay ordered per client; unreliable events may reorder, drop, or overtake server state. `seed` makes network, `math.random`, `Random.new()`, and `os.clock` deterministic.

## Run one case on both hosts

`place.host({ server?, client?, capabilities?, capture? })` binds actors to an ordinary [case](api/core.md#coreruncase) (`close()` leaves the place open). Mounting entry/client scripts lets `Roblox.multiplayer.server`/`client` run unchanged on both hosts ([example](../examples/multiplayer-place.luau): `lute run examples/multiplayer-place.luau simulator|studio`).

## Cost

Simulator reference (200 server parts, 30 labels/client; max 64 clients; set `layoutEachFrame = false` if tests do not read layout between frames):
- **2 clients:** 0.04s boot, 0.8ms/frame, 9 MB.
- **8 clients:** 0.12s boot, 3ms/frame, 26 MB.
- **32 clients:** 0.6s boot, 12ms/frame, 123 MB.
