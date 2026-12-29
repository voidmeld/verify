--!strict

local Test = require "../harness"
local Brief = require "../brief"
local Client = require "../client-probe"
local Lute = require "../../src/lute"
local Roblox = require "../../src/roblox"
local Environment = require "../../src/roblox/environment"
local Values = require "../../src/roblox/ui-values"

local constant, find, expect = Brief.constant, Brief.find, Test.expect

export type Own = (() -> ...unknown) -> ()
export type Point = { X: number, Y: number }
export type Log = { string }
export type Props = { [unknown]: unknown }
export type Tree = { [string]: unknown }
export type WorldOpts = { name: string?, touch: boolean?, controller: boolean?, dynamic: boolean?, raise: boolean? }
export type BareOpts = { controller: boolean?, raise: boolean?, read: boolean?, folder: boolean?, resetPad: boolean? }

type Instance = Roblox.Instance
type Actor = Roblox.MultiplayerPlaceActor
type MpClient = Roblox.MultiplayerPlaceClient
type Place = Roblox.MultiplayerPlace

local M = {}

M.REMOTES = [[local storage = game:GetService("ReplicatedStorage")
for name, class in { Event = "RemoteEvent", Loose = "UnreliableRemoteEvent", Ask = "RemoteFunction" } do local r = Instance.new(class); r.Name = name; r.Parent = storage end]]

M.ROLL = [[local players = game:GetService("Players")
players.PlayerAdded:Connect(function(p) print("+" .. p.Name) end)
players.PlayerRemoving:Connect(function(p) print("-" .. p.Name) end)]]

function M.m(env: Roblox.Environment, obj: Roblox.Object, name: string, ...: unknown): ...unknown
	return env.method(obj, name)(obj, ...)
end

function M.count(env: Roblox.Environment, target: Instance, event: string): () -> number
	local n = 0
	env.event(target, event):Connect(function()
		n += 1
	end)
	return function(): number
		return n
	end
end

function M.log(
	env: Roblox.Environment,
	targets: Instance | { Instance },
	events: string | { string },
	fmt: ((Instance, string, ...unknown) -> string?)?,
	out: Log?
): Log
	local rows: Log = out or {}
	local objs: { unknown } = if Environment.isInstance(targets) then { targets } else Brief.array(targets)
	local names: { string } = if type(events) == "table" then events else { events }
	for _, item in objs do
		local obj = Environment.assertInstance(item)
		for _, ev in names do
			env.event(obj, ev):Connect(function(...: unknown)
				local line = if fmt then fmt(obj, ev, ...) else ev
				if line ~= nil then
					table.insert(rows, line)
				end
			end)
		end
	end
	return rows
end

function M.makeAction(
	env: Roblox.Environment,
	lib: Roblox.DatatypeLibrary,
	parent: Instance,
	code: string?,
	kind: string?,
	ctxProps: Props?,
	bindProps: Props?,
	owner: Instance?
): (Instance, Log, Instance)
	local ctx = owner or env.createInstance("InputContext", ctxProps)
	local made = env.createInstance("InputAction", { Type = lib.Enum.InputActionType:FromName(kind or "Bool") })
	local props: Props = { Parent = made }
	for k, v in bindProps or {} do
		props[k] = v
	end
	if code ~= nil then
		props.KeyCode = lib.Enum.KeyCode:FromName(code)
	end
	env.createInstance("InputBinding", props)
	made.Parent, ctx.Parent = ctx, parent
	return made, M.log(env, made, { "Pressed", "Released" }), ctx
end

