--!strict
local CharacterFakes = require "./character-fakes"
local SimulationFakes = require "./simulation-fakes"
local Vm = require "./value"
local Types = require "./place-types"
local Environment = require "./environment"
local DataStores = require "./data-stores"
local DeviceCatalog = require "./device-catalog"
local Datatypes = require "./datatypes"
local EnumTypes = require "./datatypes/enum"
local VectorTypes = require "./datatypes/vector"
local HttpJson = require "./http-json"

type Instance = Environment.Instance
local WEAK_K = { __mode = "ks" }
local ASSET_PROPS = { "Image", "Texture", "TextureID", "MeshId", "SoundId", "AnimationId" }
local INPUT_EVENTS = { "InputBegan", "InputChanged", "InputEnded" }
local function noop() end
local function alwaysTrue(): boolean
	return true
end
local function alwaysFalse(): boolean
	return false
end
local function emptyList(): { Instance }
	return {}
end
local function emptyStr(): string
	return ""
end
local function castFalse(e1: EnumTypes.EnumFamily, e2: EnumTypes.EnumFamily?)
	return function(_s: Instance, a: unknown, b: unknown): boolean
		EnumTypes.cast(e1, a, 1)
		if e2 then
			EnumTypes.cast(e2, b, 2)
		end
		return false
	end
end

