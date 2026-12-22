# Multiplayer places

`Roblox.bootMultiplayerPlace(config, dependencies)` boots one Rojo project once as a server and connects simulated clients to it.
Each client is a separate data model with its own scripts, input, camera and device. Clients reach each other only through the server, as in the engine.

Use it for rules that depend on several players, such as a shared goal, a trade, a late join or a respawn.
Three other tools cover neighbouring needs:

| Need | Tool |
| --- | --- |
| One client in one place | [Headless place boot](experience.md#headless-place-boot) |
| A rule that you already have as a plain server authority | [Simulated players](experience.md#simulated-players) |
| Real clients, physics, rendering and network | [Coordinated native clients](experience.md#coordinated-native-clients) |

## Boot a place

```luau
local host = Lute.fixture.host
local place = Roblox.bootMultiplayerPlace({
    projectPath = "default.project.json",
    identity = { universeId = 0, placeId = 0, placeVersion = 0 },
    aliases = {},
    engineProvidedInput = false,
    clients = {
        { name = "Ada", userId = 1, device = "desktop" },
        { name = "Bo", userId = 2, device = "phone_portrait" },
    },
}, {
    newBridge = function(options)
        return Lute.fixture.bridge(nil, options)
    end,
    cache = Roblox.createPlaceCache(host),
    host = host,
    files = Lute.fixture.files,
})

local ada = place.client "client-1"
ada.device.key("E", true)
place.sleep(0.5)
assert(#place.lines() == 0, table.concat(place.lines(), "\n"))
place.close()
```

- `newBridge(options, actor)` builds one simulated engine for each actor. Pass `options` to the bridge unchanged, or add your own bridge options to a copy. The boot raises when the bridge ignores the given scheduler or layout.
- `clients` join in order before the call returns. Their actors are `client-1` through `client-N`, the names that `Roblox.multiplayer` and `SimulatedPlayers` use.
- A client takes a `device` name from [`Roblox.deviceProfiles`](api/roblox-fakes.md#robloxdeviceprofiles), or a `viewport` for a plain desktop window.
- The server runs four frames before the first client joins.
- Call `place.close()` even after a failure. It runs the `BindToClose` callbacks for up to 30 simulated seconds, stops every script and releases every connection. Then it raises when a callback did not finish, or when the place refused something after the last step.

## Drive the place

Time moves only when you step it. `place.step(seconds?)` runs one frame for the server and then one for each client. `place.sleep(seconds)` steps until that much time has passed.

Work that a test does between two steps reaches the clients in the next step.

Event handlers run inside `Fire`, whatever `Workspace.SignalBehavior` the project sets. A place with deferred signals boots, but check code that depends on deferred handlers in Studio.

`place.server` and each client hold `engine`, `runtime`, `bridge`, `run` and `scripts`. `run(body, seconds?)` runs a function as a scheduled thread of that actor, steps the place until the function returns, and gives back its results.
It cancels the function when the time is up or the client leaves, and raises. Work that the function started on a client stops when that client leaves.
A call that waits, such as `task.wait` or `Signal:Wait()`, belongs inside `run`. Outside, it raises `outside_place`.
A client also holds `player`, `playerGui`, `camera`, `input`, `device`, `subject`, `serverPlayer` and `stage()`. `serverPlayer` is the Player instance on the server.

`client.device` is a [`Scenario.player`](api/scenario.md#scenarioplayer) device, so the scenario helpers and [input logs](scenarios.md#replay-recorded-input) work on it.

`place.lines()` lists every error and warning with its actor. `place.diagnostics()` also lists prints.

## Join, leave and respawn

| Call | Effect |
| --- | --- |
| `place.join(subject)` | Adds a client and returns it at once. It has not loaded yet. |
| `place.settle(seconds?)` | Steps until every client has loaded and has its living character, also after a respawn or a death. It raises with the stage of each client that did not. |
| `place.disconnect(actor)` | Takes the character, the interface and the Player away from the server, and stops that client. |
| `place.rejoin(actor, subject?)` | Connects the same user again as a new client with new modules, instances and scripts. |
| `place.respawn(actor)` | Loads a new character on the server. |

A client loads in the order of the engine. The stages are `server`, `player`, `client` and `character`:

1. The server creates the Player and fires `PlayerAdded`.
2. The client receives ReplicatedFirst and runs its scripts. `game:IsLoaded()` is false.
3. The client receives everything else, `game.Loaded` fires, and the StarterPlayerScripts copies run.
4. The server loads the character unless `Players.CharacterAutoLoads` is false.

The server makes the copies of StarterPack, StarterCharacterScripts and StarterGui at each spawn, and they reach the client like any other instance. The order is that of Studio:

1. A respawn fires `CharacterRemoving` and takes the old character out of the Workspace.
2. The Backpack is filled again, `Player.Character` changes and `CharacterAdded` fires. The character has no parent yet.
3. `CharacterAppearanceLoaded` fires.
4. A respawn removes the interfaces with `ResetOnSpawn`, also one that the server added in `CharacterAdded`. Fresh copies arrive.
5. The character enters the Workspace.

A client sees the character before the fresh interface copies. An event that the server fires after the spawn finds those copies in place.

The server destroys the old character one second after it left. A player who leaves goes in this order: `CharacterRemoving`, the character leaves the Workspace, `Player.Character` becomes nil, the PlayerGui goes, `PlayerRemoving` fires, and the Player leaves `Players`.

A humanoid whose health reaches zero on the server fires `Died` on both sides. Its player respawns after `Players.RespawnTime`. `Player:Kick` disconnects the client at the end of the frame.
A script stops when it is destroyed or disabled, and when it leaves a place where it may run, also through a parent. Its threads end and its connections disconnect, so a respawned character leaves no old handlers behind. When the script returns to such a place, it starts again from the top, also within one frame.

`DataStoreService` keeps its values until the place closes, so a player who rejoins gets what `PlayerRemoving` saved. The [place sources entry](api/roblox-place.md#mounted-place-sources) lists the calls that it answers.

## What a client sees

The server sends its changes once per frame, as one ordered stream. A client applies them at its next frame at the earliest.

- New instances, moves, removals, changes, reliable events and replies arrive in the order in which the server made them.
- A property, attribute or tag that changes several times in one frame arrives once, in the place of its first change and with its last value. A new instance arrives with its last values.
- An instance that the server makes and destroys in one frame still appears on the clients and goes again.
- An event that is fired before its instance has a parent carries nil. An instance that left the client still arrives as an argument while the server holds it.
- An instance that leaves the replicated containers is removed from the clients. If it returns, clients see the same instance with the values of the server. Its attributes change without their signals. Children that a client added stay.
- This order is measured in Studio. Roblox does not promise it, so use a [network delay](#network-conditions) to find code that depends on it.
- Server changes to ReplicatedFirst after a client joined do not reach that client. An instance that moves out of ReplicatedFirst does. It takes its copy along and has the children that the server has now.
- A client change stays on that client until the server changes the same property.
- A client moves the parts of its own character, and parts that `SetNetworkOwner` gave it. Their CFrame and velocity reach the server and then the other clients.

Remotes follow the [engine rules](https://create.roblox.com/docs/scripting/events/remote). Tables are copied without metatables and functions, and an instance that the receiver does not have arrives as nil. Reliable events wait for a listener. Unreliable events do not. A dropped event writes the error of the engine, for the first, second, fourth and eighth drop and so on.

## Isolated and shared

| Isolated for each client | Shared, and why |
| --- | --- |
| Data model, instances and signals | One scheduler and clock, so that a run repeats exactly |
| `Players.LocalPlayer`, PlayerGui, PlayerScripts and script instances | Source text and compiled bytecode, which scripts cannot change |
| Module results, `_G` and `shared` | Reflection data and datatype values, which are immutable |
| Camera, device, input, focus and selection | Place identity and job id |
| Remote callbacks and queues | The network model that carries messages |
| Random values, unique ids and `os.clock` | |

`os.clock()` starts from a different value on each actor, because real machines share no process clock. Compare times across actors with `workspace:GetServerTimeNow()`.

## Refused behaviour

The boot refuses what it does not model, so that a test cannot pass on a wrong guess.
These raise from the call. They raise again from the next `step`, `sleep`, `settle`, `run` or `close`, so a `pcall` in place code cannot hide them.:

- `Workspace.StreamingEnabled`, at boot. Set `streaming = "everything"` to accept that every client receives every instance.
- A remote argument that mixes numeric and named keys, has gaps, or holds a type that remotes do not carry. An array whose instance the receiver does not have arrives with nil in its place, as in Studio.
- A remote argument that was destroyed more than one second ago. In Studio, one such instance still arrived after 22 seconds and another no longer after 4, because the garbage collector decides.
- A data store value with gaps, mixed keys or a number that is not finite. The engine's result for these is not measured.
- An unreliable payload whose size is too close to the 1000-byte limit to judge.
- A remote that the other side does not have.
- A client write to the CFrame or velocity of an unanchored part whose network owner is automatic.
- A client that destroys or reparents parts, joints or tools in its own character or Backpack, or sets the health of its own character.
- Content backed by an object, such as an editable image.
- An interface mechanism that the simulated layout cannot model, unless `layoutEachFrame` is false. Text of unknown size raises only [where a test reads it](api/roblox-fakes.md#text-layout).

State raises `unsupported_replication`, a remote `unsupported_remote` and a value that it cannot carry `unsupported_remote_argument`. An interface keeps the [error of the layout](api/roblox-fakes.md#text-layout).

One runaway script stops the whole place, because the actors share one scheduler. The [limits of a frame](api/roblox-place.md#mounted-place-sources) are those of every simulated place.

Chat delivery, proximity prompts, tool equipping, animation replication, physics and voice have no model here. Their methods raise `unsupported_method`, or their events do not fire.

## Network conditions

```luau
local network = { seed = 7, delaySeconds = { minimum = 0.05, maximum = 0.2 }, unreliableLoss = 0.1 }
```

Set `network` on the config for every client, or on one subject for that client. The delay applies to each message, in each direction. Without it, a message takes one frame.

- Reliable events of one client keep their order. Their delays differ between clients, so arrivals from two clients can swap.
- Unreliable events can swap with each other, and `unreliableLoss` drops that fraction of them.
- Unreliable events travel on their own, so one can arrive before the state that the server set first.

The same seed repeats the same run. `seed` on the config also decides `math.random`, `Random.new()` and `os.clock` for each actor.

## Run one case on both hosts

`place.host(options)` binds the actors to an ordinary [case](api/core.md#coreruncase), so `context:perform("client-2", operation, payload)` reads the same as with native clients.
Give a `server` registry and a `client(client)` function that returns the registry of each client. Payloads and results are copied like remote arguments. A client that joins or rejoins later gets its registry when it joins. Closing the host leaves the place open.

To run the same entry and client scripts on both hosts, mount them in the project. The simulated place runs `Roblox.multiplayer.server` and `Roblox.multiplayer.client` unchanged.
The [shared example](../examples/multiplayer-place.luau) does this. It records how each client observes one place.

```sh
lute run examples/multiplayer-place.luau simulator
lute run examples/multiplayer-place.luau studio
```

The Studio command runs both hosts, prints every row that differs, and exits 1 when any row does.

## Cost

Measured in the simulator with a server that owns 200 parts and clients that each show 30 labels:

| Clients | Boot and settle | One frame | Live memory |
| --- | --- | --- | --- |
| 2 | 0.04 s | 0.8 ms | 9 MB |
| 8 | 0.12 s | 3 ms | 26 MB |
| 32 | 0.6 s | 12 ms | 123 MB |

Cost grows with the number of clients. The limit is 64. Set `layoutEachFrame = false` when no test reads interface geometry between frames; a direct read still computes layout.