function M.world(own: Own, opts: WorldOpts?)
	local o: WorldOpts = opts or {}
	local roots: { Instance } = {}
	local placed: Roblox.PlaceRuntime? = nil
	local layoutOpts: Roblox.UiLayoutOptions = if o.dynamic
		then {
			roots = constant(roots),
			viewport = function()
				local v = assert(placed).device().viewport
				return { X = v[1], Y = v[2] }
			end,
			screenArea = function(s)
				return assert(placed).screenArea(s)
			end,
		}
		else Client.layout(roots)
	local bridge = Lute.fixture.bridge(
		Lute.fixture.load(),
		{ handlerErrors = if o.raise then "raise" else nil, layout = layoutOpts }
	)
	own(bridge.close)
	local engine, env = bridge.placeEngine(), bridge.environment
	local runtime = Client.runtime(own, bridge, engine, o.name or "Measured")
	placed = runtime
	local playerGui, lib = Client.mount(roots, runtime), engine.datatypes
	if o.touch then
		M.m(env, engine.service "StudioDeviceSimulatorService", "SetDeviceAsync", "iphone_14")
	end
	local service, gui = engine.service "UserInputService", engine.service "GuiService"
	local prior = {
		gamepad = service.GamepadEnabled,
		preferred = service.PreferredInput,
		keyboard = service.KeyboardEnabled,
		mouse = service.MouseEnabled,
	}
	local function inset(): Point
		if not o.dynamic then
			return { X = 0, Y = 0 }
		end
		local v = runtime.device().guiInset
		return { X = v[1], Y = v[2] }
	end
	local input = Roblox.inputHost.simulated(env, {
		playerGui = playerGui,
		inputService = service,
		layout = assert(bridge.layout),
		inset = inset,
		library = lib,
		activationWindowSeconds = 0.5,
		read = assert(bridge.ui).styled,
		virtualController = o.controller,
	})
	own(input.close)
	local screen = env.createInstance("ScreenGui", { Parent = playerGui })
	local function step(n: number?)
		for _ = 1, n or 1 do
			runtime.step(1 / 60)
		end
	end
	local function make(class: string, props: Props?): Instance
		local p: Props = props or {}
		p.Parent = if p.Parent == nil then screen else p.Parent
		return env.createInstance(class, p)
	end
	local function center(obj: Instance): Point
		step()
		local at, sz = Values.vector(obj.AbsolutePosition), Values.vector(obj.AbsoluteSize)
		return { X = at.X + sz.X / 2, Y = at.Y + sz.Y / 2 }
	end
	local function minimum(): Point
		return Values.vector(Environment.read(M.m(env, gui, "GetInsetArea", lib.Enum.ScreenInsets.None), "Min"))
	end
	local virt: Roblox.Object? = nil
	local function getVirt(): Roblox.Object
		virt = virt or Environment.assertObject(M.m(env, service, "CreateVirtualInput"))
		return assert(virt)
	end
	local function ptr(x: number, y: number, down: boolean, btn: ("left" | "right")?)
		input.pointer { x = x, y = y, button = btn or "left", down = down }
	end
	local function key(code: string, down: boolean)
		input.key { code = code, down = down }
		step()
	end
	return {
		bridge = bridge,
		engine = engine,
		env = env,
		runtime = runtime,
		playerGui = playerGui,
		lib = lib,
		service = service,
		prior = prior,
		gui = gui,
		input = input,
		screen = screen,
		inset = inset,
		step = step,
		make = make,
		minimum = minimum,
		ptr = ptr,
		key = key,
		m = function(obj: Roblox.Object, name: string, ...: unknown): ...unknown
			return M.m(env, obj, name, ...)
		end,
		placed = function(class: string, x: number, y: number, w: number, h: number, extra: Props?): Instance
			local p: Props = extra or {}
			p.Position, p.Size = lib.UDim2.fromOffset(x, y), lib.UDim2.fromOffset(w, h)
			return make(class, p)
		end,
		action = function(code: string?, kind: string?, ctx: Props?, bind: Props?, owner: Instance?)
			return M.makeAction(env, lib, playerGui, code, kind, ctx, bind, owner)
		end,
		state = function(target: Instance): unknown
			return (M.m(env, target, "GetState"))
		end,
		mouseAt = function(obj: Instance): Point
			local at, off = center(obj), inset()
			return { X = at.X + off.X, Y = at.Y + off.Y }
		end,
		touchAt = function(obj: Instance): Point
			local at, origin = center(obj), minimum()
			return { X = at.X - origin.X, Y = at.Y - origin.Y }
		end,
		hover = function(x: number, y: number)
			M.m(env, getVirt(), "SendMousePosition", lib.Vector2.new(x, y))
			if not o.touch then
				step()
			end
		end,
		wheel = function(at: Point, amount: number)
			M.m(env, getVirt(), "SendPointerAction", lib.Vector2.new(at.X, at.Y), { Wheel = amount })
		end,
		f2 = function(x: number, y: number, down: boolean)
			input.secondFinger { x = x, y = y, down = down }
		end,
		click = function(at: Point, btn: ("left" | "right")?)
			ptr(at.X, at.Y, true, btn)
			ptr(at.X, at.Y, false, btn)
		end,
		keys = function(...: string)
			for _, spec in { ... } do
				local tail = string.sub(spec, -1)
				if tail == "+" or tail == "-" then
					key(string.sub(spec, 1, -2), tail == "+")
				else
					key(spec, true)
					key(spec, false)
				end
			end
		end,
	}
end

export type World = typeof(M.world(function() end))