local function install<B>(
	eng: Types.Engine,
	rt: Types.ServiceRuntime,
	opts: Types.Options<B>,
	ctx: () -> string,
	seat: Types.Seat?
)
	local env, host = eng.environment, opts.host
	local sched, Enum = env.scheduler, eng.datatypes.Enum
	local caGui: Instance?, caBtns: { [string]: Instance } = nil, {}
	local function addClose(fn: () -> ())
		rt.closeHandlers[#rt.closeHandlers + 1] = fn
	end
	local function onClose(c: Environment.Connection)
		addClose(function()
			c:Disconnect()
		end)
	end
	local function mk(cls: string, name: string, parent: Instance): Instance
		local o = eng.newInstance(cls)
		o.Name, o.Parent = name, parent
		return o
	end
	local function bindAction(_s: Instance, name: string, _h: unknown, touch: unknown)
		local pg = if touch == true and rt.localPlayer then rt.localPlayer:FindFirstChild "PlayerGui" else nil
		if pg == nil then
			return
		end
		if caGui == nil or caGui.Parent ~= pg then
			local gui = mk("ScreenGui", "ContextActionGui", pg)
			mk("Frame", "ContextButtonFrame", gui)
			caGui = gui
			table.clear(caBtns)
		end
		if caBtns[name] == nil then
			local b = mk("ImageButton", name, assert(assert(caGui):FindFirstChild "ContextButtonFrame"))
			mk("TextLabel", "ActionTitle", b)
			caBtns[name] = b
		end
	end
	local function getSvc(_s: Instance, name: string): unknown
		return eng.service(name)
	end
	local hStates: { [Instance]: Datatypes.EnumMember }, hDisabled: { [Instance]: { [string]: boolean } } = {}, {}
	setmetatable(hStates, WEAK_K)
	setmetatable(hDisabled, WEAK_K)
	local function hCheck(st: Datatypes.EnumMember)
		assert(
			Datatypes.typeName(st) == "EnumItem" and Datatypes.enumType(st) == "HumanoidStateType",
			"HumanoidStateType required"
		)
	end
	local function hState(o: Instance): Datatypes.EnumMember
		local p = o.Parent
		if p == nil or not p:IsA "Model" or not o:IsDescendantOf(eng.service "Workspace") then
			hStates[o] = nil
			return Enum.HumanoidStateType.None
		end
		return hStates[o] or Enum.HumanoidStateType.Running
	end

	local win = if opts.client
		then DeviceCatalog.desktop(opts.client.viewport.x, opts.client.viewport.y, opts.client.displaySize)
		else nil
	local cur: DeviceCatalog.Device?, prior: { { o: Instance, k: string, v: unknown } }? = nil, nil
	local scaleMode: unknown = Enum.DeviceSimulatorScalingMode.ScaleToPhysicalSize
	local function dev(api: string): DeviceCatalog.Device
		if cur == nil then
			error("unsupported_method: " .. api .. " needs a client device", 0)
		end
		return cur
	end
	local function rectOf(v: DeviceCatalog.Area): unknown
		return eng.datatypes.Rect.new(v[1], v[2], v[3], v[4])
	end
	local function applyDev(e: DeviceCatalog.Device, save: { { o: Instance, k: string, v: unknown } }?)
		local gui, inp, cam =
			eng.service "GuiService",
			eng.service "UserInputService",
			eng.service("Workspace"):FindFirstChildOfClass "Camera"
		local function set(o: Instance, k: string, v: unknown)
			if save then
				local old = env.propertyOf(o, k)
				save[#save + 1] = { o = o, k = k, v = if old ~= nil then old else v }
			else
				env.poke(o, k, v)
			end
		end
		set(gui, "ViewportDisplaySize", Enum.DisplaySize[e.displaySize])
		set(inp, "PreferredInput", Enum.PreferredInput[e.preferredInput])
		set(inp, "TouchEnabled", e.touch)
		set(inp, "KeyboardEnabled", e.keyboard)
		set(inp, "MouseEnabled", e.mouse)
		set(inp, "GamepadEnabled", e.gamepad)
		set(gui, "TopbarInset", rectOf(e.topbar))
		if cam then
			set(cam, "ViewportSize", eng.datatypes.Vector2.new(e.viewport[1], e.viewport[2]))
		end
	end
	local function simulate(e: DeviceCatalog.Device)
		if win == nil and prior == nil then
			local cam = eng.service("Workspace"):FindFirstChildOfClass "Camera"
			local sz = if cam then env.propertyOf(cam, "ViewportSize") else nil
			local w, h = e.viewport[1], e.viewport[2]
			if sz ~= nil then
				local v = VectorTypes.expect2(sz, 1)
				w, h = v.X, v.Y
			end
			prior = {}
			applyDev(DeviceCatalog.desktop(w, h), prior)
		end
		cur = e
		applyDev(e)
	end
	local function stop()
		cur = win
		if win then
			applyDev(win)
		elseif prior then
			for _, f in prior do
				env.poke(f.o, f.k, f.v)
			end
			prior = nil
		end
	end
	stop()
	local function safeArea(a: DeviceCatalog.Device, m: unknown): DeviceCatalog.Area
		local ins = Enum.ScreenInsets
		return if m == ins.None
			then a.none
			elseif m == ins.DeviceSafeInsets then a.device
			elseif m == ins.TopbarSafeInsets then {
				a.topbar[1],
				a.topbar[2] - a.guiInset[2],
				a.topbar[3],
				a.topbar[4] - a.guiInset[2],
			}
			else a.coreUI
	end
	local function enumFrom(fam: EnumTypes.EnumFamily, label: string, val: unknown): (string, EnumTypes.EnumItem)
		local name = string.match(tostring(val), "([^%.]+)$")
		local item = if name then fam:FromName(name) else nil
		if name == nil or item == nil then
			error("Unable to cast string to " .. label, 0)
		end
		return name, item
	end

	local lastInput: unknown, gamepads = Enum.UserInputType.None, Enum.UserInputType
	local function deferFire(o: Instance, ev: string, withPlr: boolean, ...: unknown)
		local sig, args = env.event(o, ev), table.pack(...)
		sched.defer(function()
			if withPlr then
				sig:Fire(rt.localPlayer, table.unpack(args, 1, args.n))
			else
				sig:Fire(table.unpack(args, 1, args.n))
			end
		end)
	end
	local function invoker(cls: string, prop: string, withPlr: boolean, skip: boolean)
		return function(o: Instance, ...: unknown): ...unknown
			local cb = Vm.value(env.propertyOf(o, prop))
			if type(cb) ~= "function" then
				error(("Attempt to call a %s %s with no %s"):format(cls, o:GetFullName(), prop), 2)
			end
			if withPlr then
				return cb(rt.localPlayer, ...)
			elseif skip then
				return cb(select(2, ...))
			end
			return cb(...)
		end
	end
	local announces = opts.methodDoubles == nil or table.find(opts.methodDoubles, "CollectionService") ~= nil
	local announced: { [Instance]: boolean } = {}
	setmetatable(announced, WEAK_K)
	local function fireTag(o: Instance, tag: string, on: boolean)
		local sig = (if on then rt.tagAdded else rt.tagRemoved)[tag]
		if sig then
			sig:Fire(o)
		end
	end
	if announces then
		announced[eng.game] = true
		for _, o in eng.game:GetDescendants() do
			announced[o] = true
		end
		local function notify(o: Instance, on: boolean)
			announced[o] = if on then true else nil
			for _, tag in env.tagsOf(o) do
				fireTag(o, tag, on)
			end
		end
		local c1 = eng.game.DescendantAdded:Connect(function(o)
			notify(o, true)
		end)
		local c2 = env.connectFirst(eng.game.DescendantRemoving, function(v: unknown)
			notify(env.assertInstance(v), false)
		end)
		local c3 = env.tagChanged:Connect(function(o, tag, on)
			if announced[o] then
				fireTag(o, tag, on)
			end
		end)
		addClose(function()
			c1:Disconnect()
			c2:Disconnect()
			c3:Disconnect()
			for _, m in { rt.tagAdded, rt.tagRemoved } do
				for _, s in m do
					s:DisconnectAll()
				end
				table.clear(m)
			end
			table.clear(announced)
		end)
	end
	local function tagSignal(map: { [string]: Environment.Signal })
		return function(_s: Instance, tag: string): unknown
			local s = map[tag] or env.newSignal()
			map[tag] = s
			return s
		end
	end
	local function tagOp(on: boolean)
		return function(_s: Instance, o: Instance, tag: string)
			env.setTag(o, tag, on)
		end
	end
	local function isCtx(want: string)
		return function(): boolean
			return ctx() == want
		end
	end
	local coreGui: { [string]: boolean }, hashMaps: { [string]: Instance } = {}, {}
	local function coreName(k: unknown): string
		local s = tostring(k)
		return s:match "^Enum%.CoreGuiType%.(.+)$" or s
	end
	local remoteEvent: { [string]: unknown } = {
		FireServer = function(o: Instance, ...: unknown)
			deferFire(o, "OnServerEvent", true, ...)
		end,
		FireClient = function(o: Instance, _p: unknown, ...: unknown)
			deferFire(o, "OnClientEvent", false, ...)
		end,
		FireAllClients = function(o: Instance, ...: unknown)
			deferFire(o, "OnClientEvent", false, ...)
		end,
	}
	local overrides: { [string]: { [string]: unknown } } = {
		ContextActionService = {
			BindAction = bindAction,
			BindActionAtPriority = bindAction,
			UnbindAction = function(_s: Instance, name: string)
				local b = caBtns[name]
				if b then
					caBtns[name] = nil
					b:Destroy()
				end
			end,
			GetButton = function(_s: Instance, name: string): unknown
				return caBtns[name]
			end,
			SetTitle = function(_s: Instance, name: string, title: string)
				local l = if caBtns[name] then caBtns[name]:FindFirstChild "ActionTitle" else nil
				if l then
					l.Text = title
				end
			end,
			SetPosition = function(_s: Instance, name: string, pos: unknown)
				if caBtns[name] then
					caBtns[name].Position = pos
				end
			end,
			SetImage = noop,
		},
		DataModel = {
			GetService = getSvc,
			FindService = getSvc,
			BindToClose = function(_s: Instance, cb: () -> ())
				addClose(cb)
			end,
			IsLoaded = alwaysTrue,
			GetFullName = emptyStr,
		},
		ReplicatedFirst = { RemoveDefaultLoadingScreen = noop },
		Humanoid = {
			ReplaceBodyPartR15 = function(h: Instance, bp: unknown, rep: Instance): boolean
				return CharacterFakes.replace(eng, h, bp, rep)
			end,
			GetState = hState,
			GetStateEnabled = function(o: Instance, st: Datatypes.EnumMember): boolean
				hCheck(st)
				return hDisabled[o] == nil or hDisabled[o][st.Name] ~= true
			end,
			SetStateEnabled = function(o: Instance, st: Datatypes.EnumMember, on: boolean)
				hCheck(st)
				assert(type(on) == "boolean", "state enabled flag must be boolean")
				if st.Name ~= "None" then
					local d = hDisabled[o] or {}
					hDisabled[o], d[st.Name] = d, not on
					env.fire(o, "StateEnabledChanged", st, on)
				end
			end,
			ChangeState = function(o: Instance, st: Datatypes.EnumMember)
				hCheck(st)
				if hState(o) == Enum.HumanoidStateType.None then
					return
				end
				sched.defer(function()
					local prev = hState(o)
					if prev ~= Enum.HumanoidStateType.None and prev ~= st then
						hStates[o] = st
						env.fire(o, "StateChanged", prev, st)
					end
				end)
			end,
		},
		RunService = {
			BindToSimulation = SimulationFakes.create(eng),
			IsServer = isCtx "server",
			IsClient = isCtx "client",
			IsStudio = alwaysFalse,
			IsRunning = alwaysTrue,
			IsRunMode = alwaysTrue,
			IsEdit = alwaysFalse,
			BindToRenderStep = function(_s: Instance, name: string, prio: number, cb: (number) -> ())
				rt.renderSteps[name], rt.renderBindings[name] = cb, { priority = prio, context = sched.context() }
			end,
			UnbindFromRenderStep = function(_s: Instance, name: string)
				rt.renderSteps[name], rt.renderBindings[name] = nil, nil
			end,
		},
		Workspace = { GetServerTimeNow = sched.clock },
		UserInputService = {
			GetLastInputType = function(): unknown
				return lastInput
			end,
			GetKeysPressed = emptyList,
			GetMouseButtonsPressed = emptyList,
			IsKeyDown = castFalse(Enum.KeyCode),
			IsMouseButtonPressed = castFalse(gamepads),
			IsGamepadButtonDown = castFalse(gamepads, Enum.KeyCode),
			GamepadSupports = castFalse(gamepads, Enum.KeyCode),
			IsNavigationGamepad = function(_s: Instance, k: unknown): boolean
				return string.match(EnumTypes.cast(gamepads, k, 1).Name, "^Gamepad[1-8]$") ~= nil
			end,
			GetNavigationGamepads = function(): { unknown }
				local all: { unknown } = {}
				for i = 1, 8 do
					all[i] = gamepads:FromName("Gamepad" .. i)
				end
				return all
			end,
			GetConnectedGamepads = function(): { unknown }
				return if dev("UserInputService.GetConnectedGamepads").gamepad then { gamepads.Gamepad1 } else {}
			end,
			GetGamepadConnected = function(_s: Instance, gp: unknown): boolean
				return EnumTypes.cast(gamepads, gp, 1) == gamepads.Gamepad1
					and dev("UserInputService.GetGamepadConnected").gamepad
			end,
		},
		GuiService = {
			IsTenFootInterface = function(): boolean
				return dev("GuiService.IsTenFootInterface").tenFoot
			end,
			GetGuiInset = function(): (unknown, unknown)
				local i = dev("GuiService.GetGuiInset").guiInset
				return eng.datatypes.Vector2.new(i[1], i[2]), eng.datatypes.Vector2.new(i[3], i[4])
			end,
			GetInsetArea = function(_s: Instance, ins: Datatypes.EnumMember): unknown
				return rectOf(safeArea(dev "GuiService.GetInsetArea", ins))
			end,
		},
		StudioDeviceSimulatorService = {
			SetDeviceAsync = function(_s: Instance, id: string)
				if id == "default" then
					stop()
				else
					simulate(DeviceCatalog.device(id))
				end
			end,
			SetOrientationAsync = function(_s: Instance, o: unknown)
				local name = enumFrom(Enum.ScreenOrientation, "ScreenOrientation", o)
				simulate(DeviceCatalog.oriented(dev "StudioDeviceSimulatorService.SetOrientationAsync", name))
			end,
			GetDeviceAsync = function(): string
				return if cur == nil or cur == win then "default" else cur.id
			end,
			GetOrientationAsync = function(): unknown
				return Enum.ScreenOrientation:FromName(
					dev("StudioDeviceSimulatorService.GetOrientationAsync").orientation or "LandscapeLeft"
				)
			end,
			SetResolutionAsync = function(_s: Instance, w: number, h: number)
				simulate(DeviceCatalog.resized(dev "StudioDeviceSimulatorService.SetResolutionAsync", w, h))
			end,
			SetScalingModeAsync = function(_s: Instance, m: unknown)
				dev "StudioDeviceSimulatorService.SetScalingModeAsync"
				local _, item = enumFrom(Enum.DeviceSimulatorScalingMode, "DeviceSimulatorScalingMode", m)
				scaleMode = item
			end,
			GetScalingModeAsync = function(): unknown
				dev "StudioDeviceSimulatorService.GetScalingModeAsync"
				return scaleMode
			end,
			StopSimulationAsync = stop,
		},
		Player = {
			LoadCharacterAsync = function(p: Instance)
				CharacterFakes.load(eng, p)
			end,
		},
		RemoteEvent = remoteEvent,
		UnreliableRemoteEvent = remoteEvent,
		RemoteFunction = {
			InvokeServer = invoker("RemoteFunction", "OnServerInvoke", true, false),
			InvokeClient = invoker("RemoteFunction", "OnClientInvoke", false, true),
		},
		BindableEvent = {
			Fire = function(o: Instance, ...: unknown)
				env.event(o, "Event"):Fire(...)
			end,
		},
		BindableFunction = { Invoke = invoker("BindableFunction", "OnInvoke", false, false) },
		HttpService = {
			GenerateGUID = function(_s: Instance, braces: boolean?): string
				rt.guidCount += 1
				local body = ("%08x-%04x-4000-8000-%012x"):format(
					rt.guidCount,
					if seat then seat.ordinal else 0,
					rt.guidCount
				)
				return if braces == false then body else "{" .. body .. "}"
			end,
			JSONEncode = function(_s: Instance, v: Vm.Value): string
				return HttpJson.encode(v, host.encodeJson, eng.typeName)
			end,
			JSONDecode = function(_s: Instance, text: string): unknown
				return host.decodeJson(text)
			end,
		},
		CollectionService = {
			AddTag = tagOp(true),
			RemoveTag = tagOp(false),
			HasTag = function(_s: Instance, o: Instance, tag: string): boolean
				return env.hasTag(o, tag)
			end,
			GetTagged = function(_s: Instance, tag: string): { Instance }
				local out: { Instance } = {}
				if (announced[eng.game] or not announces) and env.hasTag(eng.game, tag) then
					out[1] = eng.game
				end
				for _, o in eng.game:GetDescendants() do
					if (announced[o] or not announces) and env.hasTag(o, tag) then
						out[#out + 1] = o
					end
				end
				return out
			end,
			GetInstanceAddedSignal = tagSignal(rt.tagAdded),
			GetInstanceRemovedSignal = tagSignal(rt.tagRemoved),
		},
		Debris = {
			AddItem = function(_s: Instance, o: Instance, life: number?)
				sched.delay(life or 10, function()
					o:Destroy()
				end)
			end,
		},
		ParticleEmitter = {
			Emit = function(_o: Instance, req: unknown)
				local n = if req == nil then 16 else req
				assert(
					type(n) == "number" and n >= 0 and n < math.huge and n % 1 == 0,
					"particle count must be a finite nonnegative integer"
				)
				eng.record("effect", "ParticleEmitter.Emit count=" .. tostring(n), eng.currentSource())
			end,
			Clear = function()
				eng.record("effect", "ParticleEmitter.Clear", eng.currentSource())
			end,
		},
		ContentProvider = {
			PreloadAsync = function(
				_s: Instance,
				list: { Instance | string },
				cb: ((string, Datatypes.EnumMember) -> ())?
			)
				local ok = Enum.AssetFetchStatus.Success
				local function hit(c: string)
					if cb and c ~= "" then
						cb(c, ok)
					end
				end
				local function scan(o: Instance)
					for _, p in ASSET_PROPS do
						local v = env.propertyOf(o, p)
						if type(v) == "string" then
							hit(v)
						end
					end
					local face = env.propertyOf(o, "FontFace")
					if eng.datatypes.typeName(face) == "Font" then
						local fam = Environment.read(face, "Family")
						assert(type(fam) == "string", "font family must be a string")
						hit(fam)
					end
				end
				for _, e in list do
					if type(e) == "string" then
						hit(e)
					else
						scan(e)
						for _, o in e:GetDescendants() do
							scan(o)
						end
					end
				end
			end,
		},
		AssetService = {
			CreateMeshPartAsync = function(_s: Instance, content: unknown): unknown
				local uri = if eng.datatypes.typeName(content) == "Content"
					then Environment.read(content, "Uri")
					else content
				assert(type(uri) == "string" and uri ~= "", "mesh content must have a non-empty URI")
				local part = eng.newInstance("MeshPart", true)
				env.poke(part, "MeshId", uri)
				return part
			end,
		},
		PhysicsService = {
			RegisterCollisionGroup = noop,
			CollisionGroupSetCollidable = noop,
			IsCollisionGroupRegistered = alwaysTrue,
		},
		StarterGui = {
			SetCoreGuiEnabled = function(_s: Instance, k: unknown, on: unknown)
				assert(type(on) == "boolean", "SetCoreGuiEnabled requires a boolean")
				local name = coreName(k)
				if name == "All" then
					table.clear(coreGui)
				end
				coreGui[name] = on
			end,
			GetCoreGuiEnabled = function(_s: Instance, k: unknown): boolean
				local name = coreName(k)
				if name == "All" then
					for _, on in coreGui do
						if not on then
							return false
						end
					end
					return true
				end
				local on = coreGui[name]
				return (if on == nil then coreGui.All else on) ~= false
			end,
			SetCore = noop,
			GetCore = noop,
		},
		MemoryStoreService = {
			GetHashMap = function(s: Instance, v: unknown): Instance
				local gid = eng.game.GameId
				assert(type(gid) == "number" and gid > 0, "You must publish this place to use MemoryStoreService.")
				local name = if type(v) == "number" then tostring(v) else v
				assert(type(name) == "string", "MemoryStoreService.GetHashMap requires a string name")
				local m = hashMaps[name]
				if m == nil then
					m = eng.newInstance("MemoryStoreHashMap", true)
					m.Name, m.Parent, hashMaps[name] = "Instance", s, m
				end
				return m
			end,
		},
		DataStoreService = DataStores.create(
			eng,
			if seat
				then seat.refuse
				else function(msg: string): never
					eng.record("error", msg, eng.currentSource())
					error(msg, 0)
				end
		),
	}
	if seat then
		for cls, methods in seat.methods do
			local curM = overrides[cls]
			if curM == nil then
				overrides[cls] = methods
			else
				for n, m in methods do
					curM[n] = m
				end
			end
		end
	end
	if opts.methodDoubles then
		for cls in overrides do
			if not table.find(opts.methodDoubles, cls) then
				overrides[cls] = nil
			end
		end
	end
	local installMethods, closeMethods = env.scopeMethods(overrides)
	addClose(closeMethods)
	local function attach(o: Environment.Object)
		installMethods(o)
		if overrides.UserInputService and o.ClassName == "UserInputService" then
			local svc = Environment.assertInstance(o)
			for _, ev in INPUT_EVENTS do
				onClose(env.connectFirst(env.event(svc, ev), function(inp: unknown)
					assert(eng.isInstance(inp), "input event requires an InputObject")
					local t = env.propertyOf(Environment.assertInstance(inp), "UserInputType")
					if t ~= lastInput then
						lastInput = t
						env.fire(svc, "LastInputTypeChanged", t)
					end
				end))
			end
		end
	end
	attach(eng.game)
	for _, o in eng.game:GetDescendants() do
		attach(o)
	end
	onClose(env.onCreate(attach))
	return function(): DeviceCatalog.Device
		return dev "the simulated device"
	end, function(screen: Instance): { x: number, y: number, width: number, height: number }
		local v = safeArea(dev "ScreenGui layout", env.propertyOf(screen, "ScreenInsets"))
		return { x = v[1], y = v[2], width = v[3] - v[1], height = v[4] - v[2] }
	end
end

return install
