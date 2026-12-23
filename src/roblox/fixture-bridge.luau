--!strict
local Environment = require "./environment"
local Adapter = require "./environment-engine"
local InstanceHost = require "./instance-host"
local Reflection = require "./reflection"
local UiFakes = require "./ui-fakes"
local UiLayout = require "./ui-layout"
local UiProjection = require "./ui-projection"
local PlaceRuntime = require "./place-runtime"
local Datatypes = require "./datatypes"
local ContentFakes = require "./content-fakes"
local LocalizationFakes = require "./localization-fakes"
local LogFakes = require "./log-fakes"
local TextContent = require "./text-content"
local AttachmentFakes = require "./attachment-fakes"
local Scheduler = require "./scheduler"

local MAX_LINES = 10_000
local WEAK_K = { __mode = "ks" }
local TEXT_CLASSES = { "TextLabel", "TextButton", "TextBox" }
local DEPENDENTS: { [string]: { string } } = { Text = { "ContentText" } }
table.freeze(DEPENDENTS)
local SERVICE_DEFAULTS: { [string]: { [string]: unknown } } = {
	GuiService = {
		ViewportDisplaySize = Datatypes.Enum.DisplaySize.Medium,
		AutoSelectGuiEnabled = true,
		GuiNavigationEnabled = true,
		TouchControlsEnabled = true,
		MenuIsOpen = false,
		IsModalDialog = false,
		IsWindows = false,
	},
	UserInputService = { MouseIconEnabled = true, MouseDeltaSensitivity = 1, ModalEnabled = false },
	ProximityPromptService = { Enabled = true },
	ContentProvider = { RequestQueueSize = 0 },
}

export type Library = { typeName: (unknown) -> string, datatypes: Datatypes.Library }
export type Options = {
	scheduler: Scheduler.Scheduler?,
	content: ContentFakes.Options?,
	database: Reflection.Database,
	typeName: (unknown) -> string,
	enumType: ((unknown) -> string)?,
	library: Library?,
	classes: { [string]: Environment.ClassSpec }?,
	referenceClass: ((className: string, property: string) -> string?)?,
	validateProperty: ((className: string, property: string, value: unknown, operation: "set" | "poke") -> ...unknown)?,
	defaultProperty: ((className: string, property: string) -> unknown)?,
	handlerErrors: Environment.HandlerErrors?,
	computed: { [string]: Environment.Computed }?,
	undeclaredWrites: boolean?,
	undeclaredReads: ("raise" | "nil")?,
	functionDoubles: boolean?,
	ui: (UiFakes.Options | false)?,
	layout: UiLayout.Options?,
}
export type Accounting = { objects: number, connections: number, pendingFaults: number }
export type Faults = {
	inject: (operation: Environment.Operation, times: number?) -> (),
	pending: () -> number,
	clear: () -> (),
	assertConsumed: () -> (),
}
export type Tracking = {
	created: { Environment.Object },
	cloned: { { source: Environment.Instance, copy: Environment.Instance } },
	stop: () -> (),
}
export type Bridge = {
	environment: Environment.Environment,
	engine: Adapter.Engine,
	ui: UiFakes.Controller?,
	layout: UiLayout.Controller?,
	unavailable: { string },
	faults: Faults,
	hasClass: (className: string) -> boolean,
	observe: (listener: (event: Environment.Event) -> ()) -> Environment.Connection,
	track: () -> Tracking,
	record: () -> { events: { Environment.Event }, stop: () -> () },
	instanceHost: (actor: string) -> InstanceHost.Simulated,
	placeEngine: () -> PlaceRuntime.Engine,
	accounting: () -> Accounting,
	close: () -> Accounting,
}

