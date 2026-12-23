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

local SCHEMA_VERSION, ZERO, R, CS = 2, 0, Shape.record, Shape.copyStrings
local SPECIAL: { [unknown]: number } = { inf = math.huge, ["-inf"] = -math.huge, nan = ZERO / ZERO }
local WEAK = { __mode = "ks" }
local libraries: { [Snapshot]: Datatypes.Library } = setmetatable({}, WEAK)
local databases: { [Snapshot]: Reflection.Database } = setmetatable({}, WEAK)

local function num(v: unknown): unknown
	return if SPECIAL[v] ~= nil then SPECIAL[v] else v
end
local function check(ok: boolean, msg: string)
	if not ok then
		error("reflection snapshot " .. msg, 3)
	end
end
local function text(v: unknown): string
	assert(type(v) == "string", "reflection snapshot requires a string")
	return v
end
local function numeric(v: unknown): number
	assert(type(v) == "number", "reflection snapshot requires a number")
	return v
end
local function numbers(v: unknown): { number }
	assert(type(v) == "table", "reflection snapshot requires a number array")
	local out: { number } = {}
	for i, item in v do
		assert(i == #out + 1, "reflection snapshot requires a dense array")
		out[#out + 1] = numeric(item)
	end
	return out
end
local function hexByte(pair: string): string
	return string.char(tonumber(pair, 16) or 0)
end

local function decode(value: unknown): Snapshot
	local raw, classes: { [string]: ClassEntry } = R(value, "reflection snapshot"), {}
	for name, item in R(raw.classes, "snapshot classes") do
		local row, props: { [string]: Property } = R(item, "snapshot class"), {}
		for prop, entry in R(row.properties, "snapshot properties") do
			local d = R(entry, "snapshot property")
			props[prop] = {
				datatype = text(d.datatype),
				scriptability = text(d.scriptability),
				tags = CS(d.tags, "snapshot property tags"),
			}
		end
		classes[name] = {
			superclass = if row.superclass == nil then nil else text(row.superclass),
			tags = CS(row.tags, "snapshot class tags"),
			properties = props,
			defaults = R(row.defaults, "snapshot defaults"),
			events = if row.events == nil then nil else CS(row.events, "snapshot events"),
			methods = if row.methods == nil then nil else CS(row.methods, "snapshot methods"),
		}
	end
	local enums: Datatypes.EnumCatalog?, brickColors: Datatypes.BrickColorCatalog?, fonts: Datatypes.FontCatalog? =
		nil, nil, nil
	if raw.enums ~= nil then
		local fam: Datatypes.EnumCatalog = {}
		for name, items in R(raw.enums, "snapshot enums") do
			assert(type(items) == "table", "snapshot enum requires an array")
			local list: { { name: string, value: number } } = {}
			for _, item in items do
				local r = R(item, "snapshot enum item")
				list[#list + 1] = { name = text(r.name), value = numeric(r.value) }
			end
			fam[name] = list
		end
		enums = fam
	end
	if raw.brickColors ~= nil then
		local r, cols: { { number: number, name: string, color: { number } } } =
			R(raw.brickColors, "snapshot brick colors"), {}
		assert(type(r.colors) == "table", "snapshot brick colors requires an array")
		for _, item in r.colors do
			local e = R(item, "snapshot brick color")
			cols[#cols + 1] = { number = numeric(e.number), name = text(e.name), color = numbers(e.color) }
		end
		brickColors = { colors = cols, palette = numbers(r.palette) }
	end
	if raw.fonts ~= nil then
		local cat: Datatypes.FontCatalog = {}
		for name, item in R(raw.fonts, "snapshot fonts") do
			local r = R(item, "snapshot font")
			cat[name] = { family = text(r.family), weight = text(r.weight), style = text(r.style) }
		end
		fonts = cat
	end
	local snap: Snapshot = {
		schemaVersion = numeric(raw.schemaVersion),
		engineVersion = if raw.engineVersion == nil then nil else text(raw.engineVersion),
		classes = classes,
		enums = enums,
		brickColors = brickColors,
		fonts = fonts,
	}
	check(snap.schemaVersion == SCHEMA_VERSION, "has an unsupported schema")
	return snap
end

local function library(snap: Snapshot): Datatypes.Library
	if libraries[snap] ~= nil then
		return libraries[snap]
	end
	check(type(snap) == "table" and snap.schemaVersion == SCHEMA_VERSION, "has an unsupported schema")
	check(type(snap.classes) == "table", "holds no classes")
	if snap.enums ~= nil then
		check(type(snap.enums) == "table", "enums must be a table")
		for fam, items in snap.enums do
			check(type(fam) == "string" and type(items) == "table", "enum families must be named lists")
			for _, it in items do
				check(
					type(it) == "table" and type(it.name) == "string" and type(it.value) == "number",
					"enum items need a name and a value: " .. tostring(fam)
				)
			end
		end
	end
	local bc = snap.brickColors
	check(
		bc == nil or (type(bc) == "table" and type(bc.colors) == "table" and type(bc.palette) == "table"),
		"brickColors need colors and a palette"
	)
	check(snap.fonts == nil or type(snap.fonts) == "table", "fonts must be a table")
	local created = Datatypes.create { enums = snap.enums, brickColors = bc, fonts = snap.fonts }
	libraries[snap] = created
	return created
end

local function enumItem(t: Datatypes.Library, fam: unknown, name: unknown): Datatypes.EnumMember
	local ok, val = pcall(function(): Datatypes.EnumMember
		assert(type(fam) == "string" and type(name) == "string")
		return t.Enum[fam][name]
	end)
	check(ok, ("names Enum.%s.%s, which its enums lack"):format(tostring(fam), tostring(name)))
	return val
end

local function decodeValue(t: Datatypes.Library, value: unknown): unknown
	if type(value) ~= "table" then
		return value
	end
	local tag = R(value, "reflection snapshot default")
	local k = tag["$"]
	if k == "bytes" then
		return (string.gsub(text(tag.v), "%x%x", hexByte))
	elseif k == "number" then
		return num(tag.v)
	elseif k == "EnumItem" then
		return enumItem(t, tag.family, tag.name)
	elseif k == "BrickColor" then
		return t.BrickColor.new(tag.v)
	elseif k == "Font" then
		return t.Font.new(text(tag.family), enumItem(t, "FontWeight", tag.weight), enumItem(t, "FontStyle", tag.style))
	elseif k == "Content" then
		return if type(tag.uri) == "string" then t.Content.fromUri(tag.uri) else t.Content.none
	end
	assert(type(tag.v) == "table", "reflection snapshot holds a malformed " .. tostring(k) .. " default")
	local v: { unknown } = {}
	for i, item in tag.v do
		assert(type(i) == "number", "reflection snapshot components require numeric keys")
		v[i] = num(item)
	end
	if k == "NumberSequence" then
		local kp: { Datatypes.NumberSequenceKeypointValue } = {}
		for i = 1, #v, 3 do
			kp[#kp + 1] = t.NumberSequenceKeypoint.new(v[i], v[i + 1], v[i + 2])
		end
		return t.NumberSequence.new(kp)
	elseif k == "ColorSequence" then
		local kp: { Datatypes.ColorSequenceKeypointValue } = {}
		for i = 1, #v, 4 do
			kp[#kp + 1] = t.ColorSequenceKeypoint.new(v[i], t.Color3.new(v[i + 1], v[i + 2], v[i + 3]))
		end
		return t.ColorSequence.new(kp)
	end
	return if k == "Vector3"
		then t.Vector3.new(v[1], v[2], v[3])
		elseif k == "Vector2" then t.Vector2.new(v[1], v[2])
		elseif k == "Vector3int16" then t.Vector3int16.new(v[1], v[2], v[3])
		elseif k == "Vector2int16" then t.Vector2int16.new(v[1], v[2])
		elseif k == "Color3" then t.Color3.new(v[1], v[2], v[3])
		elseif k == "UDim" then t.UDim.new(v[1], v[2])
		elseif k == "UDim2" then t.UDim2.new(v[1], v[2], v[3], v[4])
		elseif k == "CFrame" then t.CFrame.new(table.unpack(v, 1, 12))
		elseif k == "Rect" then t.Rect.new(v[1], v[2], v[3], v[4])
		elseif k == "NumberRange" then t.NumberRange.new(v[1], v[2])
		else error("reflection snapshot holds an unknown value tag: " .. tostring(k), 3)
end

local function checkStrings(vals: unknown, label: string): { string }
	assert(type(vals) == "table", label .. " must be a list")
	local out: { string } = {}
	for _, v in vals do
		assert(type(v) == "string", label .. " must contain only strings")
		out[#out + 1] = v
	end
	return out
end

local function database(snap: Snapshot): Reflection.Database
	if databases[snap] ~= nil then
		return databases[snap]
	end
	local types, names: { string }, built: { [string]: Reflection.Class } = library(snap), {}, {}
	for name, e in snap.classes do
		assert(type(e) == "table" and type(e.properties) == "table", "reflection class is malformed: " .. name)
		names[#names + 1] = name
	end
	table.sort(names)
	local self: Reflection.Database = {
		GetClassNames = function(_: Reflection.Database): { string }
			return table.clone(names)
		end,
		GetClass = function(_: Reflection.Database, name: string): Reflection.Class?
			local e = snap.classes[name]
			if built[name] ~= nil or e == nil then
				return built[name]
			end
			local props: { [string]: Reflection.Property }, defs: { [string]: unknown } = {}, {}
			for k, p in e.properties do
				assert(type(p.datatype) == "string" and type(p.scriptability) == "string", "bad property")
				props[k] = {
					Name = k,
					Datatype = p.datatype,
					Scriptability = p.scriptability,
					Tags = checkStrings(p.tags, name .. "." .. k .. " tags"),
				}
			end
			for k, v in e.defaults do
				defs[k] = decodeValue(types, v)
			end
			local fresh: Reflection.Class = {
				Name = name,
				Superclass = e.superclass,
				Properties = props,
				DefaultProperties = defs,
				Tags = checkStrings(e.tags, name .. " tags"),
				Events = if e.events ~= nil then checkStrings(e.events, name .. " events") else nil,
				Methods = if e.methods ~= nil then checkStrings(e.methods, name .. " methods") else nil,
			}
			built[name] = fresh
			return fresh
		end,
	}
	databases[snap] = self
	return self
end

local function engineLibrary(types: Datatypes.Library): FixtureBridge.Library
	return { typeName = Environment.typeName, datatypes = types }
end
local function bridge(snap: Snapshot, options: Options?): FixtureBridge.Bridge
	local s: Options = options or {}
	return FixtureBridge.create {
		scheduler = s.scheduler,
		content = s.content,
		database = database(snap),
		typeName = Environment.typeName,
		enumType = Datatypes.enumType,
		library = engineLibrary(library(snap)),
		classes = s.classes,
		referenceClass = s.referenceClass,
		validateProperty = s.validateProperty,
		defaultProperty = s.defaultProperty,
		handlerErrors = s.handlerErrors,
		computed = s.computed,
		undeclaredWrites = s.undeclaredWrites,
		undeclaredReads = s.undeclaredReads,
		functionDoubles = s.functionDoubles,
		ui = s.ui,
		layout = s.layout,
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
