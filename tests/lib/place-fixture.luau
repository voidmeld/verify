--!strict

local json = require "@std/json"
local luau = require "@std/luau"
local Test = require "../harness"
local Brief = require "../brief"
local Overlay = require "../../examples/multiplayer-place/overlay"
local Lute = require "../../src/lute"
local Roblox = require "../../src/roblox"
local D = require "../../src/roblox/datatypes"
local E = require "../../src/roblox/environment"
local PlaceBoot = require "../../src/roblox/place-boot"
local PlaceRuntime = require "../../src/roblox/place-runtime"
local Queries = require "../../src/roblox/spatial-query-fakes"
local Snapshot = require "../../src/roblox/reflection-snapshot"
local VM = require "../../src/roblox/value"

export type Own = (() -> ...unknown) -> ()
export type Hit = {
	Instance: E.Instance,
	Position: D.Vector3Value,
	Normal: D.Vector3Value,
	Distance: number,
	Material: unknown,
}
export type BootOpts = {
	identity: PlaceBoot.Identity?,
	subject: PlaceBoot.Subject?,
	firstViewport: PlaceBoot.Viewport?,
	finalViewport: PlaceBoot.Viewport?,
	frames: number?,
	frameSeconds: number?,
	settleEarly: boolean?,
	engineProvidedInput: boolean?,
	observe: PlaceBoot.Observer?,
	projectPath: string?,
	name: string?,
}
export type SourceFixtureOpts =
	{ engine: PlaceRuntime.Engine?, client: PlaceRuntime.Client?, beforeRender: (() -> ())? }
type Env = E.Environment
type Inst = E.Instance
type Eng = PlaceRuntime.Engine
type Rt = PlaceRuntime.Runtime
type V3 = D.Vector3Value
type CF = D.CFrameValue
type Props = { [string]: unknown }
type LoadFn = (luau.Bytecode, string, Props) -> () -> VM.Value
type HostOpts = { readFile: ((string) -> string)?, load: LoadFn? }

local F = { const = Brief.constant, arr = Brief.array, asString = Brief.asString, field = E.vm.read }
function F.noop(...: unknown) end
function F.num(v: unknown): number
	assert(type(v) == "number")
	return v
end
function F.invoke(fn: unknown, ...: unknown): ...unknown
	return E.vm.invoke(E.vm.value(fn), ...)
end
function F.method(fn: VM.Value): (...unknown) -> ...VM.Value
	return function(...: unknown): ...VM.Value
		return E.invoke(fn, ...)
	end
end
function F.tab(v: unknown)
	assert(type(v) == "table")
	return v
end
function F.record(v: unknown): { [unknown]: unknown }
	assert(type(v) == "table" or type(v) == "userdata")
	return setmetatable({}, { __index = v, __newindex = v })
end
function F.read(t: unknown, k: string): unknown
	return F.record(t)[k]
end
function F.write(t: unknown, k: string, v: unknown)
	F.record(t)[k] = v
end
function F.sig(v: unknown): E.Signal
	assert(type(v) == "table")
	local view: { E.Signal } = setmetatable({}, { __index = Brief.constant(v) })
	local r = view[1]
	assert(type(r.Connect) == "function" and type(r.Wait) == "function" and type(r.Fire) == "function")
	return r
end
function F.push<T>(list: { T }, tag: T): (...unknown) -> ()
	return function()
		table.insert(list, tag)
	end
end
function F.counter(): ((...unknown) -> (), () -> number)
	local n = 0
	return function()
		n += 1
	end, function(): number
		return n
	end
end
function F.flag(): ((...unknown) -> (), () -> boolean)
	local hit = false
	return function()
		hit = true
	end, function(): boolean
		return hit
	end
end
function F.collect<T>(out: { T }?): ((T) -> (), { T })
	local list: { T } = out or {}
	return function(v: T)
		table.insert(list, v)
	end, list
end
function F.raise(msg: string): (...unknown) -> ()
	return function()
		error(msg, 0)
	end
end
function F.ok<A...>(fn: (A...) -> ...unknown, ...: A...): boolean
	return (pcall(fn, ...))
end
function F.throws<A...>(needle: string, fn: (A...) -> ...unknown, ...: A...)
	local ran, msg = pcall(fn, ...)
	assert(not ran, "expected the call to raise")
	Test.expect(tostring(msg)):toContain(needle)
end
function F.raisedExact(expected: string, ok: boolean, message: unknown)
	assert(not ok, "expected the call to raise")
	Test.expect(tostring(message)):toBe(expected)
end
function F.refused(body: () -> (), needle: string)
	Test.expect(Brief.failure(body)):toContain(needle)
end
function F.near(a: number, b: number, eps: number?)
	Test.expect(math.abs(a - b) < (eps or 1e-4)):toBe(true)
