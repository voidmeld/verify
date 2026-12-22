--!strict
local CharacterFakes = require "./character-fakes"
local SimulationFakes = require "./simulation-fakes"
local Vm = require "./value"

local Types = require "./place-types"
local Environment = require "./environment"
local DeviceCatalog = require "./device-catalog"
local Datatypes = require "./datatypes"
local EnumTypes = require "./datatypes/enum"
local VectorTypes = require "./datatypes/vector"
local HttpJson = require "./http-json"
type Instance = Environment.Instance

local function install<B>(
	engine: Types.Engine,
	runtime: Types.ServiceRuntime,
	options: Types.Options<B>,
	context: () -> string,
	seat: Types.Seat?
)
	local environment = engine.environment
	local scheduler = environment.scheduler
	local host = options.host
	local contextActionGui: Instance? = nil
	local contextActionButtons: { [string]: Instance } = {}

	local function contextActionButton(name: string): Instance?
		local player = runtime.localPlayer
		local playerGui = if player ~= nil then player:FindFirstChild "PlayerGui" else nil
		if playerGui == nil then
			return nil
		end
		if contextActionGui == nil or contextActionGui.Parent ~= playerGui then
			local gui = engine.newInstance "ScreenGui"
			gui.Name = "ContextActionGui"
			gui.Parent = playerGui
			local frame = engine.newInstance "Frame"
			frame.Name = "ContextButtonFrame"
			frame.Parent = gui
			contextActionGui = gui
			table.clear(contextActionButtons)
		end
		local existing = contextActionButtons[name]
		if existing ~= nil then
			return existing
		end
		local button = engine.newInstance "ImageButton"
		button.Name = name
		button.Parent = assert(contextActionGui):FindFirstChild "ContextButtonFrame"
		local title = engine.newInstance "TextLabel"
		title.Name = "ActionTitle"
		title.Parent = button
		contextActionButtons[name] = button
		return button
	end

	local deviceResult: () -> DeviceCatalog.Device
	local areaResult: (Instance) -> { x: number, y: number, width: number, height: number }
	do
		local function bindAction(_service: Instance, name: string, _handler: unknown, createTouchButton: unknown)
			if createTouchButton == true then
				contextActionButton(name)
			end
		end
		local overrides: { [string]: { [string]: unknown } } = {}
		overrides.ContextActionService = {
			BindAction = bindAction,
			BindActionAtPriority = bindAction,
			UnbindAction = function(_service: Instance, name: string)
				local button = contextActionButtons[name]
				if button ~= nil then
					contextActionButtons[name] = nil
					button:Destroy()
				end
			end,
			GetButton = function(_service: Instance, name: string): unknown
				return contextActionButtons[name]
			end,
			SetTitle = function(_service: Instance, name: string, title: string)
				local button = contextActionButtons[name]
				local label = if button ~= nil then button:FindFirstChild "ActionTitle" else nil
				if label ~= nil then
					label.Text = title
				end
			end,
			SetPosition = function(_service: Instance, name: string, position: unknown)
				local button = contextActionButtons[name]
				if button ~= nil then
					button.Position = position
				end
			end,
			SetImage = function() end,
		}
		overrides.DataModel = {
			GetService = function(_self: Instance, name: string): unknown
				return engine.service(name)
			end,
			FindService = function(_self: Instance, name: string): unknown
				return engine.service(name)
			end,
			BindToClose = function(_self: Instance, callback: () -> ())
				runtime.closeHandlers[#runtime.closeHandlers + 1] = callback
			end,
			IsLoaded = function(): boolean
				return true
			end,
			GetFullName = function(): string
				return ""
			end,
		}
		overrides.ReplicatedFirst = {
			RemoveDefaultLoadingScreen = function() end,
		}
		local humanoidStates: { [Instance]: Datatypes.EnumMember } = {}
		setmetatable(humanoidStates, { __mode = "ks" })
		local disabledStates: { [Instance]: { [string]: boolean } } = {}
		setmetatable(disabledStates, { __mode = "ks" })
		local function validateHumanoidState(state: Datatypes.EnumMember)
			assert(
				Datatypes.typeName(state) == "EnumItem" and Datatypes.enumType(state) == "HumanoidStateType",
				"HumanoidStateType required"
			)
		end
		local function humanoidState(object: Instance): Datatypes.EnumMember
			local parent = object.Parent
			if parent == nil or not parent:IsA "Model" or not object:IsDescendantOf(engine.service "Workspace") then
				humanoidStates[object] = nil
				return engine.datatypes.Enum.HumanoidStateType.None
			end
			return humanoidStates[object] or engine.datatypes.Enum.HumanoidStateType.Running
		end
		overrides.Humanoid = {
			ReplaceBodyPartR15 = function(humanoid: Instance, bodyPart: unknown, replacement: Instance): boolean
				return CharacterFakes.replace(engine, humanoid, bodyPart, replacement)
			end,
			GetState = humanoidState,
			GetStateEnabled = function(object: Instance, state: Datatypes.EnumMember): boolean
				validateHumanoidState(state)
				local disabled = disabledStates[object]
				return disabled == nil or disabled[state.Name] ~= true
			end,
			SetStateEnabled = function(object: Instance, state: Datatypes.EnumMember, enabled: boolean)
				validateHumanoidState(state)
				assert(type(enabled) == "boolean", "state enabled flag must be boolean")
				if state.Name == "None" then
					return
				end
				local disabled = disabledStates[object] or {}
				disabledStates[object] = disabled
				disabled[state.Name] = not enabled
				environment.fire(object, "StateEnabledChanged", state, enabled)
			end,
			ChangeState = function(object: Instance, state: Datatypes.EnumMember)
				validateHumanoidState(state)
				if humanoidState(object) == engine.datatypes.Enum.HumanoidStateType.None then
					return
				end
				scheduler.defer(function()
					local previous = humanoidState(object)
					if previous ~= engine.datatypes.Enum.HumanoidStateType.None and previous ~= state then
						humanoidStates[object] = state
						environment.fire(object, "StateChanged", previous, state)
					end
				end)
			end,
		}
		overrides.RunService = {
			BindToSimulation = SimulationFakes.create(engine),
			IsServer = function(): boolean
				return context() == "server"
			end,
			IsClient = function(): boolean
				return context() == "client"
			end,
			IsStudio = function(): boolean
				return false
			end,
			IsRunning = function(): boolean
				return true
			end,
			IsRunMode = function(): boolean
				return true
			end,
			IsEdit = function(): boolean
				return false
			end,
			BindToRenderStep = function(_service: Instance, name: string, priority: number, callback: (number) -> ())
				runtime.renderSteps[name] = callback
				runtime.renderBindings[name] = { priority = priority, context = scheduler.context() }
			end,
			UnbindFromRenderStep = function(_service: Instance, name: string)
				runtime.renderSteps[name] = nil
				runtime.renderBindings[name] = nil
			end,
		}
		overrides.Workspace = {
			GetServerTimeNow = function(): number
				return scheduler.clock()
			end,
		}
		local lastInput: unknown = engine.datatypes.Enum.UserInputType.None
		overrides.UserInputService = {
			GetLastInputType = function(): unknown
				return lastInput
			end,
			GetKeysPressed = function(): { Instance }
				return {}
			end,
			GetMouseButtonsPressed = function(): { Instance }
				return {}
			end,
			IsKeyDown = function(_service: Instance, code: unknown): boolean
				EnumTypes.cast(engine.datatypes.Enum.KeyCode, code, 1)
				return false
			end,
			IsMouseButtonPressed = function(_service: Instance, kind: unknown): boolean
				EnumTypes.cast(engine.datatypes.Enum.UserInputType, kind, 1)
				return false
			end,
			IsGamepadButtonDown = function(_service: Instance, kind: unknown, code: unknown): boolean
				EnumTypes.cast(engine.datatypes.Enum.UserInputType, kind, 1)
				EnumTypes.cast(engine.datatypes.Enum.KeyCode, code, 2)
				return false
			end,
			IsNavigationGamepad = function(_service: Instance, kind: unknown): boolean
				local name = EnumTypes.cast(engine.datatypes.Enum.UserInputType, kind, 1).Name
				return string.match(name, "^Gamepad[1-8]$") ~= nil
			end,
		}
		local window: DeviceCatalog.Device? = if options.client
			then DeviceCatalog.desktop(options.client.viewport.x, options.client.viewport.y, options.client.displaySize)
			else nil
		local current: DeviceCatalog.Device? = nil
		local scalingMode: unknown = engine.datatypes.Enum.DeviceSimulatorScalingMode.ScaleToPhysicalSize
		local function device(api: string): DeviceCatalog.Device
			local active = current
			if active == nil then
				error("unsupported_method: " .. api .. " needs a client device", 0)
			end
			return active
		end
		local function area(values: DeviceCatalog.Area): unknown
			return engine.datatypes.Rect.new(values[1], values[2], values[3], values[4])
		end
		type Fact = { object: Instance, key: string, value: unknown }
		local function factsOf(entry: DeviceCatalog.Device): { Fact }
			local Enum = engine.datatypes.Enum
			local gui, input = engine.service "GuiService", engine.service "UserInputService"
			local facts: { Fact } = {
				{ object = gui, key = "ViewportDisplaySize", value = Enum.DisplaySize[entry.displaySize] },
				{ object = input, key = "PreferredInput", value = Enum.PreferredInput[entry.preferredInput] },
				{ object = input, key = "TouchEnabled", value = entry.touch },
				{ object = input, key = "KeyboardEnabled", value = entry.keyboard },
				{ object = input, key = "MouseEnabled", value = entry.mouse },
				{ object = input, key = "GamepadEnabled", value = entry.gamepad },
				{ object = gui, key = "TopbarInset", value = area(entry.topbar) },
			}
			local camera = engine.service("Workspace"):FindFirstChildOfClass "Camera"
			if camera then
				table.insert(facts, {
					object = camera,
					key = "ViewportSize",
					value = engine.datatypes.Vector2.new(entry.viewport[1], entry.viewport[2]),
				})
			end
			return facts
		end
		local function publish(facts: { Fact })
			for _, fact in facts do
				environment.poke(fact.object, fact.key, fact.value)
			end
		end
		local withoutDevice: { Fact }? = nil
		local function simulate(entry: DeviceCatalog.Device)
			if window == nil and withoutDevice == nil then
				local camera = engine.service("Workspace"):FindFirstChildOfClass "Camera"
				local size = if camera then environment.propertyOf(camera, "ViewportSize") else nil
				local width, height = entry.viewport[1], entry.viewport[2]
				if size ~= nil then
					local vector = VectorTypes.expect2(size, 1)
					width, height = vector.X, vector.Y
				end
				local prior = factsOf(DeviceCatalog.desktop(width, height))
				for _, fact in prior do
					local value = environment.propertyOf(fact.object, fact.key)
					if value ~= nil then
						fact.value = value
					end
				end
				withoutDevice = prior
			end
			current = entry
			publish(factsOf(entry))
		end
		local function stop()
			current = window
			if window then
				publish(factsOf(window))
			elseif withoutDevice then
				publish(withoutDevice)
				withoutDevice = nil
			end
		end
		stop()
		deviceResult = function(): DeviceCatalog.Device
			return device "the simulated device"
		end
		local function safeArea(active: DeviceCatalog.Device, mode: unknown): DeviceCatalog.Area
			local insets = engine.datatypes.Enum.ScreenInsets
			return if mode == insets.None
				then active.none
				elseif mode == insets.DeviceSafeInsets then active.device
				elseif mode == insets.TopbarSafeInsets then {
					active.topbar[1],
					active.topbar[2] - active.guiInset[2],
					active.topbar[3],
					active.topbar[4] - active.guiInset[2],
				}
				else active.coreUI
		end
		areaResult = function(screen: Instance): { x: number, y: number, width: number, height: number }
			local values = safeArea(device "ScreenGui layout", environment.propertyOf(screen, "ScreenInsets"))
			return { x = values[1], y = values[2], width = values[3] - values[1], height = values[4] - values[2] }
		end
		local inputOverrides = overrides.UserInputService
		local gamepads = engine.datatypes.Enum.UserInputType
		inputOverrides.GetNavigationGamepads = function(): { unknown }
			local all: { unknown } = {}
			for index = 1, 8 do
				table.insert(all, gamepads:FromName("Gamepad" .. index))
			end
			return all
		end
		inputOverrides.GetConnectedGamepads = function(): { unknown }
			return if device("UserInputService.GetConnectedGamepads").gamepad then { gamepads.Gamepad1 } else {}
		end
		inputOverrides.GetGamepadConnected = function(_service: Instance, gamepad: unknown): boolean
			local kind = EnumTypes.cast(gamepads, gamepad, 1)
			return kind == gamepads.Gamepad1 and device("UserInputService.GetGamepadConnected").gamepad
		end
		inputOverrides.GamepadSupports = function(_service: Instance, gamepad: unknown, code: unknown): boolean
			EnumTypes.cast(gamepads, gamepad, 1)
			EnumTypes.cast(engine.datatypes.Enum.KeyCode, code, 2)
			return false
		end
		overrides.GuiService = {
			IsTenFootInterface = function(): boolean
				return device("GuiService.IsTenFootInterface").tenFoot
			end,
			GetGuiInset = function(): (unknown, unknown)
				local inset = device("GuiService.GetGuiInset").guiInset
				return engine.datatypes.Vector2.new(inset[1], inset[2]),
					engine.datatypes.Vector2.new(inset[3], inset[4])
			end,
			GetInsetArea = function(_service: Instance, screenInsets: Datatypes.EnumMember): unknown
				return area(safeArea(device "GuiService.GetInsetArea", screenInsets))
			end,
		}
		overrides.StudioDeviceSimulatorService = {
			SetDeviceAsync = function(_service: Instance, id: string)
				if id == "default" then
					stop()
				else
					simulate(DeviceCatalog.device(id))
				end
			end,
			SetOrientationAsync = function(_service: Instance, orientation: unknown)
				local name = string.match(tostring(orientation), "([^%.]+)$")
				if name == nil or engine.datatypes.Enum.ScreenOrientation:FromName(name) == nil then
					error("Unable to cast string to ScreenOrientation", 0)
				end
				simulate(DeviceCatalog.oriented(device "StudioDeviceSimulatorService.SetOrientationAsync", name))
			end,
			GetDeviceAsync = function(): string
				return if current == nil or current == window then "default" else current.id
			end,
			GetOrientationAsync = function(): unknown
				local orientation = device("StudioDeviceSimulatorService.GetOrientationAsync").orientation
				return engine.datatypes.Enum.ScreenOrientation:FromName(orientation or "LandscapeLeft")
			end,
			SetResolutionAsync = function(_service: Instance, width: number, height: number)
				simulate(DeviceCatalog.resized(device "StudioDeviceSimulatorService.SetResolutionAsync", width, height))
			end,
			SetScalingModeAsync = function(_service: Instance, mode: unknown)
				device "StudioDeviceSimulatorService.SetScalingModeAsync"
				local name = string.match(tostring(mode), "([^%.]+)$")
				local item = if name == nil
					then nil
					else engine.datatypes.Enum.DeviceSimulatorScalingMode:FromName(name)
				if item == nil then
					error("Unable to cast string to DeviceSimulatorScalingMode", 0)
				end
				scalingMode = item
			end,
			GetScalingModeAsync = function(): unknown
				device "StudioDeviceSimulatorService.GetScalingModeAsync"
				return scalingMode
			end,
			StopSimulationAsync = stop,
		}
		overrides.Player = {
			LoadCharacterAsync = function(player: Instance)
				CharacterFakes.load(engine, player)
			end,
		}
		local function signalOn(object: Instance, name: string): Environment.Signal
			return environment.event(object, name)
		end
		local function callbackOf(object: Instance, name: string): Vm.Value
			return Vm.value(environment.propertyOf(object, name))
		end
		overrides.RemoteEvent = {
			FireServer = function(object: Instance, ...: unknown)
				local signal = signalOn(object, "OnServerEvent")
				local arguments = table.pack(...)
				environment.scheduler.defer(function()
					signal:Fire(runtime.localPlayer, table.unpack(arguments, 1, arguments.n))
				end)
			end,
			FireClient = function(object: Instance, _player: unknown, ...: unknown)
				local signal = signalOn(object, "OnClientEvent")
				local arguments = table.pack(...)
				environment.scheduler.defer(function()
					signal:Fire(table.unpack(arguments, 1, arguments.n))
				end)
			end,
			FireAllClients = function(object: Instance, ...: unknown)
				local signal = signalOn(object, "OnClientEvent")
				local arguments = table.pack(...)
				environment.scheduler.defer(function()
					signal:Fire(table.unpack(arguments, 1, arguments.n))
				end)
			end,
		}
		overrides.UnreliableRemoteEvent = overrides.RemoteEvent
		overrides.RemoteFunction = {
			InvokeServer = function(object: Instance, ...: unknown): ...unknown
				local callback = callbackOf(object, "OnServerInvoke")
				if type(callback) ~= "function" then
					error(
						("Attempt to call a RemoteFunction %s with no OnServerInvoke"):format(object:GetFullName()),
						2
					)
				end
				return callback(runtime.localPlayer, ...)
			end,
			InvokeClient = function(object: Instance, _player: unknown, ...: unknown): ...unknown
				local callback = callbackOf(object, "OnClientInvoke")
				if type(callback) ~= "function" then
					error(
						("Attempt to call a RemoteFunction %s with no OnClientInvoke"):format(object:GetFullName()),
						2
					)
				end
				return callback(...)
			end,
		}
		overrides.BindableEvent = {
			Fire = function(object: Instance, ...: unknown)
				signalOn(object, "Event"):Fire(...)
			end,
		}
		overrides.BindableFunction = {
			Invoke = function(object: Instance, ...: unknown): ...unknown
				local callback = callbackOf(object, "OnInvoke")
				if type(callback) ~= "function" then
					error(("Attempt to call a BindableFunction %s with no OnInvoke"):format(object:GetFullName()), 2)
				end
				return callback(...)
			end,
		}
		overrides.HttpService = {
			GenerateGUID = function(_service: Instance, wrapInCurlyBraces: boolean?): string
				runtime.guidCount += 1
				local body = ("%08x-%04x-4000-8000-%012x"):format(
					runtime.guidCount,
					if seat then seat.ordinal else 0,
					runtime.guidCount
				)
				if wrapInCurlyBraces == false then
					return body
				end
				return "{" .. body .. "}"
			end,
			JSONEncode = function(_service: Instance, value: Vm.Value): string
				return HttpJson.encode(value, host.encodeJson, engine.typeName)
			end,
			JSONDecode = function(_service: Instance, text: string): unknown
				return host.decodeJson(text)
			end,
		}
		local announces = options.methodDoubles == nil or table.find(options.methodDoubles, "CollectionService") ~= nil
		local announced: { [Instance]: boolean } = {}
		do
			local weak = announced
			setmetatable(weak, { __mode = "ks" })
		end
		local function tagged(tag: string): { Instance }
			local out: { Instance } = {}
			local candidates = engine.game:GetDescendants()
			table.insert(candidates, 1, engine.game)
			for _, object in candidates do
				if (announced[object] or not announces) and environment.hasTag(object, tag) then
					table.insert(out, object)
				end
			end
			return out
		end
		if announces then
			announced[engine.game] = true
			for _, object in engine.game:GetDescendants() do
				announced[object] = true
			end
			local function notify(object: Instance, present: boolean)
				for _, tag in environment.tagsOf(object) do
					local signals: { [string]: Environment.Signal } = if present
						then runtime.tagAdded
						else runtime.tagRemoved
					local signal = signals[tag]
					if signal then
						signal:Fire(object)
					end
				end
			end
			local added = engine.game.DescendantAdded:Connect(function(object)
				announced[object] = true
				notify(object, true)
			end)
			local removed = environment.connectFirst(engine.game.DescendantRemoving, function(value: unknown)
				local object = environment.assertInstance(value)
				announced[object] = nil
				notify(object, false)
			end)
			local tags = environment.tagChanged:Connect(function(object, tag, present)
				if announced[object] then
					local signals: { [string]: Environment.Signal } = if present
						then runtime.tagAdded
						else runtime.tagRemoved
					local signal = signals[tag]
					if signal then
						signal:Fire(object)
					end
				end
			end)
			table.insert(runtime.closeHandlers, function()
				added:Disconnect()
				removed:Disconnect()
				tags:Disconnect()
				for _, map in { runtime.tagAdded, runtime.tagRemoved } do
					for _, signal in map do
						signal:DisconnectAll()
					end
					table.clear(map)
				end
				table.clear(announced)
			end)
		end
		overrides.CollectionService = {
			AddTag = function(_service: Instance, object: Instance, tag: string)
				environment.setTag(object, tag, true)
			end,
			RemoveTag = function(_service: Instance, object: Instance, tag: string)
				environment.setTag(object, tag, false)
			end,
			HasTag = function(_service: Instance, object: Instance, tag: string): boolean
				return environment.hasTag(object, tag)
			end,
			GetTagged = function(_service: Instance, tag: string): { Instance }
				return tagged(tag)
			end,
			GetInstanceAddedSignal = function(_service: Instance, tag: string): unknown
				local existing = runtime.tagAdded[tag]
				if existing == nil then
					existing = environment.newSignal()
					runtime.tagAdded[tag] = existing
				end
				return existing
			end,
			GetInstanceRemovedSignal = function(_service: Instance, tag: string): unknown
				local existing = runtime.tagRemoved[tag]
				if existing == nil then
					existing = environment.newSignal()
					runtime.tagRemoved[tag] = existing
				end
				return existing
			end,
		}
		overrides.Debris = {
			AddItem = function(_service: Instance, object: Instance, lifetime: number?)
				scheduler.delay(lifetime or 10, function()
					object:Destroy()
				end)
			end,
		}
		overrides.ParticleEmitter = {
			Emit = function(_object: Instance, requested: unknown)
				local count = if requested == nil then 16 else requested
				assert(
					type(count) == "number" and count >= 0 and count < math.huge and count % 1 == 0,
					"particle count must be a finite nonnegative integer"
				)
				engine.record("effect", "ParticleEmitter.Emit count=" .. tostring(count), engine.currentSource())
			end,
			Clear = function(_object: Instance)
				engine.record("effect", "ParticleEmitter.Clear", engine.currentSource())
			end,
		}
		overrides.ContentProvider = {
			PreloadAsync = function(
				_service: Instance,
				instances: { Instance | string },
				callback: ((string, Datatypes.EnumMember) -> ())?
			)
				local success = engine.datatypes.Enum.AssetFetchStatus.Success
				local function fetched(content: string)
					if callback and content ~= "" then
						callback(content, success)
					end
				end
				for _, entry in instances do
					if type(entry) == "string" then
						fetched(entry)
						continue
					end
					local objects = entry:GetDescendants()
					table.insert(objects, 1, entry)
					for _, object in objects do
						for _, property in { "Image", "Texture", "TextureID", "MeshId", "SoundId", "AnimationId" } do
							local value = environment.propertyOf(object, property)
							if type(value) == "string" then
								fetched(value)
							end
						end
						local face = environment.propertyOf(object, "FontFace")
						if engine.datatypes.typeName(face) == "Font" then
							local family = Environment.read(face, "Family")
							assert(type(family) == "string", "font family must be a string")
							fetched(family)
						end
					end
				end
			end,
		}
		overrides.AssetService = {
			CreateMeshPartAsync = function(_service: Instance, content: unknown): unknown
				local uri = if engine.datatypes.typeName(content) == "Content"
					then Environment.read(content, "Uri")
					else content
				assert(type(uri) == "string" and uri ~= "", "mesh content must have a non-empty URI")
				local part = engine.newInstance("MeshPart", true)
				environment.poke(part, "MeshId", uri)
				return part
			end,
		}
		overrides.PhysicsService = {
			RegisterCollisionGroup = function() end,
			CollisionGroupSetCollidable = function() end,
			IsCollisionGroupRegistered = function(): boolean
				return true
			end,
		}
		local coreGui: { [string]: boolean } = {}
		local function coreGuiName(kind: unknown): string
			return tostring(kind):match "^Enum%.CoreGuiType%.(.+)$" or tostring(kind)
		end
		overrides.StarterGui = {
			SetCoreGuiEnabled = function(_service: Instance, kind: unknown, enabled: unknown)
				assert(type(enabled) == "boolean", "SetCoreGuiEnabled requires a boolean")
				local name = coreGuiName(kind)
				if name == "All" then
					table.clear(coreGui)
				end
				coreGui[name] = enabled
			end,
			GetCoreGuiEnabled = function(_service: Instance, kind: unknown): boolean
				local name = coreGuiName(kind)
				if name == "All" then
					for _, enabled in coreGui do
						if not enabled then
							return false
						end
					end
					return true
				end
				local enabled = coreGui[name]
				if enabled == nil then
					enabled = coreGui.All
				end
				return enabled ~= false
			end,
			SetCore = function() end,
			GetCore = function(): unknown
				return nil
			end,
		}
		local hashMaps: { [string]: Instance } = {}
		overrides.MemoryStoreService = {
			GetHashMap = function(service: Instance, value: unknown): Instance
				local gameId = engine.game.GameId
				assert(
					type(gameId) == "number" and gameId > 0,
					"You must publish this place to use MemoryStoreService."
				)
				local name = if type(value) == "number" then tostring(value) else value
				assert(type(name) == "string", "MemoryStoreService.GetHashMap requires a string name")
				local map = hashMaps[name]
				if map == nil then
					map = engine.newInstance("MemoryStoreHashMap", true)
					map.Name = "Instance"
					map.Parent = service
					hashMaps[name] = map
				end
				return map
			end,
		}
		overrides.DataStoreService = {
			GetDataStore = function(): unknown
				return runtime.dataStore
			end,
			GetOrderedDataStore = function(): unknown
				return runtime.dataStore
			end,
			GetGlobalDataStore = function(): unknown
				return runtime.dataStore
			end,
		}
		if seat then
			for class, methods in seat.methods do
				local existing = overrides[class]
				if existing == nil then
					overrides[class] = methods
				else
					for name, method in methods do
						existing[name] = method
					end
				end
			end
		end
		if options.methodDoubles then
			for class in overrides do
				if not table.find(options.methodDoubles, class) then
					overrides[class] = nil
				end
			end
		end
		local installMethods, closeMethods = environment.scopeMethods(overrides)
		table.insert(runtime.closeHandlers, closeMethods)
		local function install(object: Environment.Object)
			installMethods(object)
			if overrides.UserInputService and object.ClassName == "UserInputService" then
				local service = Environment.assertInstance(object)
				for _, event in { "InputBegan", "InputChanged", "InputEnded" } do
					local connection = environment.connectFirst(
						environment.event(service, event),
						function(input: unknown)
							assert(engine.isInstance(input), "input event requires an InputObject")
							local inputType = environment.propertyOf(Environment.assertInstance(input), "UserInputType")
							if inputType ~= lastInput then
								lastInput = inputType
								environment.fire(service, "LastInputTypeChanged", inputType)
							end
						end
					)
					table.insert(runtime.closeHandlers, function()
						connection:Disconnect()
					end)
				end
			end
		end
		install(engine.game)
		for _, object in engine.game:GetDescendants() do
			install(object)
		end
		local created = environment.onCreate(install)
		table.insert(runtime.closeHandlers, function()
			created:Disconnect()
		end)
	end
	return deviceResult, areaResult
end

return install
