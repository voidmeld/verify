--!strict
local Environment = require "./environment"
local Classes = require "./environment-classes"
local Scheduler = require "./scheduler"

export type Property = { Name: string, Datatype: string, Scriptability: string, Tags: { string } }
export type Class = {
	Name: string,
	Superclass: string?,
	Properties: { [string]: Property },
	DefaultProperties: { [string]: unknown },
	Tags: { string },
	Events: { string }?,
	Methods: { string }?,
}
export type Database = { GetClassNames: (Database) -> { string }, GetClass: (Database, string) -> Class? }
export type Options = {
	scheduler: Scheduler.Scheduler?,
	database: Database,
	typeName: (unknown) -> string,
	enumType: ((unknown) -> string)?,
	classes: { [string]: Environment.ClassSpec }?,
	referenceClass: ((className: string, property: string) -> string?)?,
	validateProperty: ((className: string, property: string, value: unknown, operation: "set" | "poke") -> ...unknown)?,
	defaultProperty: ((className: string, property: string) -> unknown)?,
	handlerErrors: Environment.HandlerErrors?,
	computed: { [string]: Environment.Computed }?,
	computedDependents: { [string]: { string } }?,
	undeclaredWrites: boolean?,
	undeclaredReads: ("raise" | "nil")?,
	functionDoubles: boolean?,
}
type Resolved = {
	definitions: { [string]: Environment.ClassSpec },
	properties: { [string]: { [string]: Property } },
	defaults: { [string]: { [string]: unknown } },
}
type AccessMode = "read" | "write" | "none" | "callback"

local resolvedDatabases: { [Database]: Resolved } = setmetatable({}, { __mode = "ks" })
local TERRAIN_PLACEMENT = { "CFrame", "Position", "Orientation", "Rotation", "PivotOffset" }
local ENUM_TYPES: { [string]: string } = {}
local function isClass(v: unknown, exp: string): boolean
	return v == nil or (Environment.isInstance(v) and Environment.assertInstance(v):IsA(exp))
end
local NUMERIC = {
	float = true,
	double = true,
	int = true,
	int64 = true,
	number = true,
	Float32 = true,
	Float64 = true,
	Int32 = true,
	Int64 = true,
}

local function mergeMap<V>(base: { [string]: V }?, extra: { [string]: V }?): { [string]: V }
	local out: { [string]: V } = if base then table.clone(base) else {}
	if extra then
		for k, v in extra do
			out[k] = v
		end
	end
	return out
end

local function resolveDatabase(db: Database): Resolved
	if resolvedDatabases[db] ~= nil then
		return resolvedDatabases[db]
	end
	local defs: { [string]: Environment.ClassSpec }, props: { [string]: { [string]: Property } }, defsVal: { [string]: { [string]: unknown } }, active: { [string]: boolean } =
		{}, {}, {}, {}
	local function resolve(name: string)
		if defs[name] then
			return
		end
		assert(not active[name], "reflection inheritance cycle: " .. name)
		active[name] = true
		local cls = assert(db:GetClass(name), "reflection class missing: " .. name)
		local sup = cls.Superclass
		if sup then
			resolve(sup)
		end
		local members = if sup then table.clone(props[sup]) else {}
		local vals: { [string]: unknown } = if sup then table.clone(defsVal[sup]) else {}
		vals.Name = nil
		local decl: { [string]: unknown }, builtin = {}, Classes[name]
		local acc: { [string]: AccessMode } = if builtin and builtin.access then table.clone(builtin.access) else {}
		for k, p in cls.Properties do
			if k ~= "ClassName" and k ~= "Parent" then
				members[k], decl[k] = p, false
				local m: AccessMode? = if p.Scriptability == "None"
					then "none"
					elseif p.Scriptability == "Write" then "write"
					elseif p.Scriptability == "Read" or table.find(p.Tags, "ReadOnly") then "read"
					else nil
				acc[k] = if m ~= nil then m else acc[k]
			end
		end
		for k, v in cls.DefaultProperties do
			vals[k] = v
		end
		if name == "Terrain" then
			resolve "Part"
			for _, k in TERRAIN_PLACEMENT do
				vals[k] = if vals[k] == nil then defsVal.Part[k] else vals[k]
			end
		end
		local methods: { [string]: unknown } = {}
		for _, m in cls.Methods or {} do
			methods[m] = true
		end
		defs[name] = {
			super = sup,
			properties = decl,
			access = acc,
			events = cls.Events,
			methods = methods,
			creatable = table.find(cls.Tags, "NotCreatable") == nil and table.find(cls.Tags, "Service") == nil,
		}
		props[name], defsVal[name], active[name] = members, vals, nil
	end
	for _, name in db:GetClassNames() do
		resolve(name)
	end
	local res: Resolved = { definitions = defs, properties = props, defaults = defsVal }
	resolvedDatabases[db] = res
	return res
