--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
local Style = require "./ui-style"
local Enum = require "./datatypes/enum"
local Datatypes = require "./datatypes"
local Hidden = require "./hidden-state"

type Instance = Environment.Instance
type Map = (Instance) -> Instance?

local function copyValues(values: { [string]: unknown }, map: Map): { [string]: unknown }
	local copy: { [string]: unknown } = {}
	for name, value in values do
		copy[name] = if Environment.isInstance(value) then map(Environment.assertInstance(value)) else value
	end
	return copy
end
local function copyInstances(values: { Instance }, map: Map): { Instance }
	local copy: { Instance } = {}
	for _, value in values do
		local mapped = map(value)
		if mapped then
			table.insert(copy, mapped)
		end
	end
	return copy
end
local attachProperties = Hidden.registry<<{ [string]: unknown }>>("style properties", copyValues)
local attachTransitions = Hidden.registry<<{ [string]: unknown }>>("style transitions", copyValues)
local attachDerives = Hidden.registry<<{ Instance }>>("style derives", copyInstances)
local attachPoints = Hidden.registry<<{ unknown }>>("path points", function(values: { unknown }): { unknown }
	return table.clone(values)
end)

export type Options = {
	measureText: (((text: string, size: number, font: Enum.EnumItem, bounds: Values.Vector) -> unknown) | false)?,
	measureBounds: (
		((parameters: Values.TextParameters, unwrappedWidth: number?) -> (unknown, ...Values.TextShape)) | false
	)?,
	measureLineHeight: ((Values.TextParameters, number, number) -> number)?,
	truncateBounds: ((
		parameters: Values.TextParameters,
		mode: string,
		lines: number,
		wrapped: boolean
	) -> (number?, ...number?))?,
	methods: { [string]: Environment.Method }?,
	validate: (((className: string, property: string) -> boolean) | false)?,
	selection: ("raise" | "ignore" | "native")?,
	requirePlayerGui: boolean?,
}
export type Rejection = { target: Instance, reason: string }
export type Controller = {
	focused: () -> Instance?,
	styled: (Instance, string) -> unknown,
	component: (Instance, string, string) -> unknown,
	step: () -> (),
	cached: (() -> ()) -> (),
	animating: (boolean?) -> boolean,
	rejectedSelections: () -> { Rejection },
	close: () -> (),
}
export type Selection = {
	validate: (className: string, property: string, value: unknown, operation: "set" | "poke") -> boolean?,
	rejected: { Rejection },
}

local function flagSet(names: string): { [string]: unknown }
	local out: { [string]: unknown } = {}
	for name in names:gmatch "%S+" do
		out[name] = true
	end
	return out
end

local classes: { [string]: Environment.ClassSpec } = {
	Instance = { methods = flagSet "GetStyled GetStyledPropertyChangedSignal" },
	TextBox = {
		super = "GuiObject",
		properties = { Text = "", ClearTextOnFocus = true },
		events = { "Focused", "FocusLost" },
		methods = flagSet "CaptureFocus ReleaseFocus IsFocused",
	},
	UserInputService = { super = "Instance", creatable = true, methods = flagSet "GetFocusedTextBox" },
	GuiService = {
		super = "Instance",
		creatable = true,
		properties = { SelectedObject = false },
		methods = flagSet "GetGuiInset",
	},
	TextService = { super = "Instance", creatable = true, methods = flagSet "GetTextSize GetTextBoundsAsync" },
	StyleRule = {
		super = "Instance",
		properties = { Selector = "", Priority = 0 },
		methods = flagSet "GetProperties SetProperties GetProperty SetProperty GetPropertyTransitions SetPropertyTransitions SetPropertyTransition GetDefaultPropertyTransition SetDefaultPropertyTransition",
	},
	StyleLink = { super = "Instance", properties = { StyleSheet = false } },
	StyleSheet = { super = "Instance", methods = flagSet "GetDerives SetDerives" },
	VideoFrame = {
		super = "GuiObject",
		properties = { Playing = false, TimePosition = 0 },
		events = { "Played", "Paused" },
		methods = flagSet "Play Pause",
	},
	Path2D = {
		super = "Instance",
		events = { "ControlPointChanged" },
		methods = flagSet "GetControlPoints SetControlPoints GetControlPoint InsertControlPoint RemoveControlPoint UpdateControlPoint GetLength GetPositionOnCurve GetPositionOnCurveArcLength GetTangentOnCurve GetTangentOnCurveArcLength GetBoundingRect GetMaxControlPoints",
	},
	UIPageLayout = {
		super = "Instance",
		properties = { CurrentPage = false, Animated = false },
		events = { "PageEnter", "PageLeave", "Stopped" },
		methods = flagSet "JumpTo JumpToIndex Next Previous",
	},
}

local function visible(object: Instance): boolean
	local cur: Instance? = object
	while cur ~= nil do
		if cur:IsA "GuiObject" and cur.Visible == false or cur:IsA "ScreenGui" and cur.Enabled == false then
			return false
		end
		cur = cur.Parent
	end
	return true
