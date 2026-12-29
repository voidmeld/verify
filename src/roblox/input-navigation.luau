--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
type Instance = Environment.Instance
local Index = require "./input-index"

export type Direction = { x: number, y: number, name: string }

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
	local function selectable(object: Instance, memo: { [Instance]: boolean }?): boolean
		return object:IsA "GuiObject" and read(object, "Selectable") == true and navigable(object, memo)
	end
	local function onScreen(object: Instance): boolean
		local at, size = Values.vector(read(object, "AbsolutePosition")), Values.vector(read(object, "AbsoluteSize"))
		local l, t, r, b = at.X, at.Y, at.X + size.X, at.Y + size.Y
		local parent = object.Parent
		while parent and parent ~= gui do
			if parent:IsA "ScreenGui" or parent:IsA "GuiObject" and read(parent, "ClipsDescendants") == true then
				local o, e =
					Values.vector(read(parent, "AbsolutePosition")), Values.vector(read(parent, "AbsoluteSize"))
				l = math.max(l, o.X)
				t = math.max(t, o.Y)
				r = math.min(r, o.X + e.X)
				b = math.min(b, o.Y + e.Y)
			end
			parent = parent.Parent
		end
		return r > l and b > t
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
	local function nearest(from: Instance, scope: Instance, dir: { x: number, y: number }): Instance?
		local origin, extent = Values.vector(read(from, "AbsolutePosition")), Values.vector(read(from, "AbsoluteSize"))
		local x, y = origin.X + extent.X / 2, origin.Y + extent.Y / 2
		local best: Instance?, bestScore, bestBeam, eligible: { [Instance]: boolean } = nil, math.huge, false, {}
		for _, c in Index.under(env, scope, "GuiObject") do
			if c ~= from and not from:IsDescendantOf(c) and selectable(c, eligible) then
				local at, size = Values.vector(read(c, "AbsolutePosition")), Values.vector(read(c, "AbsoluteSize"))
				local dx, dy = at.X + size.X / 2 - x, at.Y + size.Y / 2 - y
				local along = dx * dir.x + dy * dir.y
				local beam = if dir.x ~= 0
					then math.max(origin.Y, at.Y) < math.min(origin.Y + extent.Y, at.Y + size.Y)
					else math.max(origin.X, at.X) < math.min(origin.X + extent.X, at.X + size.X)
				local score = along + (if beam then 0 else 2 * math.abs(dx * dir.y - dy * dir.x))
				if along > 0 and (beam and not bestBeam or beam == bestBeam and score < bestScore) then
					best, bestScore, bestBeam = c, score, beam
				end
			end
		end
		return best
	end
	local function navigate(from: Instance, dir: Direction): Instance?
		local named = read(from, "NextSelection" .. dir.name)
		if Environment.isInstance(named) then
			local target = Environment.assertInstance(named)
			if selectable(target) then
				return target
			end
		end
		local group = groupOf(from)
		while group do
			local found = nearest(from, group, dir)
			if found then
				return found
			end
			if tostring(read(group, "SelectionBehavior" .. dir.name)) == "Enum.SelectionBehavior.Stop" then
				return nil
			end
			group = groupOf(group)
		end
		return nearest(from, gui, dir)
	end
	local function selectIn(self: Instance, scope: Instance)
		local chosen: Instance?, order = nil, math.huge
		for _, object in Index.under(env, scope, "GuiObject") do
			if selectable(object) and onScreen(object) then
				local o = Values.number(read(object, "SelectionOrder"))
				if o < order then
					chosen, order = object, o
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