end
function F.clean(env: Env)
	assert(env.liveConnections() == 0 and env.scheduler.pending() == 0 and #env.scheduler.failures == 0)
end
function F.closeRuntime(rt: Rt)
	for i = #rt.closeHandlers, 1, -1 do
		rt.closeHandlers[i]()
	end
end
function F.ownRuntime(own: Own, rt: Rt)
	own(function()
		F.closeRuntime(rt)
	end)
end
function F.engine(own: Own?, opts: Lute.FixtureOptions?): (Eng, Env, Roblox.DatatypeLibrary, Roblox.FixtureBridge)
	local bridge = Lute.fixture.bridge(nil, opts)
	if own then
		own(bridge.close)
	end
	local eng = bridge.placeEngine()
	return eng, eng.environment, eng.datatypes, bridge
end
function F.host(sources: { [string]: string }, opts: HostOpts?): Lute.FixturePlaceHost
	local b, s: HostOpts = Lute.fixture.host, opts or {}
	return {
		readFile = s.readFile or function(p: string): string
			return assert(sources[p], p)
		end,
		compile = b.compile,
		load = s.load or b.load,
		encodeJson = b.encodeJson,
		decodeJson = b.decodeJson,
	}
end
function F.memFiles(exists: (string) -> boolean): PlaceBoot.Files
	return {
		exists = exists,
		fileType = Brief.constant "file",
		listDirectory = function(): { { name: string, type: string } }
			return {}
		end,
	}
end
function F.bareEngine(): Roblox.PlaceBootEngine
	local env = Roblox.testEnvironment { undeclaredWrites = true, undeclaredReads = "nil" }
	local declared: { [string]: boolean } = { Animator = true, Animation = true, AnimationTrack = true }
	local events: { [string]: { string } } = {
		RunService = {
			"RenderStepped",
			"PreRender",
			"PreAnimation",
			"Stepped",
			"PreSimulation",
			"PostSimulation",
			"Heartbeat",
		},
		Players = { "PlayerAdded" },
		Player = { "CharacterAdded" },
	}
	local function mk(kind: string): Inst
		if not declared[kind] then
			if E.BASIC_CLASSES[kind] == nil then
				env.defineClass(kind, { super = "Instance", events = events[kind] })
			end
			declared[kind] = true
		end
		return assert(env.createInstance(kind))
	end
	local game, services: { [string]: Inst }, diagnostics: { PlaceRuntime.Diagnostic }, src =
		mk "DataModel", {}, {}, Brief.constant "fixture"
	return {
		environment = env,
		game = game,
		newInstance = mk,
		isInstance = Roblox.isInstance,
		service = function(name: string): Inst
			if services[name] == nil then
				services[name] = mk(name)
				services[name].Parent = game
			end
			return services[name]
		end,
		datatypes = Roblox.datatypes,
		diagnostics = diagnostics,
		record = function(kind: string, text: string, origin: string)
			table.insert(diagnostics, { kind = kind, text = text, source = origin })
		end,
		setSourceResolver = function(nextSource: () -> string)
			src = nextSource
		end,
		currentSource = function(): string
			return src()
		end,
		typeName = Roblox.typeName,
		surface = { services = {}, memberKind = Brief.constant(nil), memberType = Brief.constant(nil) },
	}
end
function F.sourceFixture(sources: { [string]: string }, methodDoubles: { string }?, options: SourceFixtureOpts?)
	local s: SourceFixtureOpts = options or {}
	local binding, compilations = s.engine or F.bareEngine(), 0
	local h: PlaceRuntime.Host<luau.Bytecode> = {
		readFile = function(p: string): string
			return assert(sources[p], p)
		end,
		compile = function(src: string): luau.Bytecode
			compilations += 1
			return luau.compile(src)
		end,
		load = function(code: luau.Bytecode, name: string, globals: Props): () -> VM.Value
			return luau.load(code, name, globals)
		end,
		encodeJson = function(v: unknown): string
			return Lute.encode(v)
		end,
		decodeJson = json.deserialize,
	}
	local mounted: PlaceRuntime.Mounted = { root = binding.game, scripts = {}, sources = {} }
	local rt = Roblox.createPlaceRuntime(binding, mounted, {
		aliases = { fixture = "fixture" },
		cache = Roblox.createPlaceCache(h),
		host = h,
		methodDoubles = methodDoubles or { "DataModel", "RunService", "HttpService" },
		client = s.client,
		beforeRender = s.beforeRender,
	})
	local function mod(name: string, p: string, parent: Inst?): Inst
		local o = binding.newInstance "ModuleScript"
		o.Name, o.Parent, mounted.sources[o] = name, parent or binding.game, p
		return o
	end
	return {
		compilations = function(): number
			return compilations
		end,
		engine = binding,
		host = h,
		mounted = mounted,
		runtime = rt,
		module = mod,
		run = function(name: string, p: string): VM.Value
			return rt.requireInstance(mod(name, p))
		end,
		close = function()
			F.closeRuntime(rt)
		end,
	}
end
function F.plainRuntime(eng: Eng, client: PlaceRuntime.Client?): Rt
	local h = Lute.fixture.host
	return Roblox.createPlaceRuntime(
		eng,
		{ root = eng.game, scripts = {}, sources = {} },
		{ aliases = {}, cache = Roblox.createPlaceCache(h), host = h, client = client }
	)
end
function F.runtime(own: Own, eng: Eng?, client: PlaceRuntime.Client?): (Rt, Eng)
	local e = eng or F.engine(own)
	local rt = F.plainRuntime(e, client)
	F.ownRuntime(own, rt)
	return rt, e
end
function F.boot(own: Own, sources: { [string]: string }?, tree: Props?, opts: BootOpts?): PlaceBoot.Report
	local s: BootOpts = opts or {}
	local files: { [string]: string } = table.clone(sources or {})
	local projectPath = s.projectPath or "place.project.json"
	if files[projectPath] == nil then
		local root: Props = table.clone(tree or {})
		root["$className"] = "DataModel"
		files[projectPath] = Lute.encode { name = s.name or "FixturePlace", tree = root }
	end
	local overlay, bridge = Overlay(files), Lute.fixture.bridge()
	local h = overlay.host
	own(bridge.close)
	local report = Roblox.bootPlace({
		projectPath = projectPath,
		identity = s.identity or { universeId = 0, placeId = 0, placeVersion = 0 },
		subject = s.subject or { name = "Runner", userId = 4, jobId = "fixture-place" },
		aliases = {},
		firstViewport = s.firstViewport or { x = 800, y = 600 },
		finalViewport = s.finalViewport or { x = 800, y = 600 },
		frames = s.frames,
		frameSeconds = s.frameSeconds,
		settleEarly = s.settleEarly,
		engineProvidedInput = s.engineProvidedInput == true,
		observe = s.observe,
	}, { newEngine = bridge.placeEngine, host = h, cache = Roblox.createPlaceCache(h), files = overlay.files })
	F.ownRuntime(own, report.runtime)
	return report
end
function F.cast(env: Env, world: Inst, name: string): (Inst, ...unknown) -> Hit?
	local fn = env.method(world, name)
	return function(self: Inst, ...: unknown): Hit?
		local v = fn(self, ...)
		return if v == nil then nil else Queries.expectResult(v)
	end
end
function F.overlap(env: Env, world: Inst, name: string): (Inst, ...unknown) -> { Inst }
	local fn = env.method(world, name)
	return function(self: Inst, ...: unknown): { Inst }
		local v = fn(self, ...)
		assert(type(v) == "table", "expected query parts")
		local out: { Inst } = {}
		for _, item in v do
			table.insert(out, E.assertInstance(item))
		end
		return out
	end
end
function F.diagTexts(eng: Eng): { string }
	local out: { string } = {}
	for _, e in eng.diagnostics do
		table.insert(out, ("%s %s: %s"):format(e.kind, e.source, string.split(e.text, "\n")[1]))
	end
	return out
end
function F.snapProp(datatype: string, scriptability: string?, tags: { string }?): Snapshot.Property
	return { datatype = datatype, scriptability = scriptability or "ReadWrite", tags = tags or {} }
end
function F.snapClass(
	super: string?,
	props: { [string]: Snapshot.Property }?,
	tags: { string }?,
	defaults: Props?,
	events: { string }?,
	methods: { string }?
): Snapshot.ClassEntry
	return {
		superclass = super,
		tags = tags or {},
		properties = props or {},
		defaults = defaults or {},
		events = events,
		methods = methods,
	}
end
function F.snap(classes: { [string]: Snapshot.ClassEntry }, version: string?): Roblox.ReflectionSnapshot
	return { schemaVersion = 2, engineVersion = version, classes = classes }
end
function F.widgetEnv(): (Roblox.Environment, (string, { [unknown]: unknown }?) -> Inst, (Inst?, string?) -> Inst)
	local e = Roblox.testEnvironment {
		classes = {
			Widget = {
				super = "Instance",
				properties = { Label = "", Count = 0 },
				events = { "Pinged" },
				methods = {
					Ping = true,
					Double = function(self: Inst, value: number): number
						return F.num(self.Count) + value * 2
					end,
				},
			},
		},
	}
	local function fl(parent: Inst?, name: string?): Inst
		return e.createInstance("Folder", { Parent = parent, Name = name })
	end
	return e, e.createInstance, fl
end

return F
