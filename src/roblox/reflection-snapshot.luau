--!strict

local Datatypes = require "./datatypes"
local Environment = require "./environment"
local Scheduler = require "./scheduler"
local FixtureBridge = require "./fixture-bridge"
local Reflection = require "./reflection"
local UiFakes = require "./ui-fakes"
local UiLayout = require "./ui-layout"
local ContentFakes = require "./content-fakes"
local Shape = require "../core/shape"

export type Property = { datatype: string, scriptability: string, tags: { string } }
export type ClassEntry = {
	superclass: string?,
	tags: { string },
	properties: { [string]: Property },
	defaults: { [string]: unknown },
	events: { string }?,
	methods: { string }?,
}
export type Snapshot = {
	schemaVersion: number,
	engineVersion: string?,
	classes: { [string]: ClassEntry },
	enums: Datatypes.EnumCatalog?,
	brickColors: Datatypes.BrickColorCatalog?,
	fonts: Datatypes.FontCatalog?,
}
export type Options = {
	scheduler: Scheduler.Scheduler?,
	content: ContentFakes.Options?,
	ui: (UiFakes.Options | false)?,
	layout: UiLayout.Options?,
	classes: { [string]: Environment.ClassSpec }?,
	referenceClass: ((className: string, property: string) -> string?)?,
	validateProperty: ((className: string, property: string, value: unknown, operation: "set" | "poke") -> ...unknown)?,
	defaultProperty: ((className: string, property: string) -> unknown)?,
	handlerErrors: Environment.HandlerErrors?,
	computed: { [string]: Environment.Computed }?,
	undeclaredWrites: boolean?,
	undeclaredReads: ("raise" | "nil")?,
	functionDoubles: boolean?,
}

type Fields = { [string]: unknown }

local SCHEMA_VERSION = 2

local libraries: { [Snapshot]: Datatypes.Library } = {}
local databases: { [Snapshot]: Reflection.Database } = {}
setmetatable(libraries, { __mode = "ks" })
setmetatable(databases, { __mode = "ks" })

local function number(value: unknown): unknown
	if value == "inf" then
		return math.huge
	elseif value == "-inf" then
		return -math.huge
	elseif value == "nan" then
		local zero = 0
		return zero / zero
	end
	return value
end

local function check(condition: boolean, message: string)
	if not condition then
		error("reflection snapshot " .. message, 3)
	end
end

local function text(value: unknown): string
	assert(type(value) == "string", "reflection snapshot requires a string")
	return value
end

local function numeric(value: unknown): number
	assert(type(value) == "number", "reflection snapshot requires a number")
	return value
end

