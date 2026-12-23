--!strict

local Environment = require "./environment"

type Instance = Environment.Instance
type Segment = { className: string?, name: string?, tags: { string }, state: string? }
export type Branch = { segments: { Segment }, relations: { string }, phantom: string? }
export type Selector = { Branch }
type Probe =
	{ read isA: (Instance, string) -> boolean, parentOf: (Instance) -> Instance?, nameOf: (Instance) -> string }

local STATES: { [string]: boolean } = { Idle = true, Hover = true, Press = true, NonInteractable = true }

local function unsupported(selector: string): never
	error("unsupported_ui_style: selector " .. selector, 0)
end

local function parse(selector: string): Selector
	local branches: Selector = {}
	for _, text in string.split(selector, ",") do
		local source = string.match(text, "^%s*(.-)%s*$") or ""
		local branch: Branch, position = { segments = {}, relations = {} }, 1
		while position <= #source do
			local segment: Segment = { tags = {} }
			local className = string.match(source:sub(position), "^([%a_][%w_]*)")
			if className then
				segment.className = className
				position += #className
			end
			while position <= #source do
				local prefix = source:sub(position, position)
				if prefix == ":" and source:sub(position + 1, position + 1) ~= ":" then
					local state = source:sub(position + 1):match "^([%a]+)"
					if state == nil or not STATES[state] or segment.state ~= nil then
						unsupported(selector)
					end
					segment.state = state
					position += #assert(state) + 1
				elseif prefix == "." or prefix == "#" then
					local name = source:sub(position + 1):match "^([%a_][%w_%-]*)"
					if name == nil then
						unsupported(selector)
					end
					if prefix == "." then
						table.insert(segment.tags, assert(name))
					elseif segment.name == nil then
						segment.name = name
					else
						unsupported(selector)
					end
					position += #assert(name) + 1
				else
					break
				end
			end
			if segment.className == nil and segment.name == nil and #segment.tags == 0 then
				unsupported(selector)
			end
			table.insert(branch.segments, segment)
			position += #(source:sub(position):match "^%s*" or "")
			if position > #source then
				break
			end
			if source:sub(position, position + 1) == "::" then
				local phantom = source:sub(position + 2):match "^([%a_][%w_]*)$"
				if phantom == nil then
					unsupported(selector)
				end
				branch.phantom = phantom
				position = #source + 1
			elseif source:sub(position, position) == ">" then
				local descendant = source:sub(position, position + 1) == ">>"
				table.insert(branch.relations, if descendant then "descendant" else "child")
				position += if descendant then 2 else 1
				position += #(source:sub(position):match "^%s*" or "")
				if position > #source then
					unsupported(selector)
				end
			else
				unsupported(selector)
			end
		end
		if #branch.segments == 0 then
			unsupported(selector)
		end
		table.insert(branches, branch)
	end
	return branches
end

local function nativeHasTag(object: Instance, tag: string): boolean
	return object:HasTag(tag)
end

local NATIVE: Probe = {
	isA = function(object: Instance, className: string): boolean
		return object:IsA(className)
	end,
	parentOf = function(object: Instance): Instance?
		return object.Parent
	end,
	nameOf = function(object: Instance): string
		local name: unknown = object.Name
		return if type(name) == "string" then name else ""
	end,
}

local function matches(
	branch: Branch,
	object: Instance,
	hasTag: ((Instance, string) -> boolean)?,
	probe: Probe?
): boolean
	local tagTest, view = hasTag or nativeHasTag, probe or NATIVE
	local function at(index: number, candidate: Instance): boolean
		local segment = branch.segments[index]
		if
			(segment.className and not view.isA(candidate, segment.className))
			or (segment.name and view.nameOf(candidate) ~= segment.name)
		then
			return false
		end
		for _, tag in segment.tags do
			if not tagTest(candidate, tag) then
				return false
			end
		end
		if
			segment.state
			and (not candidate:IsA "GuiObject" or tostring(candidate.GuiState) ~= "Enum.GuiState." .. segment.state)
		then
			return false
		end
		if index == 1 then
			return true
		end
		local parent = view.parentOf(candidate)
		while parent do
			if at(index - 1, parent) then
				return true
			end
			if branch.relations[index - 1] == "child" then
				return false
			end
			parent = view.parentOf(parent)
		end
		return false
	end
	return at(#branch.segments, object)
end

return { parse = parse, matches = matches }
