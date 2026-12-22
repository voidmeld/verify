--!strict
--!nolint DeprecatedApi

local Vm = require "./value"

export type Rect = { read x: number, read y: number, read width: number, read height: number }
export type Seen = {
	read rect: Rect,
	read shown: Rect?,
	read visible: boolean,
	read enabled: boolean,
	read scroll: Rect?,
}
export type Target = {
	read see: () -> Seen?,
	read reaches: (at: { x: number, y: number }) -> boolean,
}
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
	local callback = Vm.value(read(object, method))
	if type(callback) ~= "function" then
		error("a GUI target needs an object with " .. method, 0)
	end
	return (callback(object, ...))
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
	if right <= x or bottom <= y then
		return nil
	end
	return { x = x, y = y, width = right - x, height = bottom - y }
end

local function sinks(object: unknown): boolean
	return read(object, "Interactable") ~= false
		and (read(object, "Active") == true or isA(object, "GuiButton") or isA(object, "TextBox"))
end

local function of(find: () -> unknown, services: Services): Target
	local function inset(): (number, number)
		return pair(call(services.guiService, "GetGuiInset"), "GuiService:GetGuiInset()")
	end
	local function rectOf(object: unknown): Rect
		local x, y = pair(read(object, "AbsolutePosition"), "AbsolutePosition")
		local width, height = pair(read(object, "AbsoluteSize"), "AbsoluteSize")
		local left, top = inset()
		return { x = x + left, y = y + top, width = width, height = height }
	end
	local function see(): Seen?
		local object = find()
		if object == nil then
			return nil
		end
		local rect = rectOf(object)
		local shown: Rect? = rect
		local scroll: Rect? = nil
		local visible, enabled = true, not isA(object, "GuiButton") or read(object, "Active") ~= false
		local current = object
		while current ~= nil do
			if isA(current, "GuiObject") then
				visible = visible and read(current, "Visible") == true
				enabled = enabled and read(current, "Interactable") ~= false
				if current ~= object and read(current, "ClipsDescendants") == true then
					shown = intersect(shown, rectOf(current))
				end
				if current ~= object and scroll == nil and isA(current, "ScrollingFrame") then
					scroll = if read(current, "ScrollingEnabled") == true then rectOf(current) else nil
				end
			elseif isA(current, "LayerCollector") then
				visible = visible and read(current, "Enabled") ~= false
				shown = intersect(shown, rectOf(current))
				return { rect = rect, shown = shown, visible = visible, enabled = enabled, scroll = scroll }
			end
			current = read(current, "Parent")
		end
		return nil
	end
	local function reaches(at: { x: number, y: number }): boolean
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
	end
	return { see = see, reaches = reaches }
end

return table.freeze { of = of }