local function overlays(options: Options, unavailable: { string }): { [string]: Environment.ClassSpec }
	local result: { [string]: Environment.ClassSpec } = {}
	for name, spec in Environment.BASIC_CLASSES do
		if spec.events ~= nil and options.database:GetClass(name) ~= nil then
			result[name] = { events = spec.events }
		end
	end
	if options.ui ~= false then
		local names: { string } = {}
		for name in UiFakes.classes do
			names[#names + 1] = name
		end
		table.sort(names)
		for _, name in names do
			if options.database:GetClass(name) ~= nil then
				local spec = table.clone(UiFakes.classes[name])
				spec.creatable = nil
				result[name] = spec
			else
				unavailable[#unavailable + 1] = name
			end
		end
	end
	if options.classes then
		for name, spec in options.classes do
			result[name] = spec
		end
	end
	return result
end

local function create(settings: Options): Bridge
	local serviceClasses: { [string]: boolean } = {}
	local resolveService: ((string) -> Environment.Instance)? = nil
	local readLayout: ((Environment.Instance, string) -> unknown)? = nil
	local readInteractable: ((Environment.Instance) -> unknown)?, nonInteractable: unknown = nil, nil
	local computed: { [string]: Environment.Computed } = table.clone(settings.computed or {})
	local function setDefault(key: string, entry: Environment.Computed)
		if computed[key] == nil then
			computed[key] = entry
		end
	end
	setDefault("Attachment.WorldCFrame", { get = AttachmentFakes.worldFrame, writable = true })
	setDefault("Attachment.WorldPosition", {
		get = function(object: Environment.Instance): unknown
			return AttachmentFakes.worldFrame(object).Position
		end,
		writable = true,
	})
	if settings.layout then
		for className, properties in UiLayout.MEASURED do
			for _, property in properties do
				setDefault(className .. "." .. property, {
					get = function(object: Environment.Instance): unknown
						return if readLayout then readLayout(object, property) else nil
					end,
					writable = true,
				})
			end
		end
	end
	for _, name in settings.database:GetClassNames() do
		local class = settings.database:GetClass(name)
		if class and table.find(class.Tags, "Service") then
			serviceClasses[name] = true
			setDefault("DataModel." .. name, function(): Environment.Instance?
				return if resolveService then resolveService(name) else nil
			end)
		end
	end
	if settings.ui ~= false then
		local function contentText(object: Environment.Instance): string
			local text = object.Text
			assert(type(text) == "string", "text content requires a string")
			return if object.RichText == true then TextContent.plain(text) else text
		end
		for _, className in TEXT_CLASSES do
			setDefault(className .. ".ContentText", contentText)
		end
	end
	setDefault("GuiObject.GuiState", {
		get = function(object: Environment.Instance): unknown
			local read, current: Environment.Instance? = readInteractable, object
			while read and nonInteractable ~= nil and current do
				if current:IsA "GuiObject" and read(current) == false then
					return nonInteractable
				end
				current = current.Parent
			end
			return nil
		end,
		writable = true,
	})

	local unavailable: { string }, ui, supplied = {}, settings.ui, settings.validateProperty
	local validate = if type(ui) == "table" then ui.validate else nil
	local selectUi = if type(validate) == "function" then validate else nil
	local selection = UiFakes.selection(if type(ui) == "table" then ui else nil)
	local validator = if ui ~= false and validate ~= false
		then function(className: string, property: string, value: unknown, operation: "set" | "poke"): ...unknown
			if
				property == "SelectedObject"
				and (selectUi == nil or selectUi(className, property))
				and selection.validate(className, property, value, operation) == false
			then
				return false
			end
			if supplied ~= nil then
				return supplied(className, property, value, operation)
			end
			return nil
		end
		else supplied

	local env = Reflection.create {
		scheduler = settings.scheduler,
		database = settings.database,
		typeName = settings.typeName,
		enumType = settings.enumType,
		classes = overlays(settings, unavailable),
		referenceClass = settings.referenceClass,
		validateProperty = validator,
		defaultProperty = settings.defaultProperty,
		handlerErrors = settings.handlerErrors,
		computed = table.freeze(computed),
		computedDependents = DEPENDENTS,
		undeclaredWrites = settings.undeclaredWrites,
		undeclaredReads = settings.undeclaredReads,
		functionDoubles = settings.functionDoubles,
	}
	local controller = if ui ~= false then UiFakes.attach(env, ui, selection) else nil
	local content = if settings.content then table.clone(settings.content) else nil
	if content and content.library == nil and settings.library then
		content.library = settings.library.datatypes
	end
	ContentFakes.attach(env, content)
	LocalizationFakes.attach(env)
	local library = settings.library
	if library then
		local found, member = pcall(function(): unknown
			return library.datatypes.Enum.GuiState.NonInteractable
		end)
		nonInteractable = if found then member else nil
		readInteractable = function(object: Environment.Instance): unknown
			return env.propertyOf(object, "Interactable")
		end
	end
	local engine = Adapter.create(env, library)
	local layoutOptions = if settings.layout then table.clone(settings.layout) else nil
	if layoutOptions then
		if layoutOptions.projection == nil then
			layoutOptions.projection = UiProjection.fixture(env, function(): Environment.Instance?
				local camera = if resolveService
					then env.propertyOf(resolveService "Workspace", "CurrentCamera")
					else nil
				return if Environment.isInstance(camera) then Environment.assertInstance(camera) else nil
			end)
		end
		if controller and layoutOptions.read == nil then
			layoutOptions.read, layoutOptions.component =
				controller.styled, layoutOptions.component or controller.component
		end
		if layoutOptions.measureBounds == nil and type(ui) == "table" and type(ui.measureBounds) == "function" then
			layoutOptions.measureBounds = ui.measureBounds
			layoutOptions.measureLineHeight = layoutOptions.measureLineHeight or ui.measureLineHeight
			layoutOptions.truncateBounds = ui.truncateBounds
		end
	end
	local layout = if layoutOptions then UiLayout.attach(env, layoutOptions) else nil
	if layout and controller then
		local step, flush, objectsAtPosition = layout.step, layout.flush, layout.objectsAtPosition
		local stepStyles, cached = controller.step, controller.cached
		layout.busy = function()
			return controller.animating(true)
		end
		layout.step = function()
			stepStyles()
			cached(step)
		end
		layout.flush = function(object: Environment.Instance)
			stepStyles()
			cached(function()
				flush(object)
			end)
		end
		layout.objectsAtPosition = function(
			root: Environment.Instance,
			x: number,
			y: number,
			candidates: { Environment.Instance }?
		): { Environment.Instance }
			local result: { Environment.Instance } = {}
			cached(function()
				result = objectsAtPosition(root, x, y, candidates)
			end)
			return result
		end
	end
	if layout then
		local refreshing, readAt: { [Environment.Instance]: number } = false, {}
		setmetatable(readAt, WEAK_K)
		local readTime, readX, readY, readRoots, readProjection: number? = 0, 0, 0, 0, nil
		local geometry = assert(layoutOptions)
		readLayout = function(object: Environment.Instance, property: string): unknown
			if not refreshing then
				local revision, now, viewport, roots = env.revision(), env.now(), geometry.viewport(), geometry.roots()
				local count = #roots
				local projectionRevision = if geometry.projection then geometry.projection.revision() else nil
				if
					readTime ~= now
					or readX ~= viewport.X
					or readY ~= viewport.Y
					or readRoots ~= count
					or readProjection ~= projectionRevision
				then
					table.clear(readAt)
				end
				local pending, matched: { Environment.Instance } = false, {}
				local current: Environment.Instance? = object
				while current do
					for _, root in roots do
						if root == current then
							matched[#matched + 1] = root
							pending = pending or readAt[root] ~= revision
						end
					end
					current = env.parentOf(current)
				end
				if pending then
					refreshing = true
					local ok, failure = pcall(layout.flush, object)
					refreshing = false
					if not ok then
						error(failure, 0)
					end
					local after = env.revision()
					for _, root in matched do
						readAt[root] = after
					end
				end
				readTime, readX, readY, readRoots = now, viewport.X, viewport.Y, count
				readProjection = if geometry.projection then geometry.projection.revision() else nil
			end
			return env.propertyOf(object, property)
		end
	end

	local place: PlaceRuntime.Engine? = nil
	local function placeEngine(): PlaceRuntime.Engine
		if place then
			return place
		end
		local services: { [string]: Environment.Instance }, diagnostics: { PlaceRuntime.Diagnostic } = {}, {}
		local recordedAt, recorded, recordLog: ((string, string) -> ())? = -1, 0, nil
		local source = function(): string
			return "fixture"
		end
		local game = env.createEngineInstance "DataModel"
		local memberCache: { [string]: { [string]: { kind: string?, datatype: string? } } } = {}
		local function member(className: string, property: string): (string?, string?)
			local byClass = memberCache[className]
			if byClass == nil then
				byClass = {}
				memberCache[className] = byClass
			end
			local cached = byClass[property]
			if cached then
				return cached.kind, cached.datatype
			end
			local kind: string?, datatype: string? = nil, nil
			local class = settings.database:GetClass(className)
			while class do
				local entry = class.Properties[property]
				if entry then
					kind, datatype = "property", entry.Datatype
					break
				elseif class.Events and table.find(class.Events, property) then
					kind = "event"
					break
				elseif class.Methods and table.find(class.Methods, property) then
					kind = "method"
					break
				end
				class = if class.Superclass then settings.database:GetClass(class.Superclass) else nil
			end
			byClass[property] = { kind = kind, datatype = datatype }
			return kind, datatype
		end
		local value: PlaceRuntime.Engine = {
			environment = env,
			game = game,
			newInstance = function(name: string, engineOwned: boolean?): Environment.Instance
				return (if engineOwned then env.createEngineInstance else env.createInstance)(name)
			end,
			service = function(name: string): Environment.Instance
				assert(serviceClasses[name], "not a reflected service: " .. name)
				local existing = services[name]
				if existing then
					return existing
				end
				local object, defaults = env.createEngineInstance(name), SERVICE_DEFAULTS[name]
				if defaults then
					for property, default in defaults do
						if member(name, property) == "property" and env.propertyOf(object, property) == nil then
							env.poke(object, property, default)
						end
					end
				end
				object.Parent, services[name] = game, object
				return object
			end,
			setSourceResolver = function(resolve: () -> string)
				source = resolve
			end,
			currentSource = function(): string
				return source()
			end,
			record = function(kind: string, text: string, origin: string)
				local scheduler = env.scheduler
				if scheduler.halted() then
					return
				end
				if recordedAt ~= scheduler.clock() then
					recordedAt, recorded = scheduler.clock(), 0
				end
				recorded += 1
				if recorded > MAX_LINES then
					local message = ("runaway_output: the place wrote more than %d lines in one frame, so it stopped; the last is %s from %s: %s"):format(
						MAX_LINES,
						kind,
						origin,
						string.sub(text, 1, 200)
					)
					scheduler.halt(message)
					diagnostics[#diagnostics + 1] = { kind = "error", text = message, source = origin }
					return
				end
				diagnostics[#diagnostics + 1] = { kind = kind, text = text, source = origin }
				if recordLog then
					recordLog(kind, text)
				end
			end,
			isInstance = Environment.isInstance,
			datatypes = if settings.library then settings.library.datatypes else Datatypes,
			typeName = settings.typeName,
			diagnostics = diagnostics,
			surface = {
				services = serviceClasses,
				memberKind = function(className: string, property: string): string?
					local kind = member(className, property)
					return kind
				end,
				memberType = function(className: string, property: string): string?
					local _, datatype = member(className, property)
					return datatype
				end,
			},
		}
		place, resolveService = value, value.service
		if serviceClasses.LogService then
			recordLog = LogFakes.attach(env, value.datatypes.Enum.MessageType, function()
				return value.service "LogService"
			end)
		end
		return value
	end

	local function accounting(): Accounting
		return {
			objects = env.liveObjects(),
			connections = env.liveConnections(),
			pendingFaults = env.pendingFailures(),
		}
	end
	return {
		environment = env,
		engine = engine,
		ui = controller,
		layout = layout,
		unavailable = unavailable,
		faults = {
			inject = env.failNext,
			pending = env.pendingFailures,
			clear = env.clearFailures,
			assertConsumed = function()
				local pending = env.pendingFailures()
				assert(pending == 0, ("%d injected failure(s) never fired"):format(pending))
			end,
		},
		hasClass = function(className: string): boolean
			return settings.database:GetClass(className) ~= nil
		end,
		observe = function(listener: (Environment.Event) -> ()): Environment.Connection
			return env.observe(listener, nil)
		end,
		track = function(): Tracking
			local created: { Environment.Object }, cloned: { { source: Environment.Instance, copy: Environment.Instance } } =
				{}, {}
			local creating = env.onCreate(function(object: Environment.Object)
				created[#created + 1] = object
			end)
			local cloning = env.onClone(function(source: Environment.Instance, copy: Environment.Instance)
				cloned[#cloned + 1] = { source = source, copy = copy }
			end)
			return {
				created = created,
				cloned = cloned,
				stop = function()
					creating:Disconnect()
					cloning:Disconnect()
				end,
			}
		end,
		record = function(): { events: { Environment.Event }, stop: () -> () }
			local events: { Environment.Event } = {}
			local connection = env.observe(function(event: Environment.Event)
				events[#events + 1] = event
			end)
			return {
				events = events,
				stop = function()
					connection:Disconnect()
				end,
			}
		end,
		instanceHost = function(actor: string): InstanceHost.Simulated
			return InstanceHost.simulated(actor, env)
		end,
		placeEngine = placeEngine,
		accounting = accounting,
		close = function(): Accounting
			if layout ~= nil then
				layout.close()
			end
			if controller ~= nil then
				controller.close()
			end
			return accounting()
		end,
	}
end

return { create = create }
