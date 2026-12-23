--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
local Float = require "./datatypes/float"

type Instance = Environment.Instance

local function shift(start: number, width: number, edge: number, length: number): number
	if width > length then
		return if start >= edge + length then width elseif start + width <= edge then -width else 0
	end
	return if start < edge then start - edge else math.max(0, Float.f32(start + width) - edge - length)
end

local function attach(
	environment: Environment.Environment,
	read: (Instance, string) -> unknown,
	vector: (number, number) -> unknown,
	measured: (Instance) -> boolean,
	refresh: () -> ()
)
	local connections: { [Instance]: Environment.Connection } = {}
	local closed = false
	local function reveal(service: Instance)
		local selected = environment.propertyOf(service, "SelectedObject")
		if not Environment.isInstance(selected) then
			return
		end
		local target = Environment.assertInstance(selected)
		if not measured(target) then
			return
		end
		local parent, changed = target.Parent, false
		while parent do
			if parent:IsA "ScrollingFrame" and read(parent, "ScrollingEnabled") ~= false and measured(parent) then
				local at, sz =
					Values.vector(read(target, "AbsolutePosition")), Values.vector(read(target, "AbsoluteSize"))
				local origin, window =
					Values.vector(read(parent, "AbsolutePosition")), Values.vector(read(parent, "AbsoluteWindowSize"))
				local canvas, extent =
					Values.vector(read(parent, "AbsoluteCanvasSize")), Values.vector(read(parent, "AbsoluteSize"))
				local pos = Values.vector(read(parent, "CanvasPosition"))
				local visX = if Values.enumName(read(parent, "VerticalScrollBarInset"), "ScrollBarInset") == "None"
					then extent.X
					else window.X
				local visY = if Values.enumName(read(parent, "HorizontalScrollBarInset"), "ScrollBarInset")
						== "None"
					then extent.Y
					else window.Y
				local nextX = math.clamp(
					Float.f32(pos.X + shift(at.X, sz.X, origin.X, window.X)),
					0,
					math.max(0, canvas.X - visX)
				)
				local nextY = math.clamp(
					Float.f32(pos.Y + shift(at.Y, sz.Y, origin.Y, window.Y)),
					0,
					math.max(0, canvas.Y - visY)
				)
				if nextX ~= pos.X or nextY ~= pos.Y then
					changed = true
					environment.poke(parent, "CanvasPosition", vector(nextX, nextY))
				end
			end
			parent = parent.Parent
		end
		if changed then
			refresh()
		end
	end
	local function watch(object: Instance)
		if not closed and object:IsA "GuiService" and connections[object] == nil then
			connections[object] = environment.connectFirst(object:GetPropertyChangedSignal "SelectedObject", function()
				reveal(object)
			end)
		end
	end
	local created = environment.onCreate(function(object)
		if Environment.isInstance(object) then
			watch(Environment.assertInstance(object))
		end
	end)
	return {
		watch = function(root: Instance)
			local game = if root:IsA "DataModel" then root else root:FindFirstAncestorWhichIsA "DataModel"
			local service = if game then game:FindFirstChildOfClass "GuiService" else nil
			if service then
				watch(service)
			end
		end,
		close = function()
			closed = true
			created:Disconnect()
			for _, connection in connections do
				connection:Disconnect()
			end
			table.clear(connections)
		end,
	}
end

return { attach = attach }
