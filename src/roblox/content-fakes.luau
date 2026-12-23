--!strict
local Env = require "./environment-types"
local Names = require "./datatypes/names"
local Enum = require "./datatypes/enum"
local Facts = require "./content-facts"
local Datatypes = require "./datatypes"
local Hidden = require "./hidden-state"

export type Options = {
	facts: unknown?,
	library: Datatypes.Library?,
	assetVersion: ((number) -> Env.Instance?)?,
	terrainMaterialColor: ((Enum.EnumItem) -> unknown)?,
}

local attachColors = Hidden.registry<<{ [string]: unknown }>>(
	"terrain colors",
	function(p: { [string]: unknown }): { [string]: unknown }
		return table.clone(p)
	end
)
local function material(v: Enum.EnumItem): string
	assert(Names.kind(v) == "EnumItem" and v:IsA "Material", "terrain material must be Enum.Material")
	assert(v.Name ~= "Air" and v.Name ~= "Water", "terrain material does not support custom colors")
	return v.Name
end
local function color(v: unknown): unknown
	assert(Names.kind(v) == "Color3", "terrain material color must be Color3")
	return v
end

local function attach(env: Env.Environment, options: Options?)
	local cfg: Options = options or {}
	local owned: { [Env.Object]: boolean }, colors = setmetatable({}, { __mode = "ks" }), attachColors(env)
	env.onCreate(function(obj)
		owned[obj] = true
	end)
	env.fake("InsertService.LoadAssetVersion", function(svc: Env.Instance, ver: number)
		assert(
			type(ver) == "number" and ver > 0 and ver < math.huge and ver % 1 == 0,
			"asset version must be a positive finite integer"
		)
		local provider = assert(
			cfg.assetVersion,
			"unsupported_content: InsertService.LoadAssetVersion requires an assetVersion provider"
		)
		local src = assert(provider(ver), "asset version unavailable: " .. tostring(ver))
		assert(
			owned[src] == true and env.isAlive(src) and src:IsA "Model",
			"assetVersion provider must return a live Model in this environment"
		)
		local model = assert(src:Clone(), "assetVersion Model must be Archivable")
		local ok, err = pcall(function()
			model.Parent = svc
		end)
		if not ok then
			model:Destroy()
			error(err, 0)
		end
		return model
	end)
	env.fake("Terrain.SetMaterialColor", function(t: Env.Instance, v: Enum.EnumItem, tint: unknown)
		local key, checked = material(v), color(tint)
		local pal = colors[t] or {}
		pal[key], colors[t] = checked, pal
		env.hiddenChanged(t, "terrain colors")
	end)
	env.fake("Terrain.GetMaterialColor", function(t: Env.Instance, v: Enum.EnumItem): unknown
		local key, pal = material(v), colors[t]
		if pal and pal[key] ~= nil then
			return pal[key]
		end
		local provider = assert(
			cfg.terrainMaterialColor,
			"unsupported_content: Terrain.GetMaterialColor requires a captured color or SetMaterialColor"
		)
		return color(provider(v))
	end)
	env.onClone(function(src, copy)
		if colors[src] then
			colors[copy] = table.clone(colors[src])
		end
	end)
	if cfg.facts ~= nil then
		assert(cfg.assetVersion == nil, "content facts and assetVersion providers are mutually exclusive")
		Facts.attach(env, cfg.facts, cfg.library)
	end
end

return { attach = attach }
