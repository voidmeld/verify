--!strict
local Environment = require "./environment"
local Datatypes = require "./datatypes"
local DeviceCatalog = require "./device-catalog"
local Vm = require "./value"
local Generator = require "../core/random"

export type Mapping = {
	toServer: (Instance) -> Instance?,
	toClient: (Instance) -> Instance?,
	receivedByServer: (Instance) -> Instance?,
	receivedByClient: (Instance) -> Instance?,
	retired: (Instance) -> boolean,
}
export type Chunk = () -> Vm.Value
export type Instance = Environment.Instance
export type Diagnostic = { kind: string, text: string, source: string }
export type Engine = {
	game: Instance,
	environment: Environment.Environment,
	newInstance: (string, boolean?) -> Instance,
	service: (string) -> Instance,
	setSourceResolver: (() -> string) -> (),
	currentSource: () -> string,
	record: (string, string, string) -> (),
	isInstance: (unknown) -> boolean,
	datatypes: Datatypes.Library,
	typeName: (unknown) -> string,
	diagnostics: { Diagnostic },
	surface: {
		services: { [string]: boolean },
		memberKind: (string, string) -> string?,
		memberType: (string, string) -> string?,
	},
}
export type ServiceRuntime = {
	localPlayer: Instance?,
	closeHandlers: { () -> () },
	renderSteps: { [string]: (number) -> () },
	renderBindings: { [string]: { priority: number, context: unknown } },
	tagAdded: { [string]: Environment.Signal },
	tagRemoved: { [string]: Environment.Signal },
	guidCount: number,
}
export type Runtime = ServiceRuntime & {
	globals: { [string]: unknown },
	requireInstance: (unknown) -> Vm.Value,
	loadFixture: (path: string, anchor: Instance) -> Vm.Value,
	runScript: (Instance, string) -> thread?,
	step: (seconds: number) -> (),
	screenArea: (screen: Instance) -> { x: number, y: number, width: number, height: number },
	device: () -> DeviceCatalog.Device,
}
export type Seat = {
	role: "server" | "client",
	ordinal: number,
	startedAt: number,
	random: Generator.Generator,
	methods: { [string]: { [string]: unknown } },
	refuse: (message: string) -> never,
}
export type SeatRuntime = Runtime & { frame: (seconds: number) -> (), stopScript: (Instance) -> () }
export type Host<B = unknown, C = Chunk> = {
	read readFile: (path: string) -> string,
	read compile: (source: string) -> B,
	read load: (bytecode: B, chunkName: string, environment: { [string]: unknown }) -> C,
	read encodeJson: (value: unknown) -> string,
	read decodeJson: (text: string) -> unknown,
}
export type Cache<B = unknown, C = Chunk> = {
	read: (path: string) -> string,
	bytecode: (path: string) -> B,
	load: (path: string, environment: { [string]: unknown }) -> C,
}
export type Mounted = { root: Instance, scripts: { Instance }, sources: { [Instance]: string } }
export type Client = {
	name: string,
	userId: number,
	viewport: { x: number, y: number },
	displaySize: DeviceCatalog.DisplaySize?,
}
export type Options<B = unknown> = {
	aliases: { [string]: string },
	cache: Cache<B>,
	host: Host<B>,
	methodDoubles: { string }?,
	client: Client?,
	beforeRender: (() -> ())?,
}

local function checkViewport(label: string, viewport: { x: number, y: number })
	assert(viewport.x > 0 and viewport.x < math.huge, label .. " width must be positive and finite")
	assert(viewport.y > 0 and viewport.y < math.huge, label .. " height must be positive and finite")
end

return { checkViewport = checkViewport }