end

local function selection(options: Options?): Selection
	local settings: Options = options or {}
	local ignoring, native = settings.selection == "ignore", settings.selection == "native"
	assert(
		settings.selection == nil or settings.selection == "raise" or ignoring or native,
		'selection must be "raise", "ignore" or "native"'
	)
	local rejected: { Rejection } = {}
	return {
		rejected = rejected,
		validate = function(_className: string, property: string, value: unknown, _operation: "set" | "poke"): boolean?
			if property ~= "SelectedObject" or value == nil then
				return nil
			end
			assert(Environment.isInstance(value), "SelectedObject requires a simulated instance")
			local object = Environment.assertInstance(value)
			assert(object:IsA "GuiObject", "SelectedObject requires a GuiObject")
			if native or settings.requirePlayerGui == true then
				assert(
					object:FindFirstAncestorWhichIsA "PlayerGui" ~= nil,
					"SelectedObject requires a descendant of a PlayerGui"
				)
			end
			if native then
				return nil
			end
			local reason: string? = if not visible(object) then "SelectedObject cannot select a hidden control" else nil
			if reason == nil then
				local ok, selectable = pcall(function(): unknown
					return object.Selectable
				end)
				if ok and selectable == false then
					reason = "SelectedObject requires a selectable control"
				end
			end
			if reason == nil then
				return nil
			end
			assert(ignoring, reason)
			table.insert(rejected, { target = object, reason = reason })
			return false
		end,
	}
end

local function validateProperty(className: string, property: string, value: unknown, operation: "set" | "poke")
	selection(nil).validate(className, property, value, operation)
end

