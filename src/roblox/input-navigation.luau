--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
type Instance = Environment.Instance
local Index = require "./input-index"
local function attach(env: Environment.Environment, gui: Instance, read: (Instance, string) -> unknown)
	local function navigable(object: Instance, memo: { [Instance]: boolean }?): boolean
		if object == gui then
			return true
		end
		local known = if memo then memo[object] else nil
		if known ~= nil then
			return known
		end
		local parent = env.parentOf(object)
		local result = parent ~= nil
			and (not object:IsA "GuiObject" or read(object, "Visible") ~= false and read(object, "Interactable") ~= false)
			and (not object:IsA "LayerCollector" or read(object, "Enabled") ~= false)
			and navigable(parent, memo)
		if memo then
			memo[object] = result
		end
		return result
	end
	local function selectable(object: Instance): boolean
		return object:IsA "GuiObject" and read(object, "Selectable") == true and navigable(object, nil)
	end
	local function onScreen(object: Instance): boolean
		local at = Values.vector(read(object, "AbsolutePosition"))
		local size = Values.vector(read(object, "AbsoluteSize"))
		local left, top, right, bottom = at.X, at.Y, at.X + size.X, at.Y + size.Y
		local parent = object.Parent
		while parent and parent ~= gui do
			if parent:IsA "ScreenGui" or parent:IsA "GuiObject" and read(parent, "ClipsDescendants") == true then
				local origin = Values.vector(read(parent, "AbsolutePosition"))
				local extent = Values.vector(read(parent, "AbsoluteSize"))
				left = math.max(left, origin.X)
				top = math.max(top, origin.Y)
				right = math.min(right, origin.X + extent.X)
				bottom = math.min(bottom, origin.Y + extent.Y)
			end
			parent = parent.Parent
		end
		return right > left and bottom > top
	end
	local function groupOf(object: Instance): Instance?
		local current = object.Parent
		while current and current ~= gui do
			if current:IsA "GuiBase2d" and read(current, "SelectionGroup") == true then
				return current
			end
			current = current.Parent
		end
		return nil
	end
	local function nearest(from: Instance, scope: Instance, direction: { x: number, y: number }): Instance?
		local origin = Values.vector(read(from, "AbsolutePosition"))
		local extent = Values.vector(read(from, "AbsoluteSize"))
		local x, y = origin.X + extent.X / 2, origin.Y + extent.Y / 2
		local best: Instance? = nil
		local bestScore = math.huge
		local bestBeam = false
		local eligible: { [Instance]: boolean } = {}
		for _, candidate in Index.under(env, scope, "GuiObject") do
			if
				candidate ~= from
				and not from:IsDescendantOf(candidate)
				and candidate:IsA "GuiObject"
				and read(candidate, "Selectable") == true
				and navigable(candidate, eligible)
			then
				local at = Values.vector(read(candidate, "AbsolutePosition"))
				local size = Values.vector(read(candidate, "AbsoluteSize"))
				local dx, dy = at.X + size.X / 2 - x, at.Y + size.Y / 2 - y
				local along = dx * direction.x + dy * direction.y
				local beam = if direction.x ~= 0
					then math.max(origin.Y, at.Y) < math.min(origin.Y + extent.Y, at.Y + size.Y)
					else math.max(origin.X, at.X) < math.min(origin.X + extent.X, at.X + size.X)
				local score = along + (if beam then 0 else 2 * math.abs(dx * direction.y - dy * direction.x))
				if along > 0 and (beam and not bestBeam or beam == bestBeam and score < bestScore) then
					best, bestScore, bestBeam = candidate, score, beam
				end
			end
		end
		return best
	end
	local function navigate(from: Instance, direction: { x: number, y: number, name: string }): Instance?
		local named = read(from, "NextSelection" .. direction.name)
		if Environment.isInstance(named) then
			local target = Environment.assertInstance(named)
			if selectable(target) then
				return target
			end
		end
		local group = groupOf(from)
		while group do
			local found = nearest(from, group, direction)
			if found then
				return found
			end
			if tostring(read(group, "SelectionBehavior" .. direction.name)) == "Enum.SelectionBehavior.Stop" then
				return nil
			end
			group = groupOf(group)
		end
		return nearest(from, gui, direction)
	end
	local function selectIn(self: Instance, scope: Instance)
		local chosen: Instance? = nil
		local order = math.huge
		for _, object in Index.under(env, scope, "GuiObject") do
			if selectable(object) and onScreen(object) then
				local candidateOrder = Values.number(read(object, "SelectionOrder"))
				if candidateOrder < order then
					chosen, order = object, candidateOrder
				end
			end
		end
		if chosen then
			env.publish(self, "SelectedObject", chosen)
		end
	end
	return { navigate = navigate, selectIn = selectIn }
end
return { attach = attach }
