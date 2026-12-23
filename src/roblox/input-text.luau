--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
type Instance = Environment.Instance
type Position = { X: number, Y: number }

local function attach(
	env: Environment.Environment,
	gui: Instance,
	service: Instance,
	read: (Instance, string) -> unknown,
	button: (Instance) -> boolean,
	insetOf: () -> Position,
	unsupported: (string) -> never
)
	local function focusedBox(): Instance?
		if type(service.GetFocusedTextBox) ~= "function" then
			return nil
		end
		local found = env.method(service, "GetFocusedTextBox")(service)
		if found == nil then
			return nil
		end
		local instance = Environment.assertInstance(found)
		return if env.isAlive(instance) then instance else nil
	end
	local function textTarget(objects: { Instance }): Instance?
		for _, object in objects do
			if object:IsA "TextBox" then
				return object
			elseif button(object) then
				return nil
			end
		end
		return nil
	end
	local function textCursor(box: Instance, at: Position): number
		local value = tostring(box.Text)
		if value == "" or focusedBox() ~= box and read(box, "ClearTextOnFocus") == true then
			return 1
		end
		if read(box, "TextWrapped") == true or read(box, "TextScaled") == true or value:find "\n" then
			unsupported "wrapped TextBox click placement"
		end
		local scale, ancestor: Instance? = 1, box
		while ancestor and ancestor ~= gui do
			if ancestor:IsA "GuiObject" and read(ancestor, "Rotation") ~= 0 then
				unsupported "rotated TextBox click placement"
			end
			local scaler = ancestor:FindFirstChildWhichIsA "UIScale"
			if scaler then
				scale *= Values.number(read(scaler, "Scale"))
			end
			ancestor = ancestor.Parent
		end
		local pos, size, bounds =
			Values.vector(read(box, "AbsolutePosition")),
			Values.vector(read(box, "AbsoluteSize")),
			Values.vector(read(box, "TextBounds"))
		local padding = box:FindFirstChildWhichIsA "UIPadding"
		local function inset(prop: string): number
			if padding == nil then
				return 0
			end
			local unit = Values.dimension(read(padding, prop))
			return unit.Scale * size.X + unit.Offset * scale
		end
		local left, right = inset "PaddingLeft", inset "PaddingRight"
		local align, room = tostring(read(box, "TextXAlignment")):match "([^%.]+)$", size.X - left - right
		local start = pos.X
			+ left
			+ (if align == "Right" then room - bounds.X elseif align == "Center" then (room - bounds.X) / 2 else 0)
		local x = at.X - insetOf().X
		if x >= start + bounds.X then
			return #value + 1
		elseif x <= start and focusedBox() == box then
			return 1
		end
		return unsupported "TextBox click placement inside existing text"
	end
	local function focus(clicked: Instance?, object: Instance, allowReadOnly: boolean?)
		local box = focusedBox()
		if box and box ~= clicked then
			env.method(box, "ReleaseFocus")(box, false, object)
		end
		if
			clicked
			and clicked:IsA "TextBox"
			and (allowReadOnly == true or read(clicked, "TextEditable") ~= false)
			and box ~= clicked
		then
			env.method(clicked, "CaptureFocus")(clicked)
		end
	end
	local function editRange(box: Instance, value: string): (number, number)
		local cursor, sel = box.CursorPosition, box.SelectionStart
		local at = if type(cursor) == "number" and cursor >= 1 and cursor <= #value + 1 then cursor else #value + 1
		if type(sel) == "number" and sel >= 1 then
			local start = math.clamp(sel, 1, #value + 1)
			return math.min(at, start), math.max(at, start)
		end
		return at, at
	end
	local function deliverText(value: string)
		local box = focusedBox()
		if box == nil then
			unsupported "text input without a focused TextBox"
		end
		local target = Environment.assertInstance(box)
		if read(target, "TextEditable") == false then
			return
		end
		local current = tostring(target.Text)
		local start, finish = editRange(target, current)
		target.Text = current:sub(1, start - 1) .. value .. current:sub(finish)
		env.poke(target, "CursorPosition", start + #value)
		env.poke(target, "SelectionStart", -1)
	end
	return {
		focused = focusedBox,
		target = textTarget,
		cursor = textCursor,
		focus = focus,
		range = editRange,
		deliver = deliverText,
	}
end

return { attach = attach }