local function attach(env: Environment.Environment, options: Options?, rule: Selection?): Controller
	local settings: Options = options or {}
	local selected = rule or selection(options)
	local focused: Instance?, focusConnection: Environment.Connection? = nil, nil
	local function focusEvent(object: Instance, event: string)
		local root = object:FindFirstAncestorWhichIsA "DataModel"
		local input = if root then root:FindFirstChildOfClass "UserInputService" else nil
		if input then
			env.fire(input, event, object)
		end
	end
	local function release(enterPressed: boolean?, cause: Instance?, transfer: boolean?)
		local previous = focused
		if not transfer then
			focused = nil
		end
		if focusConnection then
			focusConnection:Disconnect()
			focusConnection = nil
		end
		if previous and env.isAlive(previous) then
			pcall(env.poke, previous, "CursorPosition", -1)
			pcall(env.poke, previous, "SelectionStart", -1)
			env.fire(previous, "FocusLost", enterPressed == true, cause)
			if not transfer then
				focusEvent(previous, "TextBoxFocusReleased")
			end
		end
	end
	env.fake("TextBox.CaptureFocus", function(object: Instance)
		assert(env.isAlive(object) and visible(object), "cannot focus a destroyed or hidden TextBox")
		if focused == object then
			return
		end
		release(false, nil, true)
		focused = object
		focusConnection = env.connectFirst(object.Destroying, function()
			release(false)
		end)
		if object.ClearTextOnFocus == true then
			object.Text = ""
		end
		pcall(env.poke, object, "CursorPosition", #tostring(object.Text) + 1)
		env.fire(object, "Focused")
		focusEvent(object, "TextBoxFocused")
	end)
	env.fake("TextBox.ReleaseFocus", function(object: Instance, enterPressed: boolean?, cause: Instance?)
		if focused == object then
			release(enterPressed, cause)
		end
	end)
	env.fake("TextBox.IsFocused", function(object: Instance): boolean
		return focused == object
	end)
	env.fake("ScrollingFrame.GetScrollVelocity", function(): Datatypes.Vector2Value
		return Datatypes.Vector2.zero
	end)
	env.fake("ScrollingFrame.ResetScrollVelocity", function() end)
	env.fake("UserInputService.GetFocusedTextBox", function(): Instance?
		return focused
	end)
	if settings.measureText then
		local measure = settings.measureText
		env.fake(
			"TextService.GetTextSize",
			function(_obj: Instance, text: string, size: number, font: Enum.EnumItem, bounds: Values.Vector): unknown
				return measure(text, size, font, bounds)
			end
		)
	end
	if settings.measureBounds then
		local measure = settings.measureBounds
		env.fake("TextService.GetTextBoundsAsync", function(_obj: Instance, p: Values.TextParameters): unknown
			return (measure { Text = p.Text, Font = p.Font, Size = p.Size, Width = p.Width, RichText = p.RichText })
		end)
	end
	local invalidateStyle: (Instance?) -> () = function() end
	local function restyled(object: Instance)
		invalidateStyle(object)
	end
	local properties: Style.Properties = attachProperties(env, restyled)
	local transitions: Style.Properties = attachTransitions(env, restyled)
	local derives, points = attachDerives(env, restyled), attachPoints(env)
	local function mapStore(store: Style.Properties, tag: string, getter: string, setter: string, setOne: string)
		env.fake("StyleRule." .. getter, function(object: Instance): { [string]: unknown }
			return table.clone(store[object] or {})
		end)
		env.fake("StyleRule." .. setter, function(object: Instance, values: { [string]: unknown })
			invalidateStyle(object)
			store[object] = table.clone(values)
			invalidateStyle(object)
			env.hiddenChanged(object, tag)
		end)
		env.fake("StyleRule." .. setOne, function(object: Instance, name: string, value: unknown)
			invalidateStyle(object)
			local values = store[object] or {}
			store[object], values[name] = values, value
			invalidateStyle(object)
			env.hiddenChanged(object, tag)
		end)
	end
	mapStore(properties, "style properties", "GetProperties", "SetProperties", "SetProperty")
	mapStore(
		transitions,
		"style transitions",
		"GetPropertyTransitions",
		"SetPropertyTransitions",
		"SetPropertyTransition"
	)
	env.fake("StyleRule.GetProperty", function(object: Instance, name: string): unknown
		return if properties[object] then properties[object][name] else nil
	end)
	env.fake("StyleRule.GetDefaultPropertyTransition", function(object: Instance): unknown
		return if transitions[object] then transitions[object]["*"] else nil
	end)
	env.fake("StyleRule.SetDefaultPropertyTransition", function(object: Instance, value: unknown)
		invalidateStyle(object)
		local values = transitions[object] or {}
		transitions[object], values["*"] = values, value
		invalidateStyle(object)
		env.hiddenChanged(object, "style transitions")
	end)
	env.fake("StyleSheet.GetDerives", function(object: Instance): { Instance }
		return table.clone(derives[object] or {})
	end)
	env.fake("StyleSheet.SetDerives", function(object: Instance, values: { Instance })
		for _, value in values do
			assert(value:IsA "StyleSheet", "SetDerives requires StyleSheets")
		end
		invalidateStyle(object)
		derives[object] = table.clone(values)
		invalidateStyle(object)
		env.hiddenChanged(object, "style derives")
	end)
	local function videoState(playing: boolean, event: string)
		return function(object: Instance)
			env.poke(object, "Playing", playing)
			env.fire(object, event, env.propertyOf(object, "Video"))
		end
	end
	env.fake("VideoFrame.Play", videoState(true, "Played"))
	env.fake("VideoFrame.Pause", videoState(false, "Paused"))
	env.fake("Path2D.SetControlPoints", function(object: Instance, values: { unknown })
		points[object] = table.clone(values)
		env.hiddenChanged(object, "path points")
		env.fire(object, "ControlPointChanged")
	end)
	env.fake("Path2D.GetControlPoints", function(object: Instance): { unknown }
		return table.clone(points[object] or {})
	end)
	env.fake("UIPageLayout.JumpTo", function(object: Instance, page: Instance)
		assert(object.Animated ~= true, "animated page transitions require an explicit fake")
		assert(
			page:IsA "GuiObject" and page.Parent ~= nil and page.Parent == object.Parent and visible(page),
			"page must be a visible GuiObject sibling"
		)
		local previous = env.propertyOf(object, "CurrentPage")
		if previous == page then
			return
		end
		env.poke(object, "CurrentPage", page)
		if Environment.isInstance(previous) then
			env.fire(object, "PageLeave", previous)
		end
		env.fire(object, "PageEnter", page)
	end)
	env.onClone(function(source: Instance, copy: Instance, remap: (Instance) -> Instance)
		for _, store in { properties, transitions } do
			if store[source] ~= nil then
				store[copy] = table.clone(store[source])
			end
		end
		if derives[source] ~= nil then
			local mapped: { Instance } = {}
			for i, value in derives[source] do
				mapped[i] = remap(value)
			end
			derives[copy] = mapped
		end
		if points[source] ~= nil then
			points[copy] = table.clone(points[source])
		end
	end)
	local style = Style.create(env, properties, transitions, derives)
	invalidateStyle = style.invalidate
	env.fake("Instance.GetStyled", function(object: Instance, property: string, selector: unknown): unknown
		if selector == nil then
			return style.styled(object, property)
		end
		assert(type(selector) == "string", "GetStyled selector requires a string")
		return style.styled(object, property, selector)
	end)
	env.fake("Instance.GetStyledPropertyChangedSignal", style.signal)
	for member, handler in settings.methods or {} do
		env.fake(member, handler)
	end
	return {
		styled = function(object: Instance, property: string): unknown
			return style.styled(object, property, nil)
		end,
		component = style.component,
		step = style.step,
		cached = style.cached,
		animating = style.animating,
		focused = function(): Instance?
			return focused
		end,
		rejectedSelections = function(): { Rejection }
			return table.clone(selected.rejected)
		end,
		close = function()
			release(false)
			style.close()
		end,
	}
end

return { classes = classes, attach = attach, selection = selection, validateProperty = validateProperty }
