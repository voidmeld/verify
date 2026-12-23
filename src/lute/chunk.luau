--!strict

local luau = require "@lute/luau"
local VM = require "../roblox/value"

export type Options = { name: string?, environment: { [string]: unknown }?, injectGlobals: boolean? }

local loadBytecode: (luau.Bytecode, string, { [string]: unknown }?) -> (...unknown) -> ...VM.Value = luau.load
local compiled: { [string]: luau.Bytecode } = {}

local function environmentFor(options: Options): { [string]: unknown }
	local supplied = options.environment or {}
	if options.injectGlobals == false then
		return supplied
	end
	local env: { [string]: unknown } = {}
	setmetatable(env, {
		__index = function(_: unknown, key: string): unknown
			return if supplied[key] ~= nil then supplied[key] else (_G)[key]
		end,
	})
	return env
end

local function load(source: string, options: Options?): (...unknown) -> ...VM.Value
	local s: Options = options or {}
	local bc = compiled[source]
	if bc == nil then
		bc = luau.compile(source)
		compiled[source] = bc
	end
	return loadBytecode(bc, "@" .. (s.name or "chunk"), environmentFor(s))
end

local function check(source: string, name: string?): (boolean, string?)
	local ok, problem = pcall(luau.load, luau.compile(source), "@" .. (name or "chunk"), {})
	return ok, if ok then nil else tostring(problem)
end

return { load = load, check = check }