local function numbers(value: unknown): { number }
	assert(type(value) == "table", "reflection snapshot requires a number array")
	local result: { number } = {}
	for index, item in value do
		assert(index == #result + 1, "reflection snapshot requires a dense array")
		table.insert(result, numeric(item))
	end
	return result
end

local function decode(value: unknown): Snapshot
	local raw = Shape.record(value, "reflection snapshot")
	local classes: { [string]: ClassEntry } = {}
	for name, item in Shape.record(raw.classes, "snapshot classes") do
		local row = Shape.record(item, "snapshot class")
		local properties: { [string]: Property } = {}
		for property, entry in Shape.record(row.properties, "snapshot properties") do
			local data = Shape.record(entry, "snapshot property")
			properties[property] = {
				datatype = text(data.datatype),
				scriptability = text(data.scriptability),
				tags = Shape.copyStrings(data.tags, "snapshot property tags"),
			}
		end
		local superclass, events, methods = row.superclass, row.events, row.methods
		classes[name] = {
			superclass = if superclass == nil then nil else text(superclass),
			tags = Shape.copyStrings(row.tags, "snapshot class tags"),
			properties = properties,
			defaults = Shape.record(row.defaults, "snapshot defaults"),
			events = if events == nil then nil else Shape.copyStrings(events, "snapshot events"),
			methods = if methods == nil then nil else Shape.copyStrings(methods, "snapshot methods"),
		}
	end
	local enums: Datatypes.EnumCatalog? = nil
	if raw.enums ~= nil then
		local families: Datatypes.EnumCatalog = {}
		for name, items in Shape.record(raw.enums, "snapshot enums") do
			assert(type(items) == "table", "snapshot enum requires an array")
			local family: { { name: string, value: number } } = {}
			for _, item in items do
				local row = Shape.record(item, "snapshot enum item")
				table.insert(family, { name = text(row.name), value = numeric(row.value) })
			end
			families[name] = family
		end
		enums = families
	end
	local brickColors: Datatypes.BrickColorCatalog? = nil
	if raw.brickColors ~= nil then
		local row = Shape.record(raw.brickColors, "snapshot brick colors")
		local colors: { { number: number, name: string, color: { number } } } = {}
		assert(type(row.colors) == "table", "snapshot brick colors requires an array")
		for _, item in row.colors do
			local entry = Shape.record(item, "snapshot brick color")
			table.insert(
				colors,
				{ number = numeric(entry.number), name = text(entry.name), color = numbers(entry.color) }
			)
		end
		local catalog: Datatypes.BrickColorCatalog = { colors = colors, palette = numbers(row.palette) }
		brickColors = catalog
	end
	local fonts: Datatypes.FontCatalog? = nil
	if raw.fonts ~= nil then
		local catalog: Datatypes.FontCatalog = {}
		for name, item in Shape.record(raw.fonts, "snapshot fonts") do
			local row = Shape.record(item, "snapshot font")
			catalog[name] = { family = text(row.family), weight = text(row.weight), style = text(row.style) }
		end
		fonts = catalog
	end
	local engineVersion = raw.engineVersion
	local snapshot: Snapshot = {
		schemaVersion = numeric(raw.schemaVersion),
		engineVersion = if engineVersion == nil then nil else text(engineVersion),
		classes = classes,
		enums = enums,
		brickColors = brickColors,
		fonts = fonts,
	}
	check(snapshot.schemaVersion == SCHEMA_VERSION, "has an unsupported schema")
	return snapshot
end

local function validate(snapshot: Snapshot)
	check(type(snapshot) == "table" and snapshot.schemaVersion == SCHEMA_VERSION, "has an unsupported schema")
	check(type(snapshot.classes) == "table", "holds no classes")
	local enums = snapshot.enums
	if enums ~= nil then
		check(type(enums) == "table", "enums must be a table")
		for family, items in enums do
			check(type(family) == "string" and type(items) == "table", "enum families must be named lists")
			for _, item in items do
				local entry = item
				check(
					type(item) == "table" and type(entry.name) == "string" and type(entry.value) == "number",
					"enum items need a name and a value: " .. tostring(family)
				)
			end
		end
	end
	local colors = snapshot.brickColors
	if colors ~= nil then
		local fields = colors
		check(
			type(colors) == "table" and type(fields.colors) == "table" and type(fields.palette) == "table",
			"brickColors need colors and a palette"
		)
	end
	local fonts: unknown = snapshot.fonts
	if fonts ~= nil then
		check(type(fonts) == "table", "fonts must be a table")
	end
end

local function library(snapshot: Snapshot): Datatypes.Library
	local cached = libraries[snapshot]
	if cached ~= nil then
		return cached
	end
	validate(snapshot)
	local created = Datatypes.create {
		enums = snapshot.enums,
		brickColors = snapshot.brickColors,
		fonts = snapshot.fonts,
	}
	libraries[snapshot] = created
	return created
end

local function components(tagged: Fields): { unknown }
	local raw = tagged.v
	assert(type(raw) == "table", "reflection snapshot holds a malformed " .. tostring(tagged["$"]) .. " default")
	local out: { unknown } = {}
	for index, item in raw do
		assert(type(index) == "number", "reflection snapshot components require numeric keys")
		out[index] = number(item)
	end
	return out
end

local function enumItem(types: Datatypes.Library, family: unknown, name: unknown): Datatypes.EnumMember
	local found, value = pcall(function(): Datatypes.EnumMember
		assert(type(family) == "string" and type(name) == "string")
		return types.Enum[family][name]
	end)
	check(found, ("names Enum.%s.%s, which its enums lack"):format(tostring(family), tostring(name)))
	return value
end

local function decodeValue(types: Datatypes.Library, value: unknown): unknown
	if type(value) ~= "table" then
		return value
	end
	local tagged = Shape.record(value, "reflection snapshot default")
	local kind = tagged["$"]
	if kind == "bytes" then
		return (
			string.gsub(text(tagged.v), "%x%x", function(pair: string): string
				return string.char(tonumber(pair, 16) or 0)
			end)
		)
	elseif kind == "number" then
		return number(tagged.v)
	elseif kind == "EnumItem" then
		return enumItem(types, tagged.family, tagged.name)
	elseif kind == "BrickColor" then
		return types.BrickColor.new(tagged.v)
	elseif kind == "Font" then
		return types.Font.new(
			text(tagged.family),
			enumItem(types, "FontWeight", tagged.weight),
			enumItem(types, "FontStyle", tagged.style)
		)
	elseif kind == "Content" then
		return if type(tagged.uri) == "string" then types.Content.fromUri(tagged.uri) else types.Content.none
	end
	local v = components(tagged)
	if kind == "Vector3" then
		return types.Vector3.new(v[1], v[2], v[3])
	elseif kind == "Vector2" then
		return types.Vector2.new(v[1], v[2])
	elseif kind == "Vector3int16" then
		return types.Vector3int16.new(v[1], v[2], v[3])
	elseif kind == "Vector2int16" then
		return types.Vector2int16.new(v[1], v[2])
	elseif kind == "Color3" then
		return types.Color3.new(v[1], v[2], v[3])
	elseif kind == "UDim" then
		return types.UDim.new(v[1], v[2])
	elseif kind == "UDim2" then
		return types.UDim2.new(v[1], v[2], v[3], v[4])
	elseif kind == "CFrame" then
		return types.CFrame.new(table.unpack(v, 1, 12))
	elseif kind == "Rect" then
		return types.Rect.new(v[1], v[2], v[3], v[4])
	elseif kind == "NumberRange" then
		return types.NumberRange.new(v[1], v[2])
	elseif kind == "NumberSequence" then
		local keypoints: { Datatypes.NumberSequenceKeypointValue } = {}
		for index = 1, #v, 3 do
			table.insert(keypoints, types.NumberSequenceKeypoint.new(v[index], v[index + 1], v[index + 2]))
		end
		return types.NumberSequence.new(keypoints)
	elseif kind == "ColorSequence" then
		local keypoints: { Datatypes.ColorSequenceKeypointValue } = {}
		for index = 1, #v, 4 do
			local color = types.Color3.new(v[index + 1], v[index + 2], v[index + 3])
			table.insert(keypoints, types.ColorSequenceKeypoint.new(v[index], color))
		end
		return types.ColorSequence.new(keypoints)
	end
	return error("reflection snapshot holds an unknown value tag: " .. tostring(kind), 3)
end

local function checkStrings(values: unknown, label: string): { string }
	assert(type(values) == "table", label .. " must be a list")
	local result: { string } = {}
	for _, value in values do
		assert(type(value) == "string", label .. " must contain only strings")
		table.insert(result, value)
	end
	return result
end

local function database(snapshot: Snapshot): Reflection.Database
	local cachedDatabase = databases[snapshot]
	if cachedDatabase ~= nil then
		return cachedDatabase
	end
	local types = library(snapshot)
	local names: { string } = {}
	local built: { [string]: Reflection.Class } = {}
	for name, entry in snapshot.classes do
		assert(type(entry) == "table" and type(entry.properties) == "table", "reflection class is malformed: " .. name)
		table.insert(names, name)
	end
	table.sort(names)
	local function build(name: string): Reflection.Class?
		local entry = snapshot.classes[name]
		if entry == nil then
			return nil
		end
		local properties: { [string]: Reflection.Property } = {}
		for key, property in entry.properties do
			assert(type(property.datatype) == "string" and type(property.scriptability) == "string", "bad property")
			properties[key] = {
				Name = key,
				Datatype = property.datatype,
				Scriptability = property.scriptability,
				Tags = checkStrings(property.tags, name .. "." .. key .. " tags"),
			}
		end
		local defaults: { [string]: unknown } = {}
		for key, value in entry.defaults do
			defaults[key] = decodeValue(types, value)
		end
		return {
			Name = name,
			Superclass = entry.superclass,
			Properties = properties,
			DefaultProperties = defaults,
			Tags = checkStrings(entry.tags, name .. " tags"),
			Events = if entry.events ~= nil then checkStrings(entry.events, name .. " events") else nil,
			Methods = if entry.methods ~= nil then checkStrings(entry.methods, name .. " methods") else nil,
		}
	end
	local self: Reflection.Database
	self = {
		GetClassNames = function(_self: Reflection.Database): { string }
			return table.clone(names)
		end,
		GetClass = function(_: Reflection.Database, name: string): Reflection.Class?
			local cached = built[name]
			if cached ~= nil then
				return cached
			end
			local fresh = build(name)
			if fresh ~= nil then
				built[name] = fresh
			end
			return fresh
		end,
	}
	databases[snapshot] = self
	return self
end

local function engineLibrary(types: Datatypes.Library): FixtureBridge.Library
	return { typeName = Environment.typeName, datatypes = types }
end

local function bridge(snapshot: Snapshot, options: Options?): FixtureBridge.Bridge
	local settings: Options = options or {}
	return FixtureBridge.create {
		scheduler = settings.scheduler,
		content = settings.content,
		database = database(snapshot),
		typeName = Environment.typeName,
		enumType = Datatypes.enumType,
		library = engineLibrary(library(snapshot)),
		classes = settings.classes,
		referenceClass = settings.referenceClass,
		validateProperty = settings.validateProperty,
		defaultProperty = settings.defaultProperty,
		handlerErrors = settings.handlerErrors,
		computed = settings.computed,
		undeclaredWrites = settings.undeclaredWrites,
		undeclaredReads = settings.undeclaredReads,
		functionDoubles = settings.functionDoubles,
		ui = settings.ui,
		layout = settings.layout,
	}
end

return {
	decode = decode,
	SCHEMA_VERSION = SCHEMA_VERSION,
	database = database,
	library = library,
	engineLibrary = engineLibrary,
	bridge = bridge,
}
