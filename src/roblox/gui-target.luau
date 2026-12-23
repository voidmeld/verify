--!strict
--!nolint DeprecatedApi

local Control = require "../core/control-target"
local Vm = require "./value"

type Point = Control.Point
type Rect = Control.Rect
type Seen = Control.Seen
type Target = Control.Target
export type Services = { read playerGui: unknown, read guiService: unknown }

local lookup = Vm.value(function(object: { [string]: unknown }, key: string): unknown
	return object[key]
end)
assert(type(lookup) == "function")

local function read(object: unknown, key: string): unknown
	local ok, value = pcall(lookup, object, key)
	return if ok then value else nil
end
local function call(object: unknown, method: string, ...: unknown): unknown
	local cb = Vm.value(read(object, method))
	if type(cb) ~= "function" then
		error("a GUI target needs an object with " .. method, 0)
	end
	return (cb(object, ...))
end
local function isA(object: unknown, class: string): boolean
	return call(object, "IsA", class) == true
end
local function pair(value: unknown, label: string): (number, number)
	local x, y = read(value, "X"), read(value, "Y")
	if type(x) ~= "number" or type(y) ~= "number" then
		error(label .. " is not a Vector2", 0)
	end
	return x, y
end
local function intersect(a: Rect?, b: Rect): Rect?
	if a == nil then
		return nil
	end
	local x, y = math.max(a.x, b.x), math.max(a.y, b.y)
	local right, bottom = math.min(a.x + a.width, b.x + b.width), math.min(a.y + a.height, b.y + b.height)
	return if right <= x or bottom <= y then nil else { x = x, y = y, width = right - x, height = bottom - y }
end
local function sinks(object: unknown): boolean
	return read(object, "Interactable") ~= false
		and (read(object, "Active") == true or isA(object, "GuiButton") or isA(object, "TextBox"))
end

local function of(find: () -> unknown, services: Services): Target
	local function inset(): (number, number)
		return pair(call(services.guiService, "GetGuiInset"), "GuiService:GetGuiInset()")
	end
	local function rectOf(object: unknown, left: number, top: number): Rect
		local x, y = pair(read(object, "AbsolutePosition"), "AbsolutePosition")
		local width, height = pair(read(object, "AbsoluteSize"), "AbsoluteSize")
		return { x = x + left, y = y + top, width = width, height = height }
	end
	return {
		see = function(): Seen?
			local object = find()
			if object == nil then
				return nil
			end
			local left, top = inset()
			local rect = rectOf(object, left, top)
			local shown: Rect?, scroll: Rect?, cur = rect, nil, object
			local visible, enabled = true, not isA(object, "GuiButton") or read(object, "Active") ~= false
			while cur ~= nil do
				if isA(cur, "GuiObject") then
					visible = visible and read(cur, "Visible") == true
					enabled = enabled and read(cur, "Interactable") ~= false
					if cur ~= object and read(cur, "ClipsDescendants") == true then
						shown = intersect(shown, rectOf(cur, left, top))
					end
					if cur ~= object and scroll == nil and isA(cur, "ScrollingFrame") then
						scroll = if read(cur, "ScrollingEnabled") == true then rectOf(cur, left, top) else nil
					end
				elseif isA(cur, "LayerCollector") then
					visible = visible and read(cur, "Enabled") ~= false
					return {
						rect = rect,
						shown = intersect(shown, rectOf(cur, left, top)),
						visible = visible,
						enabled = enabled,
						scroll = scroll,
					}
				end
				cur = read(cur, "Parent")
			end
			return nil
		end,
		reaches = function(at: Point): boolean
			local object = find()
			if object == nil then
				return false
			end
			local left, top = inset()
			local found = call(services.playerGui, "GetGuiObjectsAtPosition", at.x - left, at.y - top)
			if type(found) ~= "table" then
				error("GetGuiObjectsAtPosition returned no list", 0)
			end
			for _, hit in found do
				if hit == object then
					return true
				elseif sinks(hit) then
					return false
				end
			end
			return false
		end,
	}
end

return table.freeze { of = of }