end

local function create(opts: Options): Environment.Environment
	local res = resolveDatabase(opts.database)
	local defs, props, vals = table.clone(res.definitions), res.properties, res.defaults
	for name, ov in opts.classes or {} do
		local base = assert(defs[name], "reflection overlay requires a known class: " .. name)
		local merged = table.clone(base)
		merged.creatable = if ov.creatable ~= nil then ov.creatable else merged.creatable
		local evs: { string } = table.clone(base.events or {})
		for _, ev in ov.events or {} do
			if not table.find(evs, ev) then
				evs[#evs + 1] = ev
			end
		end
		merged.events, merged.methods = evs, mergeMap(base.methods, ov.methods)
		merged.access, merged.properties = mergeMap(base.access, ov.access), mergeMap(base.properties, ov.properties)
		defs[name] = merged
	end
	local doubles: { [string]: boolean }, cVal, cDef = {}, opts.validateProperty, opts.defaultProperty
	local function isEnum(v: unknown, exp: string, enum: string): boolean
		local found = if opts.enumType then opts.enumType(v) else ""
		return found == exp or found == enum
	end
	local env = Environment.create {
		scheduler = opts.scheduler,
		builtins = false,
		classes = defs,
		handlerErrors = opts.handlerErrors,
		computed = opts.computed,
		computedDependents = opts.computedDependents,
		undeclaredWrites = opts.undeclaredWrites,
		undeclaredReads = opts.undeclaredReads,
		functionDoubles = opts.functionDoubles,
		defaultProperty = function(cls, k, fb)
			if k == "Name" then
				local v = vals[cls]
				return if v ~= nil and v[k] ~= nil then v[k] else cls
			end
			if props[cls] and props[cls][k] then
				local v = vals[cls][k]
				if v ~= nil then
					return v
				elseif fb == nil and cDef then
					return cDef(cls, k)
				end
			end
			return fb
		end,
		validateProperty = function(cls, k, v, op)
			local known = if k == "Parent" or doubles[cls] then nil else props[cls]
			local prop = if known then known[k] else nil
			if prop then
				local exp = prop.Datatype
				local ok = if NUMERIC[exp]
					then type(v) == "number"
					elseif exp == "bool" or exp == "Bool" then type(v) == "boolean"
					elseif exp == "string" or exp == "String" then type(v) == "string"
					else nil
				if ok ~= true then
					local act = if Environment.isInstance(v) then "Instance" else opts.typeName(v)
					local enum = ENUM_TYPES[exp]
					if enum == nil then
						enum = if exp:sub(1, 5) == "Enum." then exp:sub(6) else ""
						ENUM_TYPES[exp] = enum
					end
					ok = if ok == false
						then false
						elseif exp == "Content" or exp == "ContentId" then act == "string" or act == exp
						elseif exp == "Ref" then v == nil or Environment.isInstance(v)
						elseif exp == "PhysicalProperties" then v == nil or act == "PhysicalProperties"
						elseif exp == "OptionalCFrame" then v == nil or act == "CFrame"
						elseif enum ~= "" then act == "EnumItem" and isEnum(v, exp, enum)
						elseif defs[exp] then isClass(v, exp)
						else act == exp
					if ok and exp == "Ref" and v ~= nil and opts.referenceClass then
						local tgt = opts.referenceClass(cls, k)
						ok = if tgt then Environment.assertInstance(v):IsA(tgt) else ok
					end
					assert(ok, cls .. "." .. k .. " requires " .. exp .. ", received " .. act)
				end
			end
			if cVal then
				return cVal(cls, k, v, op)
			end
			return nil
		end,
	}
	local define = env.defineClass
	env.defineClass = function(cls, spec, dOpts)
		doubles[cls] = true
		define(cls, spec, dOpts)
	end
	return env
end

return { create = create }