function M.bareHost(own: Own, opts: BareOpts?)
	local o: BareOpts = opts or {}
	local roots: { Instance } = {}
	local bridge =
		Lute.fixture.bridge(nil, { handlerErrors = if o.raise then "raise" else nil, layout = Client.layout(roots) })
	own(bridge.close)
	local env, engine = bridge.environment, bridge.placeEngine()
	local lib = engine.datatypes
	local holder = if o.folder then env.createInstance("Folder", { Parent = engine.game }) else engine.game
	local gui = env.createEngineInstance("PlayerGui", { Parent = holder })
	own(function()
		gui:Destroy()
	end)
	table.insert(roots, gui)
	local service, selection, layout =
		engine.service "UserInputService", engine.service "GuiService", assert(bridge.layout)
	if o.resetPad then
		env.poke(service, "GamepadEnabled", false)
		env.poke(service, "PreferredInput", lib.Enum.PreferredInput.KeyboardAndMouse)
	end
	local input = Roblox.inputHost.simulated(env, {
		playerGui = gui,
		inputService = service,
		layout = layout,
		library = lib,
		activationWindowSeconds = 0.5,
		virtualController = o.controller,
		inset = constant { X = 0, Y = 0 },
		read = if o.read ~= false then assert(bridge.ui).styled else nil,
	})
	own(input.close)
	return {
		bridge = bridge,
		env = env,
		engine = engine,
		lib = lib,
		gui = gui,
		service = service,
		selection = selection,
		layout = layout,
		input = input,
		press = function(code: string, withLayout: boolean?)
			for _, down in { true, false } do
				input.key { code = code, down = down }
				env.step(1 / 60)
				if withLayout then
					layout.step()
				end
			end
		end,
	}
end

function M.runChunk(own: Own, w: World, name: string, source: string, frames: number?): unknown
	local done, result: unknown = false, nil
	local sched = w.env.scheduler
	local thread = sched.spawnTagged({ context = "client", source = name }, function()
		result = Lute.chunk.load(source, { environment = w.runtime.globals })()
		done = true
	end)
	own(function()
		sched.cancel(thread)
	end)
	for _ = 1, frames or 600 do
		if done or #sched.failures > 0 then
			break
		end
		w.runtime.step(1 / 60)
	end
	expect({ sched.failures, w.engine.diagnostics }):toEqual { {}, {} }
	return result
end

function M.ws(a: Actor): Instance
	return a.engine.service "Workspace"
end
function M.rs(a: Actor): Instance
	return a.engine.service "ReplicatedStorage"
end
function M.pair(place: Place): (MpClient, MpClient)
	return place.client "client-1", place.client "client-2"
end
function M.mk(a: Actor, class: string, name: string?, parent: Instance?): Instance
	local obj = a.engine.newInstance(class)
	if name ~= nil then
		obj.Name = name
	end
	if parent ~= nil then
		obj.Parent = parent
	end
	return obj
end
function M.cf(a: Actor, x: number, y: number?, z: number?)
	return a.engine.datatypes.CFrame.new(x, y or 0, z or 0)
end
function M.call(a: Actor, obj: Instance, method: string, ...: unknown): ...unknown
	return a.engine.environment.method(obj, method)(obj, ...)
end
function M.remote(a: Actor, name: string): Instance
	return assert(M.rs(a):FindFirstChild(name), "missing " .. name)
end
function M.rcall(a: Actor, name: string, method: string, ...: unknown): ...unknown
	local obj, args = M.remote(a, name), table.pack(...)
	return a.run(function(): ...unknown
		return M.call(a, obj, method, table.unpack(args, 1, args.n))
	end)
end
function M.printed(place: Place, actor: string): { string }
	local out: { string } = {}
	for _, entry in place.diagnostics() do
		if entry.actor == actor and entry.kind == "print" then
			table.insert(out, entry.text)
		end
	end
	return out
end
function M.names(objects: { Instance }): { string }
	local out: { string } = {}
	for _, obj in objects do
		table.insert(out, tostring(obj.Name))
	end
	table.sort(out)
	return out
end
function M.hrp(a: Actor, name: string): Instance
	return find(find(M.ws(a), name), "HumanoidRootPart")
end
function M.partX(part: Instance): number
	return assert(tonumber((string.match(tostring(part.Position), "^[^,]+"))))
end
function M.raisesIn(a: Actor, body: () -> ()): string
	return Brief.failure(function()
		a.run(body)
	end)
end
function M.failMsg(ok: boolean, err: unknown): string
	expect(ok):toBe(false)
	return tostring(err)
end

return M
