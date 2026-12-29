--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"

local ENGINE_MOUNTABLE: { [string]: boolean } = {
	["src/bdd.luau"] = true,
	["src/consumer"] = true,
	["src/core"] = true,
	["src/roblox"] = true,
	["src/scenario"] = true,
	["src/simulated-players.luau"] = true,
}

local LUTE_ONLY = "src/lute"

local ENTRY_POINTS = {
	"src/core/init.luau",
	"src/bdd.luau",
	"src/roblox/init.luau",
	"src/consumer/init.luau",
	"src/scenario/init.luau",
	"src/simulated-players.luau",
}

local function isInit(path: string): boolean
	return string.match(path, "/init%.luau$") ~= nil
end

local function ascend(path: string): string
	local parent = string.match(path, "^(.*)/[^/]+$")
	return if parent ~= nil then parent else ""
end

local function join(base: string, tail: string): string
	return if base == "" then tail else base .. "/" .. tail
end

type Site = { path: string, request: string }

local function collect(root: string): { Site }
	local found: { Site } = {}
	local function walk(directory: string)
		local entries = fs.listDirectory(directory)
		table.sort(entries, function(left, right)
			assert(type(left.name) == "string" and type(right.name) == "string")
			return left.name < right.name
		end)
		for _, entry in entries do
			local child = directory .. "/" .. entry.name
			if entry.type == "dir" then
				walk(child)
			elseif string.match(entry.name, "%.luau$") ~= nil then
				local source = fs.readFileToString(child)
				for _, pattern in { 'require%s*"([^"]+)"', 'require%s*%(%s*"([^"]+)"' } do
					for request in string.gmatch(source, pattern) do
						table.insert(found, { path = child, request = request })
					end
				end
			end
		end
	end
	walk(root)
	return found
end

local function resolve(path: string, request: string): string?
	local base: string
	local tail: string
	local selfTail = string.match(request, "^@self/(.+)$")
	if selfTail ~= nil then
		base = ascend(path)
		tail = selfTail
	elseif string.match(request, "^%.%.?/") ~= nil then
		base = if isInit(path) then ascend(ascend(path)) else ascend(path)
		tail = request
		while true do
			local up = string.match(tail, "^%.%./(.+)$")
			if up == nil then
				break
			end
			base = ascend(base)
			tail = up
		end
		local here = string.match(tail, "^%./(.+)$")
		if here ~= nil then
			tail = here
		end
	else
		return nil
	end
	local candidate = join(base, tail)
	if fs.exists(candidate .. ".luau") then
		return candidate .. ".luau"
	end
	return if fs.exists(candidate .. "/init.luau") then candidate else nil
end

local function packageOf(path: string): string
	local package = string.match(path, "^(src/[^/]+)")
	return if package ~= nil then package else path
end

local function offences(refused: (site: Site) -> boolean): { string }
	local found: { string } = {}
	for _, site in collect "src" do
		if ENGINE_MOUNTABLE[packageOf(site.path)] and refused(site) then
			table.insert(found, site.path .. " requires " .. site.request)
		end
	end
	return found
end

describe("module graph host neutrality", function()
	it("engine-mountable packages name no alias other than @self", function()
		expect(offences(function(site)
			return string.sub(site.request, 1, 1) == "@" and string.match(site.request, "^@self/") == nil
		end)):toEqual {}
	end)

	it("directory modules reach outward only through @self children", function()
		expect(offences(function(site)
			return isInit(site.path) and string.match(site.request, "^@self/") == nil
		end)):toEqual {}
	end)

	it("every engine-mountable require resolves to a real module", function()
		expect(offences(function(site)
			return resolve(site.path, site.request) == nil
		end)):toEqual {}
	end)
	it("the engine-mountable closure never escapes into a host-bound package", function()
		local escapes: { string } = {}
		local seen: { [string]: boolean } = {}
		local queue: { string } = {}
		for _, entry in ENTRY_POINTS do
			table.insert(queue, entry)
			seen[entry] = true
		end
		local sites = collect "src"
		while #queue > 0 do
			local path = table.remove(queue)
			for _, site in sites do
				if site.path ~= path then
					continue
				end
				local target = resolve(site.path, site.request)
				if target == nil then
					continue
				end
				local file = if string.match(target, "%.luau$") ~= nil then target else target .. "/init.luau"
				if not ENGINE_MOUNTABLE[packageOf(file)] then
					table.insert(escapes, site.path .. " reaches " .. file)
					continue
				end
				if not seen[file] then
					seen[file] = true
					table.insert(queue, file)
				end
			end
		end
		expect(escapes):toEqual {}
	end)

	it("the excluded package is excluded for a stated host reason", function()
		expect(ENGINE_MOUNTABLE[LUTE_ONLY] == true):toEqual(false)
		local named = false
		for _, site in collect(LUTE_ONLY) do
			if string.match(site.request, "^@std/") ~= nil then
				named = true
			end
		end
		expect(named):toEqual(true)
	end)
end)

return nil
