--!strict

local Model = require "./environment-model"
local Nodes = require "./environment-nodes"
local createHooks = require "./environment-hooks"
local Types = require "./environment-types"
local AttachmentFakes = require "./attachment-fakes"
local InputActionFakes = require "./input-action-fakes"
local EnumTypes = require "./datatypes/enum"
local FrameTypes = require "./datatypes/cframe"
local Names = require "./datatypes/names"
local VectorTypes = require "./datatypes/vector"

type Instance = Types.Instance
type State = Types.State

local readProp, writeProp = Types.readProp, Types.writeProp

type Angles = {
	read: (FrameTypes.CFrameValue) -> (number, number, number),
	make: (number, number, number) -> FrameTypes.CFrameValue,
}
local PAINT_PROPERTIES: { [string]: boolean } = {
	BackgroundColor3 = true,
	BackgroundTransparency = true,
	BorderColor3 = true,
	TextColor3 = true,
	TextTransparency = true,
	TextStrokeColor3 = true,
	TextStrokeTransparency = true,
	ImageColor3 = true,
	ImageTransparency = true,
	GroupColor3 = true,
	GroupTransparency = true,
}

local PART_POSE = { "CFrame", "Position", "Orientation", "Rotation" }
local ATTACHMENT_POSE = { "Position", "Orientation", "Rotation", "CFrame" }
local ANGLES: { [string]: Angles } = {
	Orientation = {
		read = function(frame)
			return frame:ToOrientation()
		end,
		make = FrameTypes.CFrame.fromOrientation,
	},
	Rotation = {
		read = function(frame)
			return frame:ToEulerAnglesXYZ()
		end,
		make = FrameTypes.CFrame.fromEulerAnglesXYZ,
	},
}

