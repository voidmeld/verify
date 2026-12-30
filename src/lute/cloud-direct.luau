--!strict

local Core = require "../core"
local Gate = require "../gate"
local fs = require "@std/fs"
local Bundle = require "./cloud-bundle"
local Planner = require "./cloud-plan"

local Direct = {}
type Scan = { children: { string }, problem: string? }

local function measured(seconds: number, bytes: number, name: string)
	assert(seconds >= 0 and seconds < math.huge and Planner.natural(bytes), "invalid cloud measurement " .. name)
end

function Direct.portable(build: Bundle.Options, paths: { string }): Planner.Portability
	Bundle.safe(build.src)
	local scans: { [string]: Scan }, verified: { [string]: boolean } = {}, {}
	local function scan(path: string): Scan
		local found: Scan = scans[path] or { children = {} }
		if not scans[path] then
			scans[path] = found
			local ok, problem = pcall(function()
				Bundle.safe(path)
				local source = fs.readFileToString(path)
				for _, target in Bundle.imports(build, path, source) do
					table.insert(found.children, Bundle.resolve(build, path, target))
				end
				local extra = if build.extra then build.extra(path, source) else {}
				table.move(extra, 1, #extra, #found.children + 1, found.children)
			end)
			found.problem = if ok then nil else tostring(problem)
		end
		return found
	end
	local function visit(path: string, closure: { [string]: boolean }): string?
		if verified[path] or closure[path] or not path:match "%.luau$" then
			return nil
		end
		closure[path] = true
		local found = scan(path)
		for _, child in found.children do
			local problem = visit(child, closure)
			if problem then
				found.children, found.problem = {}, problem
				break
			end
		end
		return found.problem
	end
	local result: Planner.Portability = { portable = {}, hostOnly = {} }
	for _, path in paths do
		local closure: { [string]: boolean } = {}
		local problem = if path:match "%.luau$" then visit(path, closure) else "expected a Luau spec"
		if problem then
			result.hostOnly[path] = problem
		else
			table.insert(result.portable, path)
			for name in closure do
				verified[name] = true
			end
		end
	end
	return result
end

function Direct.readTimings(text: string): Planner.Timings
	local timings: Planner.Timings = {}
	for line in text:gmatch "[^\n]+" do
		local path, first, second = line:match "^([^%c]+)\t([%d%.]+)\t(%d+)$"
		local seconds, bytes = tonumber(first), tonumber(second)
		assert(path and seconds and bytes and not timings[path], "invalid cloud timing record: " .. line)
		measured(seconds, bytes, path)
		timings[path] = { seconds = seconds, bytes = bytes }
	end
	return timings
end

function Direct.serializeTimings(timings: Planner.Timings): string
	local lines: { string } = {}
	for path, timing in timings do
		assert(path:match "^[^%c]+$", "invalid cloud timing path")
		measured(timing.seconds, timing.bytes, path)
		table.insert(lines, ("%s\t%.3f\t%d\n"):format(path, math.ceil(timing.seconds * 1000) / 1000, timing.bytes))
	end
	table.sort(lines)
	return table.concat(lines)
end

function Direct.group(id: string, spec: string, seconds: number, bytes: number): Planner.Group
	assert(id ~= "" and spec ~= "", "expected a cloud group ID and spec")
	measured(seconds, bytes, id)
	return { id = id, paths = { spec }, proof = { source = "", ids = "", seconds = seconds, bytes = bytes } }
end

function Direct.select(
	producers: { Gate.ProducerDraft },
	timings: Planner.Timings,
	defaults: Planner.Timing,
	predicate: ((string) -> boolean)?
): { Planner.Group }
	measured(defaults.seconds, defaults.bytes, "defaults")
	local groups: { Planner.Group } = {}
	for _, item in Planner.eligible(producers, {}) do
		local spec = item.paths[1]
		if predicate == nil or predicate(spec) then
			local timing = timings[spec] or defaults
			table.insert(groups, Direct.group(item.id, spec, timing.seconds, timing.bytes))
		end
	end
	return groups
end

function Direct.mismatch(group: Planner.Group, report: Core.Report): string?
	if group.proof.ids ~= "" then
		local same = Planner.signature(report, false) == group.proof.ids
		return if same then nil else "unexpected cloud cases for " .. group.id
	elseif group.journey ~= nil or group.cases ~= nil or #group.paths ~= 1 then
		return "cloud-direct requires a whole spec for " .. group.id
	end
	local spec, seen: { [string]: boolean } = group.paths[1], {}
	local prefix = spec .. "::"
	for _, row in report.results do
		if row.source ~= spec or row.id:sub(1, #prefix) ~= prefix then
			return `foreign cloud case {row.id} for {group.id}`
		elseif seen[row.id] then
			return `duplicate cloud case {row.id} for {group.id}`
		end
		seen[row.id] = true
	end
	return nil
end

return Direct
