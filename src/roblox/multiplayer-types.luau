--!strict

local Core = require "../core"
local Courier = require "./multiplayer-courier"
local FixtureBridge = require "./fixture-bridge"
local InputHost = require "./input-host"
local Native = require "./experience-host"
local PlaceBoot = require "./place-boot"
local ReflectionSnapshot = require "./reflection-snapshot"
local Remotes = require "./multiplayer-remotes"
local Replication = require "./multiplayer-replication"
local Scripts = require "./multiplayer-scripts"
local Types = require "./place-types"

type Instance = Types.Instance
export type Stage = "server" | "player" | "client" | "character" | "disconnected"
export type Network = Courier.Network
export type Subject = {
	name: string,
	userId: number,
	device: string?,
	viewport: { x: number, y: number }?,
	network: Network?,
	joinData: { [string]: unknown }?,
}
export type View = { actor: string, engine: Types.Engine, runtime: Types.Runtime, player: Instance? }
export type Config = {
	projectPath: string,
	identity: PlaceBoot.Identity,
	aliases: { [string]: string },
	engineProvidedInput: boolean,
	clients: { Subject }?,
	network: Network?,
	seed: number?,
	frameSeconds: number?,
	settleSeconds: number?,
	layoutEachFrame: boolean?,
	streaming: "everything"?,
	observe: ((stage: Stage, view: View) -> ())?,
}
export type BridgeOptions = ReflectionSnapshot.Options
export type Deps<B = unknown> = {
	newBridge: (options: BridgeOptions, actor: string) -> FixtureBridge.Bridge,
	cache: PlaceBoot.Cache<B>,
	host: PlaceBoot.Host<B>,
	files: PlaceBoot.Files,
}
export type Run = (body: () -> ...unknown, seconds: number?) -> ...unknown
export type Actor = {
	actor: string,
	engine: Types.Engine,
	runtime: Types.Runtime,
	bridge: FixtureBridge.Bridge,
	run: Run,
	scripts: () -> { string },
}
export type Client = Actor & {
	subject: Subject,
	player: Instance,
	playerGui: Instance,
	camera: Instance,
	serverPlayer: Instance,
	input: InputHost.Simulated,
	device: InputHost.Device,
	stage: () -> Stage,
	network: () -> { dropped: number, discarded: number },
}
export type Diagnostic = { actor: string, kind: string, text: string, source: string }
export type HostOptions = {
	server: Native.Registry?,
	client: ((client: Client) -> Native.Registry)?,
	capabilities: { string }?,
	capture: ((actor: string, checkpoint: string) -> { Core.Artifact })?,
}
type Push = { value: unknown, stamp: number }
export type Phase = "waiting" | "first" | "loaded"
export type Seat = {
	link: Remotes.Link,
	client: Client,
	mirror: Replication.Mirror,
	runtime: Types.SeatRuntime,
	runner: Scripts.Runner,
	state: { up: Courier.Lane, down: Courier.Lane },
	lanes: { arriving: { Courier.Lane }, leaving: { Courier.Lane } },
	phase: Phase,
	stage: Stage,
	connected: boolean,
	snapshots: number,
	pushed: { { object: Instance, member: string } },
	values: { [Instance]: { [string]: Push } },
	close: () -> (),
}

return {}
