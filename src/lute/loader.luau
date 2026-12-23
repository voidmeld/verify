--!strict

local fs = require "@std/fs"
local Paths = require "../core/path"
local Chunk = require "./chunk"
local Datatypes = require "../roblox/datatypes"

export type Environment = { [string]: unknown }
export type Files = { exists: (path: string) -> boolean, readFile: (path: string) -> string }
export type Options = {
	files: Files?,
	aliases: { [string]: string }?,
	hostPaths: { string }?,
	requireHost: ((module: string) -> unknown)?,
	globals: Environment?,
	transform: ((path: string, source: string) -> string)?,
}
export type Reference = { modulePath: string }
export type Loader = { require: (path: string) -> unknown, reference: (path: string) -> Reference }

local requireRuntime: (string) -> unknown = require

local function parent(path: string): string
	return string.match(path, "^(.*)/[^/]*$") or ""
end

local function join(directory: string, tail: string): string
	return if directory == "" then tail else directory .. "/" .. tail
end

local function normalize(path: string): string
	return (string.gsub(Paths.collapse(path, "a module path leaves the working directory: " .. path), "^/", ""))
end

local function locate(module: string, exists: (string) -> boolean): string
	if string.sub(module, -5) == ".luau" then
		if exists(module) then
			return module
		end
	elseif exists(module .. ".luau") then
		return module .. ".luau"
	elseif exists(module .. "/init.luau") then
		return module .. "/init.luau"
	end
	error("no module at " .. module, 0)
end

local function warn(...: unknown)
	local n = select("#", ...)
	local parts: { string } = table.create<<string>>(n)
	for i = 1, n do
		parts[i] = tostring((select(i, ...)))
	end
	print("[warn] " .. table.concat(parts, " "))
end

local function new(options: Options?): Loader
	local settings: Options = options or {}
	local sources: { [string]: string }, prefetched: { [string]: boolean } = {}, {}
	local files: Files = settings.files
		or {
			exists = function(path: string): boolean
				return sources[path] ~= nil or fs.exists(path)
			end,
			readFile = function(path: string): string
				return sources[path] or fs.readFileToString(path)
			end,
		}
	local function prefetch(directory: string)
		if settings.files ~= nil or directory == "" or directory == "." or prefetched[directory] then
			return
		end
		prefetched[directory] = true
		local listed, entries = pcall(fs.listDirectory, directory)
		if not listed then
			return
		end
		for _, entry in entries do
			local child = directory .. "/" .. entry.name
			if entry.type == "dir" and string.sub(entry.name, 1, 1) ~= "." then
				prefetch(child)
			elseif entry.type == "file" and string.sub(entry.name, -5) == ".luau" then
				sources[child] = fs.readFileToString(child)
			end
		end
	end
	local aliases: { [string]: string } = settings.aliases or {}
	local hostPaths: { string } = settings.hostPaths or {}
	local resolved: { [string]: string }, loaded: { [string]: unknown }, loading: { [string]: boolean } = {}, {}, {}
	local environments: { [unknown]: Environment } = {}
	setmetatable(environments, { __mode = "ks" })
	local defaults: Environment, supplied: Environment =
		{ warn = warn, typeof = Datatypes.typeof }, settings.globals or {}
	local globals: Environment = {}
	setmetatable(globals, {
		__index = function(_: Environment, name: string): unknown
			return if supplied[name] ~= nil
				then supplied[name]
				elseif defaults[name] ~= nil then defaults[name]
				else (_G)[name]
		end,
	})
	for name, value in _G do
		if supplied[name] == nil and defaults[name] == nil then
			rawset(globals, name, value)
		end
	end

	local function file(module: string): string
		local known = resolved[module]
		if known == nil then
			known = locate(module, files.exists)
			resolved[module] = known
		end
		return known
	end

	local function hosted(path: string): boolean
		for _, prefix in hostPaths do
			if string.sub(path, 1, #prefix) == prefix then
				return true
			end
		end
		return false
	end

	local function import(path: string): unknown
		if loading[path] then
			error("a module requires itself through a cycle: " .. path, 0)
		end
		if loaded[path] ~= nil then
			return loaded[path]
		end
		local isInit = string.sub(path, -10) == "/init.luau"
		local module = if isInit or path == "init.luau" then parent(path) else string.sub(path, 1, -6)
		if hosted(path) then
			local value = assert(settings.requireHost, "a loader with hostPaths needs requireHost")(module)
			loaded[path] = value
			return value
		end
		prefetch(parent(path))
		local directory = if isInit then parent(module) else parent(path)
		local environment: Environment = {}
		setmetatable(environment, { __index = globals })
		environment.require = function(target: string | Reference): unknown
			if type(target) == "table" then
				return import(file(normalize(target.modulePath)))
			end
			if string.sub(target, 1, 5) == "@std/" or string.sub(target, 1, 6) == "@lute/" then
				return requireRuntime(target)
			elseif string.sub(target, 1, 6) == "@self/" then
				return import(file(normalize(join(module, string.sub(target, 7)))))
			elseif string.sub(target, 1, 1) == "@" then
				local requested, matched: string? = string.sub(target, 2), nil
				for alias in aliases do
					if
						#alias > 0
						and (matched == nil or #alias > #matched)
						and (requested == alias or string.sub(requested, 1, #alias + 1) == alias .. "/")
					then
						matched = alias
					end
				end
				assert(matched ~= nil, `{path} requires an unknown alias: {target}`)
				return import(file(normalize(join(assert(aliases[matched]), string.sub(requested, #matched + 2)))))
			end
			assert(
				string.sub(target, 1, 2) == "./" or string.sub(target, 1, 3) == "../",
				`{path} requires an unsupported path: {target}`
			)
			return import(file(normalize(join(directory, target))))
		end
		environment.getfenv = function(target: unknown): Environment
			return if type(target) == "function" then environments[target] or environment else environment
		end
		loading[path] = true
		local ok, value = pcall(function(): unknown
			local source = files.readFile(path)
			if settings.transform ~= nil then
				source = settings.transform(path, source)
			end
			local result: unknown =
				Chunk.load(source, { name = "./" .. path, environment = environment, injectGlobals = false })()
			return result
		end)
		loading[path] = nil
		if not ok then
			error(value, 0)
		end
		if type(value) == "function" then
			environments[value] = environment
		end
		loaded[path] = value
		return value
	end

	local function reference(path: string): Reference
		local made: Reference = { modulePath = path }
		setmetatable(made, {
			__index = function(_: Reference, child: string): Reference
				return reference(path .. "/" .. child)
			end,
		})
		return made
	end

	return {
		require = function(path: string): unknown
			return import(file(normalize(path)))
		end,
		reference = reference,
	}
end

return { new = new }
