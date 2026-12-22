--!strict
local Vm = require "./value"

local Types = require "./place-types"
local installServices = require "./place-services"
local Scheduler = require "./scheduler"
local Environment = require "./environment"
local Utf8Library = require "./utf8-library"
local SeatGlobals = require "./seat-globals"

export type Chunk = Types.Chunk
export type Instance = Types.Instance
export type Diagnostic = Types.Diagnostic
export type Engine = Types.Engine
export type Runtime = Types.Runtime
export type Host<B = unknown, C = Chunk> = Types.Host<B, C>
export type Cache<B = unknown, C = Chunk> = Types.Cache<B, C>
export type Mounted = Types.Mounted
export type Client = Types.Client
export type Options<B = unknown> = Types.Options<B>
type Entry = { status: string, waiters: { thread }, value: Vm.Value, failure: unknown }

local RESUMPTION_ROUNDS = 100

local function createCache<B, C>(host: Host<B, C>): Cache<B, C>
	local texts: { [string]: string } = {}
	local bytecodes: { [string]: B } = {}

	local cache = {}

	function cache.read(path: string): string
		local existing = texts[path]
		if existing == nil then
			existing = host.readFile(path)
			texts[path] = existing
		end
		return existing
	end

	function cache.bytecode(path: string): B
		local existing = bytecodes[path]
		if existing == nil then
			existing = host.compile(cache.read(path))
			bytecodes[path] = existing
		end
		return existing
	end

	function cache.load(path: string, environment: { [string]: unknown }): C
		return host.load(cache.bytecode(path), "@" .. path, environment)
	end

	return cache
end

local function resolveAlias(aliases: { [string]: string }, target: string): string?
	local alias, rest = string.match(target, "^@([%w_]+)/(.+)$")
	if alias == nil then
		return nil
	end
	local root = aliases[alias]
	if root == nil then
		return nil
	end
	return root .. "/" .. (rest or "")
end

