# SimulatedPlayers API

`SimulatedPlayers` runs several simulated clients through one server authority.

## Cases and sessions

### `SimulatedPlayers.run`

Source: [src/simulated-players.luau](../../src/simulated-players.luau). The [relay example](../../examples/simulated-players.luau) is a complete program.

Require the `SimulatedPlayers` root to drive one server authority with 1 to 64 simulated clients.
`run(scenarios, clock?)` binds a fresh `world()` to each named case and returns its Core report and
per-case notes. Use `SimulatedPlayers.failures(run)` for case IDs and failure messages.

The authority prepares once, accepts client actions through `act` and server actions through
`serve`, and supplies its simulation clock through `now`. Each connected client receives a
copy of its own `project` record after preparation and every action. Return acyclic data tables
with scalar keys. The scenario reads these copies with `session.view(player)` and server
observations with `session.facts()`. Simulation gives no evidence of native input, rendering,
network timing or engine replication.

A scenario is `{ id, name, world, run, timeoutSeconds?, limitations? }`. `world()` returns a fresh authority and `run(session)` drives it.
An authority is `{ name, players, prepare, act, serve, project, facts, now, lifecycle? }`. Every field but `lifecycle` is required. `players` is the seat count.
A session is `{ context, players, act, serve, lifecycle, view, facts, note }`. `context` is the ordinary case context. `note(name, value)` keeps a number or string in `run.notes[id]` and attaches the notes to the case.

An optional authority callback `lifecycle(player, transition)` owns respawn policy and state
restoration. Return false without mutating state to refuse a transition. An accepted
`session.lifecycle(player, "disconnect")` drops the view and stops projections for that seat.
Actions and reads from a disconnected seat raise. Only disconnected seats can rejoin. Only
connected seats can disconnect or respawn. An invalid sequence returns false before the
callback runs. Accepted transitions refresh all connected views, including a returning client.

```luau
assert(session.lifecycle(1, "respawn"))
assert(session.lifecycle(1, "disconnect"))
session.act(2, { amount = 5 })
assert(session.lifecycle(1, "rejoin"))
assert(session.view(1).total == session.view(2).total)
```

### `SimulatedPlayers.failures`

`failures(run)` returns the case ID and message for each failure, or the status for
an unsuccessful case without a failure message.

### `SimulatedPlayers.actor`

`actor(player)` formats a seat number as a client actor name.

### `SimulatedPlayers.playerOf`

`playerOf(actor, players)` returns the seat number or nil for unknown or out-of-range actors.

### `SimulatedPlayers.operations`

The Core operations for `act`, `view`, `facts` and `lifecycle`. Only authorities with
a lifecycle callback advertise that capability.

### `SimulatedPlayers.record`

`record(value)` shallow-copies string keys from a table and raises for other values.

### `SimulatedPlayers.field`

`field(value, key)` reads a table field or returns nil for a missing key or non-table value.

### `SimulatedPlayers.items`

`items(value)` collects a table's values into an array, returning an empty array for other inputs.

### `SimulatedPlayers.EXECUTOR`

Reports use the executor name `simulated-multiplayer`.

### `SimulatedPlayers.MAX_PLAYERS`

The maximum seat count is 64.