local function create(settings: Types.Options, model: Model.Model, nodes: Nodes.Nodes, hooks: createHooks.Hooks)
	local isA, computedFor = model.isA, model.computedFor
	local stateOf, findState, fireSignal = nodes.stateOf, nodes.findState, nodes.fireSignal
	local notify, mutationHooks, memberWrites = hooks.notify, hooks.mutations, hooks.memberWrites
	local inputActions: InputActionFakes.Controller? = nil
	local mutations, published, layoutEpoch = 0, 0, 0
	local publishing = false
	local held: { () -> () }? = nil
	local propertyKeys: { [string]: string } = {}

	local function touch()
		mutations += 1
	end

	local function stampUp(object: Instance?)
		local at = object
		while at ~= nil do
			local state = stateOf(at)
			if state.layoutStamp == mutations then
				return
			end
			state.layoutStamp = mutations
			at = state.parent
		end
	end

	local function stampDown(object: Instance)
		local state = stateOf(object)
		state.downStamp = mutations
		if state.layoutStamp ~= mutations then
			state.layoutStamp = mutations
			stampUp(state.parent)
		end
	end

	local function announce(state: State, property: string)
		local key = propertyKeys[property]
		if key == nil then
			key = "prop:" .. property
			propertyKeys[property] = key
		end
		if not isA(state.className, "ValueBase") then
			fireSignal(state, "Changed", property)
			fireSignal(state, key)
			return
		end
		fireSignal(state, key)
		if property == "Value" then
			fireSignal(state, "Changed", readProp(state, "Value"))
		end
	end

	local function changed(object: Instance, state: State, property: string)
		if held and publishing then
			publishing = false
			published += 1
			table.insert(held, function()
				publishing = true
				published -= 1
				changed(object, state, property)
			end)
			return
		end
		local writes = memberWrites[property]
		if writes ~= nil then
			notify(writes, object, property)
		end
		if
			publishing
			or property == "SelectedObject" and state.className == "GuiService"
			or property == "Offset" and state.className == "UIGradient"
			or PAINT_PROPERTIES[property] and isA(state.className, "GuiObject")
		then
			publishing = false
			published += 1
		else
			mutations += 1
			if property == "GuiState" or property == "Name" or property == "Interactable" then
				stampDown(object)
			else
				stampUp(object)
			end
		end
		if #mutationHooks > 0 and property ~= "Parent" then
			hooks.mutated(object, "property", property)
		end
		if inputActions then
			inputActions.changed(object, property, state.children ~= nil and next(state.children) ~= nil)
		end
		announce(state, property)
		local dependents = if settings.computedDependents then settings.computedDependents[property] else nil
		if dependents then
			for _, dependent in dependents do
				if computedFor(state.className, dependent) then
					announce(state, dependent)
				end
			end
		end
	end

	local function placed(state: State, key: string, value: unknown): FrameTypes.CFrameValue?
		if key == "CFrame" and Names.of(value) == "CFrame" and state.class.properties.Position ~= nil then
			return FrameTypes.expect(value, 1)
		elseif key == "CFrame" or Names.of(value) ~= "Vector3" or Names.of(readProp(state, "CFrame")) ~= "CFrame" then
			return nil
		end
		local current = FrameTypes.expect(readProp(state, "CFrame"), 1)
		local given = VectorTypes.expect3(value, 1)
		if key == "Position" then
			return current.Rotation + given
		end
		return ANGLES[key].make(math.rad(given.X), math.rad(given.Y), math.rad(given.Z)) + current.Position
	end

	local function pose(state: State, key: string, value: unknown): { string }?
		if key ~= "CFrame" and key ~= "Position" and ANGLES[key] == nil then
			return nil
		end
		local part = isA(state.className, "BasePart")
		if not part and not isA(state.className, "Attachment") then
			return nil
		end
		local frame = placed(state, key, value)
		if frame == nil then
			return nil
		end
		local class = state.class.properties
		if readProp(state, "CFrame") == frame then
			return {}
		end
		local turned: { [string]: unknown } = { CFrame = frame, Position = frame.Position }
		for name, angle in ANGLES do
			local x, y, z = angle.read(frame)
			turned[name] = VectorTypes.Vector3.new(math.deg(x) + 0, math.deg(y) + 0, math.deg(z) + 0)
		end
		local changes: { string } = {}
		for _, name in if part then PART_POSE else ATTACHMENT_POSE do
			if class[name] ~= nil and (part or name == key or readProp(state, name) ~= turned[name]) then
				writeProp(state, name, turned[name])
				table.insert(changes, name)
			end
		end
		return changes
	end

	local function fireSelection(target: unknown, event: string)
		local state = findState(target)
		if state ~= nil and not state.destroyed and readProp(state, "Selectable") ~= false then
			fireSignal(state, event)
		end
	end

	local function assign(object: Instance, state: State, key: string, value: unknown)
		if (key == "WorldCFrame" or key == "WorldPosition") and isA(state.className, "Attachment") then
			local basis = AttachmentFakes.basis(object)
			local localFrame = if key == "WorldCFrame"
				then basis:Inverse() * FrameTypes.expect(value, 1)
				else FrameTypes.expect(readProp(state, "CFrame"), 1)
			if key == "WorldPosition" then
				localFrame = localFrame.Rotation + basis:PointToObjectSpace(VectorTypes.expect3(value, 1))
			end
			assign(object, state, "CFrame", localFrame)
			changed(object, state, key)
			return
		end
		local selecting = key == "SelectedObject" and state.className == "GuiService"
		local previous = if selecting then readProp(state, key) else nil
		local posed = pose(state, key, value)
		if posed then
			for _, name in posed do
				changed(object, state, name)
			end
			return
		end
		local coupled: string? = nil
		if key == "IgnoreGuiInset" and type(value) == "boolean" and isA(state.className, "ScreenGui") then
			local insets = EnumTypes.itemValue(readProp(state, "ScreenInsets"))
			local family = if insets then insets.EnumType else nil
			local replacement = if family
				then family:FromName(if value then "DeviceSafeInsets" else "CoreUISafeInsets")
				else nil
			if replacement and replacement ~= insets then
				writeProp(state, "ScreenInsets", replacement)
				coupled = "ScreenInsets"
			end
		end
		writeProp(state, key, value)
		if state.withheld ~= nil then
			state.withheld[key] = nil
		end
		changed(object, state, key)
		if state.class.properties.TextScaled ~= nil and state.class.properties.TextWrapped ~= nil then
			if key == "TextScaled" and value == true and readProp(state, "TextWrapped") ~= true then
				assign(object, state, "TextWrapped", true)
			elseif key == "TextWrapped" and value == false and readProp(state, "TextScaled") == true then
				assign(object, state, "TextScaled", false)
			end
		end
		if selecting then
			fireSelection(previous, "SelectionLost")
			fireSelection(value, "SelectionGained")
		end
		if coupled then
			changed(object, state, coupled)
		end
	end

	local function publishTogether(publish: () -> ())
		local signals: { () -> () } = {}
		held = signals
		local ok, problem: unknown = pcall(publish)
		held = nil
		for _, signal in signals do
			signal()
		end
		if not ok then
			error(problem, 0)
		end
	end

	local function withhold(object: Instance, key: string, reason: string)
		local state = stateOf(object)
		local withheld = state.withheld or {}
		if withheld[key] == reason then
			return
		end
		withheld[key] = reason
		state.withheld = withheld
		writeProp(state, key, nil)
		publishing = true
		changed(object, state, key)
	end

	local function layoutStamp(object: Instance): number
		local state = stateOf(object)
		local best = math.max(state.layoutStamp or 0, state.downStamp or 0)
		local at = state.parent
		while at ~= nil do
			local parentState = stateOf(at)
			best = math.max(best, parentState.downStamp or 0)
			at = parentState.parent
		end
		return best
	end

	return {
		touch = touch,
		stampUp = stampUp,
		stampDown = stampDown,
		changed = changed,
		assign = assign,
		publishTogether = publishTogether,
		withhold = withhold,
		layoutStamp = layoutStamp,
		setPublishing = function(value: boolean)
			publishing = value
		end,
		inputActions = function(): InputActionFakes.Controller?
			return inputActions
		end,
		attachInputActions = function(controller: InputActionFakes.Controller)
			inputActions = controller
		end,
		layoutEpoch = function(): number
			return layoutEpoch
		end,
		invalidateLayout = function(subtree: Instance?)
			touch()
			if subtree then
				stampDown(subtree)
			else
				layoutEpoch = mutations
			end
		end,
		stampLayout = function(object: Instance)
			touch()
			stampUp(object)
		end,
		revision = function(): (number, number)
			return mutations, published
		end,
	}
end

export type Changes = typeof(create(error "", error "", error "", error ""))

return create