local function create<B>(engine: Engine, mounted: Mounted, options: Options<B>, seat: Types.Seat?): Types.SeatRuntime
	local aliases = options.aliases
	local cache = options.cache
	local initialPlayer: Instance? = nil
	local initialAdded: { [string]: Environment.Signal } = {}
	local initialRemoved: { [string]: Environment.Signal } = {}
	local runtime = { localPlayer = initialPlayer, tagAdded = initialAdded, tagRemoved = initialRemoved }
	local environment = engine.environment
	local scheduler = environment.scheduler
	local modules: { [string]: { [Instance]: Entry } } = { server = {}, client = {} }
	local fileModules: { [string]: Entry } = {}
	local moduleScopes: { {} } = {}
	local globals: { [string]: unknown } = {}

	local function tagField(name: string, fallback: string): string
		local tag = scheduler.context()
		if type(tag) == "table" then
			for key, value in tag do
				if key == name then
					assert(type(value) == "string", "scheduler context fields require strings")
					return value
				end
			end
		end
		return fallback
	end
	local function context(): string
		return if seat then seat.role else tagField("context", "server")
	end

	local function source(): string
		return tagField("source", "engine")
	end

	engine.setSourceResolver(source)
	scheduler.onFailure(function(message: string)
		engine.record("error", message, source())
	end)

	local recording = false
	local handlerErrors = environment.onHandlerError(function(message: string)
		if recording then
			return
		end
		recording = true
		local ok, failure = pcall(engine.record, "error", message, source())
		recording = false
		if not ok then
			error(failure, 0)
		end
	end)

	local resolveInstanceRequire: (Instance, string) -> Vm.Value
	local requireInstance: (unknown) -> Vm.Value

	local function inherit(values: { [string]: unknown })
		setmetatable(values, { __index = globals })
	end

	local function environmentFor(scriptInstance: Instance): { [string]: unknown }
		local environment: { [string]: unknown } = {}
		inherit(environment)
		environment.script = scriptInstance
		environment.getfenv = function(): unknown
			return environment
		end
		environment.setfenv = function(_level: unknown, replacement: unknown): unknown
			return replacement
		end
		environment.require = function(target: unknown): unknown
			if type(target) == "string" then
				return resolveInstanceRequire(scriptInstance, target)
			end
			return requireInstance(target)
		end
		return environment
	end

	local function load(path: string, globals: { [string]: unknown }): Chunk
		return scheduler.outside(function(): Chunk
			return cache.load(path, globals)
		end)
	end

	local requirePath: (string) -> Vm.Value

	local function awaitEntry(entry: Entry): Vm.Value
		if entry.status == "loading" then
			scheduler.block(function(thread: thread)
				table.insert(entry.waiters, thread)
			end)
		end
		if entry.status ~= "done" then
			error(entry.failure, 0)
		end
		return entry.value
	end

	local function settle(entry: Entry, status: string, value: Vm.Value)
		entry.status = status
		if status == "done" then
			entry.value = value
		else
			entry.failure = value
		end
		local waiters = entry.waiters
		entry.waiters = {}
		for _, thread in waiters do
			scheduler.resume(thread)
		end
	end

	function requirePath(path: string): Vm.Value
		local cached = fileModules[path]
		if cached ~= nil then
			return awaitEntry(cached)
		end
		local environment: { [string]: unknown } = {}
		inherit(environment)
		environment.script = nil
		environment.getfenv = function(): unknown
			return environment
		end
		local entry: Entry = { status = "loading", waiters = {}, value = nil, failure = nil }
		fileModules[path] = entry
		local function run()
			local ok, value = pcall(function(): Vm.Value
				return load(path, environment)()
			end)
			settle(entry, if ok then "done" else "failed", value)
		end
		if scheduler.nested() then
			scheduler.spawn(run)
		else
			run()
		end
		return awaitEntry(entry)
	end

	function resolveInstanceRequire(scriptInstance: Instance, target: string): Vm.Value
		local selfPath = string.match(target, "^@self/(.+)$")
		local base: Instance? = nil
		local rest: string? = nil
		if selfPath ~= nil then
			base = scriptInstance
			rest = selfPath
		else
			local container = scriptInstance.Parent
			local upward = string.match(target, "^%.%./(.+)$")
			if upward ~= nil then
				base = assert(container).Parent
				rest = upward
			else
				local sibling = string.match(target, "^%./(.+)$")
				if sibling ~= nil then
					base = container
					rest = sibling
				end
			end
		end
		if base == nil then
			return requireInstance(target)
		end
		local walk = base
		for segment in string.gmatch(assert(rest), "[^/]+") do
			local child = if segment == ".."
				then walk.Parent
				elseif segment == "." then walk
				else walk:FindFirstChild(segment)
			if child == nil then
				error(
					("place runtime cannot resolve require(%q) from %s"):format(target, scriptInstance:GetFullName()),
					2
				)
			end
			walk = child
		end
		return requireInstance(walk)
	end

	function requireInstance(target: unknown): Vm.Value
		if type(target) == "string" then
			local resolved = resolveAlias(aliases, target)
			if resolved == nil then
				return error(("place runtime cannot resolve require(%q)"):format(target), 2)
			end
			return requirePath(resolved)
		end
		if not engine.isInstance(target) then
			error("Attempted to call require with invalid argument(s).", 2)
		end
		local object = Environment.assertInstance(target)
		if object.ClassName ~= "ModuleScript" then
			error(("Attempted to require a %s"):format(object.ClassName), 2)
		end
		local moduleCache = modules[context()]
		local cached = moduleCache[object]
		if cached ~= nil then
			return awaitEntry(cached)
		end
		local path = mounted.sources[object]
		if path == nil then
			error(("place runtime has no source for %s"):format(object:GetFullName()), 2)
		end
		local entry: Entry = { status = "loading", waiters = {}, value = nil, failure = nil }
		moduleCache[object] = entry
		local function run()
			local ok, value = pcall(function(): Vm.Value
				return load(path, environmentFor(object))()
			end)
			local failure = "Requested module experienced an error while loading"
			if not ok then
				failure ..= ": " .. tostring(value)
			end
			settle(entry, if ok then "done" else "failed", if ok then value else failure)
			if not ok then
				engine.record("error", tostring(value), path)
			end
		end
		if seat then
			local scope = { context = seat.role, source = object:GetFullName() }
			scheduler.scope(scope)
			table.insert(moduleScopes, scope)
			scheduler.spawnTagged(scope, run)
		elseif scheduler.nested() then
			scheduler.spawn(run)
		else
			run()
		end
		return awaitEntry(entry)
	end

	runtime.localPlayer = nil
	runtime.closeHandlers = {
		function()
			handlerErrors:Disconnect()
			for _, scope in moduleScopes do
				scheduler.retire(scope)
			end
			table.clear(moduleScopes)
		end,
	}
	local renderSteps: { [string]: (number) -> () } = {}
	runtime.renderSteps = renderSteps
	runtime.renderBindings = {}
	runtime.tagAdded = {}
	runtime.tagRemoved = {}
	runtime.guidCount = 0
	runtime.dataStore = {
		GetAsync = function(): unknown
			return nil
		end,
		SetAsync = function(): unknown
			return nil
		end,
		UpdateAsync = function(_self: unknown, _key: string, transform: (unknown) -> unknown): unknown
			return transform(nil)
		end,
		RemoveAsync = function(): unknown
			return nil
		end,
		OnUpdate = function(): { Disconnect: () -> () }
			return { Disconnect = function() end }
		end,
	}

	runtime.device, runtime.screenArea = installServices(engine, runtime, options, context, seat)

	globals.game = engine.game
	globals.workspace = engine.service "Workspace"
	globals.Workspace = globals.workspace
	globals.require = requireInstance
	globals.Instance = {
		new = function(className: string, parent: Instance?): unknown
			local object = engine.newInstance(className)
			if parent ~= nil then
				object.Parent = parent
			end
			return object
		end,
		fromExisting = function(template: Instance): unknown
			return template:Clone()
		end,
	}
	local datatypeGlobals: unknown = engine.datatypes
	assert(type(datatypeGlobals) == "table", "expected datatype globals")
	for name, value in datatypeGlobals do
		assert(type(name) == "string", "expected datatype global name")
		globals[name] = value
	end
	globals.typeof = engine.typeName
	local function logger(kind: string): (...unknown) -> ()
		return function(...: unknown)
			local parts: { string } = {}
			for index = 1, select("#", ...) do
				parts[#parts + 1] = tostring((select(index, ...)))
			end
			engine.record(kind, table.concat(parts, " "), engine.currentSource())
			local stopped = scheduler.halted()
			if stopped then
				error(stopped, 0)
			end
		end
	end
	globals.print = logger "print"
	globals.warn = logger "warn"
	globals.task = {
		wait = scheduler.wait,
		spawn = scheduler.spawn,
		defer = scheduler.defer,
		delay = scheduler.delay,
		cancel = scheduler.cancel,
		synchronize = function() end,
		desynchronize = function() end,
	}
	globals.wait = scheduler.wait
	globals.spawn = scheduler.spawn
	globals.delay = function(seconds: number, callback: Scheduler.Task)
		return scheduler.delay(seconds, callback)
	end
	globals.tick = scheduler.clock
	globals.time = scheduler.clock
	globals.elapsedTime = scheduler.clock
	globals.os = {
		clock = scheduler.clock,
		time = function(): number
			return math.floor(1700000000 + scheduler.clock())
		end,
		date = os.date,
		difftime = os.difftime,
	}
	globals.string = string
	globals.table = table
	globals.math = math
	globals.coroutine = coroutine
	globals.bit32 = bit32
	globals.utf8 = Utf8Library.create()
	globals.buffer = buffer
	local runtimeDebug: { [string]: unknown } = { info = debug.info, traceback = debug.traceback }
	runtimeDebug.profilebegin = function(label: string)
		assert(type(label) == "string", "profile label must be a string")
	end
	runtimeDebug.profileend = function() end
	runtimeDebug.setmemorycategory = function(category: string)
		assert(type(category) == "string", "memory category must be a string")
	end
	globals.debug = table.freeze(runtimeDebug)
	globals.select = select
	globals.pcall = pcall
	globals.xpcall = xpcall
	globals.error = error
	globals.assert = assert
	local nativeKinds = { Instance = true, Object = true, RBXScriptSignal = true, RBXScriptConnection = true }
	globals.type = function(value: unknown): string
		local kind = type(value)
		return if kind == "table" and nativeKinds[engine.typeName(value)] then "userdata" else kind
	end
	globals.tostring = tostring
	globals.tonumber = tonumber
	globals.pairs = pairs
	globals.ipairs = ipairs
	globals.next = next
	globals.unpack = table.unpack
	globals.setmetatable = setmetatable
	globals.getmetatable = getmetatable
	globals.rawget = rawget
	globals.rawset = rawset
	globals.rawequal = rawequal
	globals.rawlen = rawlen
	globals.newproxy = newproxy
	globals.shared = {}
	globals._G = {}
	globals._VERSION = _VERSION
	if seat then
		SeatGlobals.install(globals, engine, seat)
	end

	runtime.globals = globals
	runtime.requireInstance = requireInstance

	function runtime.loadFixture(path: string, anchor: Instance): Vm.Value
		assert(mounted.sources[anchor] ~= nil, "fixture anchor is not mounted in this runtime")
		return load(path, environmentFor(anchor))()
	end

	local scopes: { [Instance]: {} } = {}
	setmetatable(scopes, { __mode = "ks" })
	function runtime.runScript(scriptInstance: Instance, scriptContext: string): thread?
		local path = mounted.sources[scriptInstance]
		if path == nil then
			return nil
		end
		local name = scriptInstance:GetFullName()
		local thread = coroutine.create(function()
			local failure = ""
			local ok = xpcall(function()
				local chunk = load(path, environmentFor(scriptInstance))
				chunk()
			end, function(message: unknown)
				failure = tostring(message)
			end)
			if not ok then
				engine.record("error", failure, name)
			end
		end)
		local scope = { context = scriptContext, source = name }
		if seat then
			scheduler.scope(scope)
			scopes[scriptInstance] = scope
		end
		scheduler.tag(thread, scope)
		scheduler.spawn(thread)
		return thread
	end
	function runtime.stopScript(scriptInstance: Instance)
		local scope = scopes[scriptInstance]
		if scope then
			scopes[scriptInstance] = nil
			scheduler.retire(scope)
		end
	end
	local function priorityOf(name: string): number
		local binding = runtime.renderBindings[name]
		return if binding then binding.priority else 0
	end
	local function runRenderSteps(seconds: number)
		local names: { string } = {}
		for name in runtime.renderSteps do
			table.insert(names, name)
		end
		table.sort(names, function(left: string, right: string): boolean
			local a, b = priorityOf(left), priorityOf(right)
			return if a == b then left < right else a < b
		end)
		for _, name in names do
			local callback, binding = runtime.renderSteps[name], runtime.renderBindings[name]
			if callback and binding then
				scheduler.spawnTagged(binding.context, callback, seconds)
			elseif callback then
				scheduler.spawn(callback, seconds)
			end
		end
	end
	local tweens: Environment.Signal<number> = environment.newSignal()
	environment.tweens = tweens
	local renders = seat == nil or seat.role == "client"
	function runtime.frame(seconds: number)
		environment.poke(engine.service "Stats", "FrameTime", seconds)
		local run = engine.service "RunService"
		environment.heartbeat:Fire(seconds)
		if renders then
			if options.beforeRender then
				options.beforeRender()
			end
			runRenderSteps(seconds)
			environment.fire(run, "RenderStepped", seconds)
			environment.fire(run, "PreRender", seconds)
			tweens:Fire(seconds)
			scheduler.drain(RESUMPTION_ROUNDS)
		end
		environment.fire(run, "PreAnimation", seconds)
		scheduler.drain(RESUMPTION_ROUNDS)
		environment.fire(run, "Stepped", scheduler.clock(), seconds)
		environment.fire(run, "PreSimulation", seconds)
		scheduler.drain(RESUMPTION_ROUNDS)
		environment.fire(run, "PostSimulation", seconds)
		scheduler.drain(RESUMPTION_ROUNDS)
		scheduler.expire()
		environment.fire(run, "Heartbeat", seconds)
		if not renders then
			tweens:Fire(seconds)
		end
		scheduler.drain(RESUMPTION_ROUNDS)
	end
	function runtime.step(seconds: number)
		assert(seconds >= 0 and seconds < math.huge, "frame duration must be finite and nonnegative")
		scheduler.elapse(seconds)
		scheduler.drain(RESUMPTION_ROUNDS)
		runtime.frame(seconds)
	end
	local client = options.client
	if client then
		assert(
			client.viewport.x > 0 and client.viewport.x < math.huge,
			"client viewport width must be positive and finite"
		)
		assert(
			client.viewport.y > 0 and client.viewport.y < math.huge,
			"client viewport height must be positive and finite"
		)
		if seat == nil then
			local players = engine.service "Players"
			local player = engine.newInstance("Player", true)
			environment.poke(player, "Name", client.name)
			environment.poke(player, "UserId", client.userId)
			player.Parent = players
			local playerGui = engine.newInstance("PlayerGui", true)
			playerGui.Parent = player
			runtime.localPlayer = player
			environment.poke(players, "LocalPlayer", player)
		end
		local workspace = engine.service "Workspace"
		local camera = engine.newInstance("Camera", true)
		environment.poke(camera, "ViewportSize", engine.datatypes.Vector2.new(client.viewport.x, client.viewport.y))
		camera.Parent = workspace
		environment.poke(workspace, "CurrentCamera", camera)
	end

	return runtime
end

return {
	createCache = createCache,
	resolveAlias = resolveAlias,
	create = create,
}
