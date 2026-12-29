--!strict
local Actions = require "./input-actions"
local Context = require "./input-context"
local Controls = require "./input-controls"
local Environment = require "./environment"
local EnumTypes = require "./datatypes/enum"
local Gamepad = require "./input-gamepad"
local Inputs = require "./input-values"
local Navigation = require "./input-navigation"
local VectorTypes = require "./datatypes/vector"

type Instance = Environment.Instance
type Direction = Navigation.Direction

local button, codeName = Context.button, Actions.codeName
local NAV_KEYS: { [string]: boolean } = { Return = true, Escape = true }
local DIRECTIONS: { [string]: Direction } = {
	Up = { x = 0, y = -1, name = "Up" },
	Down = { x = 0, y = 1, name = "Down" },
	Left = { x = -1, y = 0, name = "Left" },
	Right = { x = 1, y = 0, name = "Right" },
}
local LETTERS: { [string]: string } = { W = "Up", A = "Left", S = "Down", D = "Right" }

local function directionOf(code: string): Direction?
	return DIRECTIONS[code] or DIRECTIONS[LETTERS[code] or ""]
end

local function create(context: Context.Context)
	local env, options, editor, heldKeys = context.env, context.options, context.editor, context.heldKeys
	local gui, service, library = options.playerGui, options.inputService, options.library
	local input, reject, ensureOpen, read = context.input, context.reject, context.ensureOpen, context.read
	local interactable, inputChanged, selectedOf = context.interactable, context.inputChanged, context.selected
	local prop, poke, fire, pub, meth, alive = env.propertyOf, env.poke, env.fire, env.publish, env.method, env.isAlive
	local inputTypes, states = library.Enum.UserInputType, library.Enum.UserInputState
	local navigation = Navigation.attach(env, gui, read)
	local heldInputs: { [string]: Instance }, selectionRepeats: { [string]: {} } = {}, {}
	local active, connectedQueries: { () -> () } = options.virtualController == true, {}
	local previousGamepad, previousPreferred = prop(service, "GamepadEnabled"), prop(service, "PreferredInput")
	local pluggedGamepad, pluggedPreferred = previousGamepad, previousPreferred
	local selectionService = context.guiService()
	if selectionService then
		context.install(selectionService, "Select", function(self: Instance, scope: Instance)
			ensureOpen()
			assert(scope == gui or scope:IsDescendantOf(gui), "selection parent must belong to this PlayerGui")
			options.layout.step()
			navigation.selectIn(self, scope)
		end)
	end
	local function selectNext(gs: Instance, from: Instance, dir: Direction)
		local nextTarget = navigation.navigate(from, dir)
		if nextTarget then
			pub(gs, "SelectedObject", nextTarget)
		end
	end
	local function accept(selected: Instance, object: Instance)
		if interactable(selected) then
			if button(selected) then
				fire(selected, "Activated", object, 1)
			elseif selected:IsA "TextBox" and read(selected, "TextEditable") ~= false then
				meth(selected, "CaptureFocus")(selected)
			end
		end
	end
	local function repeatSelection(code: string, token: {})
		if context.state.closed or selectionRepeats[code] ~= token then
			return
		end
		local gs, sel = selectedOf()
		if gs and sel and not editor.focused() then
			selectNext(gs, sel, assert(directionOf(code)))
		end
		env.scheduler.delay(0.12, repeatSelection, code, token)
	end
	local function holdSelection(code: string)
		local token = {}
		selectionRepeats[code] = token
		env.scheduler.delay(0.5, repeatSelection, code, token)
	end
	local controllerPress: Instance?, triggerPress: Instance?, triggerBegan: Instance?, triggerClick: Instance? =
		nil, nil, nil, nil
	local function endTrigger()
		local began, click = triggerBegan, triggerClick
		triggerBegan = nil
		if began and click and alive(began) then
			poke(click, "UserInputState", states.End)
			fire(began, "InputEnded", click)
		end
	end
	local stickDirection: string? = nil
	local gamepad = Gamepad.create(env, library, input, function(event, object)
		local code = codeName(prop(object, "KeyCode"))
		local dir = code:match "^DPad(.+)$"
		if event == "InputEnded" then
			if dir then
				selectionRepeats[dir] = nil
			elseif code == "Thumbstick1" then
				stickDirection = nil
			end
		end
		inputChanged(inputTypes.Gamepad1)
		if prop(service, "PreferredInput") ~= library.Enum.PreferredInput.Gamepad then
			poke(service, "PreferredInput", library.Enum.PreferredInput.Gamepad)
		end
		local gs, target = selectedOf()
		if gs and target then
			if code == "Thumbstick1" then
				local pos = VectorTypes.expect3(prop(object, "Position"), 1)
				reject(pos.X ~= 0 and pos.Y ~= 0, "virtual controller diagonal thumbstick selection")
				local tilt = math.abs(pos.X + pos.Y)
				reject(tilt > 0 and tilt < 1, "thumbstick selection with the stick held part way")
				local cur = if pos.X > 0
					then "Right"
					elseif pos.X < 0 then "Left"
					elseif pos.Y > 0 then "Up"
					elseif pos.Y < 0 then "Down"
					else nil
				if cur and cur ~= stickDirection then
					selectNext(gs, target, DIRECTIONS[cur])
				end
				stickDirection = cur
				fire(service, event, object, true)
				return
			end
			local consumed = true
			if dir and DIRECTIONS[dir] then
				if event == "InputBegan" then
					selectNext(gs, target, DIRECTIONS[dir])
					holdSelection(dir)
				end
			elseif code == "ButtonA" then
				if event == "InputBegan" then
					controllerPress = target
				elseif event == "InputEnded" then
					if controllerPress == target then
						accept(target, object)
					end
					controllerPress = nil
				end
			elseif code == "ButtonR2" then
				if event == "InputBegan" then
					triggerPress = target
					if button(target) and interactable(target) then
						local click = triggerClick or input(inputTypes.MouseButton1)
						triggerClick, triggerBegan = click, target
						poke(click, "UserInputState", states.Begin)
						fire(target, "InputBegan", click)
					end
				elseif event == "InputEnded" then
					local click = triggerClick
					if
						triggerPress == target
						and triggerBegan == target
						and click
						and button(target)
						and interactable(target)
					then
						triggerBegan = nil
						poke(click, "UserInputState", states.End)
						fire(target, "MouseButton1Click")
						fire(target, "Activated", click, 0)
						fire(target, "InputEnded", click)
					end
					endTrigger()
					triggerPress = nil
				end
			else
				consumed = false
			end
			if consumed then
				fire(service, event, object, true)
				if event == "InputBegan" and Controls.TRIGGERS[code] then
					context.triggerConsumed[code] = true
				elseif event == "InputEnded" then
					context.releaseReached(code)
				end
				return
			end
		end
		if event == "InputEnded" and code == "ButtonA" then
			controllerPress = nil
		elseif event == "InputEnded" and code == "ButtonR2" then
			endTrigger()
			triggerPress = nil
		end
		fire(service, event, object, false)
		if code == "Thumbstick1" or code == "Thumbstick2" then
			context.deliverAxis(code, object)
		elseif not Controls.TRIGGERS[code] then
			if event == "InputBegan" then
				context.deliverActions(code, true)
			elseif event == "InputEnded" then
				context.releaseReached(code)
			end
		end
	end, context.settleTrigger)

	local function restore(enabled: unknown, preferred: unknown)
		poke(service, "GamepadEnabled", enabled)
		poke(service, "PreferredInput", preferred)
	end
	local function answerConnected()
		connectedQueries[1] = env.fakeOn(service, "GetConnectedGamepads", function(): { unknown }
			ensureOpen()
			return { inputTypes.Gamepad1 }
		end)
		connectedQueries[2] = env.fakeOn(
			service,
			"GetGamepadConnected",
			function(_self: Instance, kind: unknown): boolean
				ensureOpen()
				return EnumTypes.cast(inputTypes, kind, 1) == inputTypes.Gamepad1
			end
		)
	end
	local function forgetConnected()
		for i = #connectedQueries, 1, -1 do
			connectedQueries[i]()
		end
		table.clear(connectedQueries)
	end
	local function playerList(): boolean
		local root = gui:FindFirstAncestorWhichIsA "DataModel"
		local starter = if root then root:FindFirstChildOfClass "StarterGui" else nil
		if starter == nil or type(starter.GetCoreGuiEnabled) ~= "function" then
			return true
		end
		local ok, enabled = pcall(meth(starter, "GetCoreGuiEnabled"), starter, library.Enum.CoreGuiType.PlayerList)
		if not ok then
			if
				tostring(enabled):find(
					"unsupported_method: StarterGui.GetCoreGuiEnabled is declared but has no simulation",
					1,
					true
				)
			then
				return true
			end
			error(enabled, 0)
		end
		return enabled ~= false
	end
	local function deliverKey(value: Inputs.Key)
		if active then
			gamepad.key(value.code, value.down)
			return
		end
		local code, down = value.code, value.down
		local member = library.Enum.KeyCode:FromName(code)
		reject(member == nil, "unknown KeyCode " .. code)
		local object = input(inputTypes.Keyboard)
		poke(object, "KeyCode", member)
		poke(object, "UserInputState", if down then states.Begin else states.End)
		inputChanged(inputTypes.Keyboard)
		local box = editor.focused()
		heldKeys[code], heldInputs[code] = if down then true else nil, if down then object else nil
		if not down then
			selectionRepeats[code] = nil
		end
		local ev = if down then "InputBegan" else "InputEnded"
		if box then
			if down and code == "Backspace" and read(box, "TextEditable") ~= false then
				local current = tostring(box.Text)
				local s, f = editor.range(box, current)
				s = if s == f and s > 1 then utf8.offset(current, -1, s) or 1 else s
				if s ~= f then
					box.Text = current:sub(1, s - 1) .. current:sub(f)
					poke(box, "CursorPosition", s)
					poke(box, "SelectionStart", -1)
				end
			elseif down and code == "Return" then
				reject(
					(heldKeys.LeftShift or heldKeys.RightShift) ~= nil and box.MultiLine == true,
					"Shift+Return in a multiline TextBox"
				)
				if box.MultiLine == true then
					editor.deliver "\n"
				else
					meth(box, "ReleaseFocus")(box, true, object)
				end
			end
			fire(service, ev, object, true)
			if not down then
				context.releaseReached(code)
			end
			return
		end
		local gs, sel = selectedOf()
		local dir = directionOf(code)
		if gs and sel and (dir or NAV_KEYS[code]) then
			if down and dir and selectionRepeats[code] == nil then
				holdSelection(code)
			end
			if down and dir then
				selectNext(gs, sel, dir)
			elseif down and code == "Escape" then
				pub(gs, "SelectedObject", nil)
			end
			if code == "Return" and sel:IsA "TextBox" and read(sel, "TextEditable") ~= false then
				if down then
					accept(sel, object)
				end
				fire(service, ev, object, not down and editor.focused() ~= nil)
			else
				fire(service, ev, object, true)
				if down and code == "Return" then
					accept(sel, object)
				end
			end
			if not down then
				context.releaseReached(code)
			end
			return
		end
		fire(service, ev, object, false)
		if not down then
			context.releaseReached(code)
		elseif code ~= "Escape" and not (code == "Tab" and playerList()) then
			context.deliverActions(code, true)
		end
	end
	return {
		key = deliverKey,
		pressed = function(): { Instance }
			local pressedKeys: { Instance } = {}
			for _, o in heldInputs do
				pressedKeys[#pressedKeys + 1] = o
			end
			table.sort(pressedKeys, function(l, r)
				return EnumTypes.itemValue(prop(l, "KeyCode")).Value < EnumTypes.itemValue(prop(r, "KeyCode")).Value
			end)
			return pressedKeys
		end,
		state = gamepad.state,
		isDown = gamepad.isDown,
		change = gamepad.change,
		requireConnected = function()
			ensureOpen()
			reject(
				not active and prop(service, "GamepadEnabled") ~= true,
				"controller input without a connected controller; call connectGamepad or use a controller device profile"
			)
		end,
		connect = function()
			ensureOpen()
			reject(active, "a second virtual controller")
			active = true
			pluggedGamepad, pluggedPreferred = prop(service, "GamepadEnabled"), prop(service, "PreferredInput")
			answerConnected()
			poke(service, "GamepadEnabled", true)
			fire(service, "GamepadConnected", inputTypes.Gamepad1)
		end,
		disconnect = function()
			ensureOpen()
			reject(not active, "disconnecting an absent virtual controller")
			active = false
			forgetConnected()
			restore(pluggedGamepad, pluggedPreferred)
			fire(service, "GamepadDisconnected", inputTypes.Gamepad1)
		end,
		attachVirtual = function()
			if active then
				restore(true, library.Enum.PreferredInput.Gamepad)
				answerConnected()
			end
		end,
		close = function()
			if active then
				restore(previousGamepad, previousPreferred)
			end
			active, context.state.closed = false, true
			forgetConnected()
		end,
		reset = function()
			triggerClick = nil
		end,
	}
end

return { create = create }
