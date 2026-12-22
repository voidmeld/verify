--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Scenario = require "../src/scenario"
local boot = require "./multiplayer-fixture"

type Client = Roblox.MultiplayerPlaceClient
type Place = Roblox.MultiplayerPlace

local SHARED = {
	{
		name = "simultaneous touches",
		path = "tests/fixtures/input-device-touches.luau",
		device = "phone_landscape",
	},
	{
		name = "mouse moves, buttons, drags and wheel",
		path = "tests/fixtures/input-device-mouse.luau",
		device = "desktop",
	},
}

local function alone(own: (() -> ()) -> (), device: string?): (Place, Client)
	local place = boot(own, {}, { clients = { { name = "Ada", userId = 1, device = device } } })
	return place, place.client "client-1"
end

local function failure(body: () -> ()): string
	local ok, reason = pcall(function(): nil
		body()
		return nil
	end)
	expect(ok):toBe(false)
	return tostring(reason)
end

local function listen(client: Client): { string }
	local rows: { string } = {}
	local service = client.engine.service "UserInputService"
	for _, name in { "InputBegan", "InputChanged", "InputEnded" } do
		client.engine.environment.event(service, name):Connect(function(value)
			local object = Roblox.assertInstance(value)
			local code = string.match(tostring(object.KeyCode), "([^%.]+)$")
			table.insert(rows, ("%s %s %s"):format(name, tostring(code), tostring(object.Position)))
		end)
	end
	return rows
end

local function action(client: Client, code: string, kind: string, binding: { [unknown]: unknown }?): { unknown }
	local environment, types = client.engine.environment, client.engine.datatypes
	local context = environment.createInstance "InputContext"
	local made = environment.createInstance("InputAction", { Type = types.Enum.InputActionType:FromName(kind) })
	local properties: { [unknown]: unknown } = { KeyCode = types.Enum.KeyCode:FromName(code), Parent = made }
	for name, value in binding or {} do
		properties[name] = value
	end
	environment.createInstance("InputBinding", properties)
	made.Parent = context
	context.Parent = client.playerGui
	local states: { unknown } = {}
	environment.event(made, "StateChanged"):Connect(function(value)
		table.insert(states, value)
	end)
	return states
end

describe("input driver shared with Studio", function()
	local function repository(path: string): { [string]: unknown }
		return {
			ReplicatedStorage = {
				["$className"] = "ReplicatedStorage",
				VerifyModules = {
					["$className"] = "Folder",
					src = { ["$className"] = "Folder", roblox = { ["$path"] = "src/roblox" } },
					tests = {
						["$className"] = "Folder",
						fixtures = { ["$className"] = "Folder", Shared = { ["$path"] = path } },
					},
				},
			},
		}
	end
	local VIRTUAL = [[
		local modules = game:GetService("ReplicatedStorage"):WaitForChild("VerifyModules")
		local Input = require(modules.src.roblox["native-input"])
		local body = require(modules.tests.fixtures.Shared)
		return function()
			local driver = Input.native()
			local passed = body(Input.device(driver))
			driver.close()
			return passed
		end
	]]
	for _, case in SHARED do
		for _, native in { false, true } do
			it(case.name .. (if native then " through VirtualInput" else " through the simulated driver"), function(own)
				local place = boot(
					own,
					{ ["shared/Virtual.luau"] = VIRTUAL },
					{ clients = { { name = "Ada", userId = 1, device = case.device } } },
					repository(case.path)
				)
				local ada = place.client "client-1"
				local storage = ada.engine.service "ReplicatedStorage"
				local function load(name: string): (...unknown) -> ...unknown
					local value = ada.runtime.requireInstance(assert(storage:FindFirstChild(name, true)))
					assert(type(value) == "function")
					return value
				end
				expect((ada.run(function(): unknown
					return if native then (load "Virtual"()) else (load "Shared"(ada.device))
				end, 30))):toEqual {}
			end)
		end
	end
end)

describe("analog controller input", function()
	it("moves sticks through partial values and rests at zero", function(own)
		local _, ada = alone(own, "console")
		local rows = listen(ada)
		ada.device.stick("Thumbstick1", 0.5, -0.25)
		ada.device.stick("Thumbstick1", 0.5, -0.25)
		ada.device.stick("Thumbstick2", 0, 1)
		ada.device.stick("Thumbstick1", 0, 0)
		expect(rows):toEqual {
			"InputChanged Thumbstick1 0.5, -0.25, 0",
			"InputChanged Thumbstick2 0, 1, 0",
			"InputEnded Thumbstick1 0, 0, 0",
		}
		local service = ada.engine.service "UserInputService"
		local pad = ada.engine.datatypes.Enum.UserInputType.Gamepad1
		local states: unknown = (ada.engine.environment.method(service, "GetGamepadState")(service, pad))
		assert(type(states) == "table")
		local seen = 0
		for _, value in states do
			local object = Roblox.assertInstance(value)
			if tostring(object.KeyCode) == "Enum.KeyCode.Thumbstick2" then
				seen += 1
				expect(object.Position):toBe(ada.engine.datatypes.Vector3.new(0, 1, 0))
			end
		end
		expect(seen):toBe(1)
	end)

	it("begins a trigger when it leaves zero and ends it at zero", function(own)
		local _, ada = alone(own, "console")
		local rows = listen(ada)
		for _, value in { 0.25, 0.75, 0 } do
			ada.device.trigger("ButtonR2", value)
		end
		expect(rows):toEqual {
			"InputChanged ButtonR2 0, 0, 0.25",
			"InputBegan ButtonR2 0, 0, 0.25",
			"InputChanged ButtonR2 0, 0, 0.75",
			"InputChanged ButtonR2 0, 0, 0",
			"InputEnded ButtonR2 0, 0, 0",
		}
	end)

	it("presses a Bool action at PressedThreshold and releases it at ReleasedThreshold", function(own)
		local _, ada = alone(own, "console")
		local states = action(ada, "ButtonR2", "Bool", { PressedThreshold = 0.6, ReleasedThreshold = 0.3 })
		local function pull(value: number): number
			ada.device.trigger("ButtonR2", value)
			return #states
		end
		expect({ pull(0.6), pull(0.61), pull(0.3), pull(0.29), pull(0.7), pull(0) }):toEqual { 0, 1, 1, 2, 3, 4 }
		expect(states):toEqual { true, false, true, false }
	end)

	it("scales full deflection and refuses partial deflection on a bound direction action", function(own)
		local _, ada = alone(own, "console")
		local types = ada.engine.datatypes
		local stick = action(ada, "Thumbstick1", "Direction2D", { Scale = 2, Vector2Scale = types.Vector2.new(1, 3) })
		ada.device.stick("Thumbstick1", 0, 1)
		expect(stick):toEqual { types.Vector2.new(0, 6) }
		expect(failure(function()
			ada.device.stick("Thumbstick1", 0, 0.5)
		end)):toContain "InputBinding.Deadzone"
		local trigger = action(ada, "ButtonL2", "Direction1D", { Scale = 4 })
		ada.device.trigger("ButtonL2", 1)
		ada.device.trigger("ButtonL2", 0)
		expect(trigger):toEqual { 4, 0 }
		expect(failure(function()
			ada.device.trigger("ButtonL2", 0.5)
		end)):toContain "InputBinding.Deadzone"
	end)

	it("reports held controller buttons and refuses a device without a controller", function(own)
		local place, ada = alone(own, "console")
		local service = ada.engine.service "UserInputService"
		local types = ada.engine.datatypes
		local function down(code: string): unknown
			return (
				ada.engine.environment.method(service, "IsGamepadButtonDown")(
					service,
					types.Enum.UserInputType.Gamepad1,
					types.Enum.KeyCode:FromName(code)
				)
			)
		end
		ada.device.gamepad("ButtonA", true)
		expect({ down "ButtonA", down "ButtonB" }):toEqual { true, false }
		ada.device.gamepad("ButtonA", false)
		expect(down "ButtonA"):toBe(false)
		local bo = place.join { name = "Bo", userId = 2, device = "desktop" }
		expect(failure(function()
			bo.device.stick("Thumbstick1", 1, 0)
		end)):toContain "without a connected controller"
		bo.input.connectGamepad()
		bo.device.stick("Thumbstick1", 1, 0)
		expect(failure(function()
			ada.device.stick("Thumbstick3", 1, 0)
		end)):toContain "a stick must be Thumbstick1 or Thumbstick2"
		expect(failure(function()
			ada.device.stick("Thumbstick1", 1.5, 0)
		end)):toContain "between -1 and 1"
		expect(failure(function()
			ada.device.trigger("ButtonR2", 2)
		end)):toContain "between 0 and 1"
		expect(failure(function()
			ada.device.gamepad("Thumbstick1", true)
		end)):toContain "unknown controller button Thumbstick1"
	end)
end)

describe("pointer and touch limits", function()
	it("refuses inputs whose engine behaviour was not measured", function(own)
		local place, ada = alone(own)
		local environment, types = ada.engine.environment, ada.engine.datatypes
		local screen = environment.createInstance("ScreenGui", { Parent = ada.playerGui })
		environment.createInstance("Frame", { Size = types.UDim2.fromOffset(100, 100), Parent = screen })
		expect(failure(function()
			ada.device.mouse("middle", 50, 50, true)
		end)):toContain "middle mouse button pressed on a GuiObject"
		ada.device.mouse("middle", 300, 300, true)
		expect(failure(function()
			ada.device.mouse("left", 300, 300, true)
		end)):toContain "simultaneous mouse buttons"
		expect(failure(function()
			ada.device.finger(1, 5, 5, "begin")
		end)):toContain "a touch outside touch mode"
		expect(failure(function()
			ada.device.touch(5, 5, true)
		end)):toContain "a touch outside touch mode"
		local bo = place.join { name = "Bo", userId = 2, device = "phone_landscape" }
		expect(failure(function()
			bo.device.move(5, 5)
		end)):toContain "a mouse move in touch mode"
		expect(failure(function()
			bo.device.wheel(5, 5, 1)
		end)):toContain "a mouse wheel in touch mode"
		bo.device.finger(1, 300, 200, "begin")
		expect(failure(function()
			bo.device.finger(1, 300, 200, "begin")
		end)):toContain "touch 1 is already down"
		expect(failure(function()
			bo.device.finger(2, 300, 200, "end")
		end)):toContain "touch 2 is not down"
		local connection = bo.engine.environment
			.event(bo.engine.service "UserInputService", "TouchPinch")
			:Connect(function() end)
		expect(failure(function()
			bo.device.finger(2, 350, 200, "begin")
		end)):toContain "a TouchPinch listener"
		connection:Disconnect()
		bo.device.finger(2, 350, 200, "begin")
	end)

	it("drives the pinch action from two finger ids and restores the single touch", function(own)
		local place, ada = alone(own, "phone_landscape")
		local pinch = action(ada, "TouchPinch", "Direction1D")
		local position = action(ada, "TouchPosition", "ViewportPosition")
		local types = ada.engine.datatypes
		ada.device.finger(1, 300, 200, "begin")
		ada.device.finger(2, 400, 200, "begin")
		ada.device.finger(2, 440, 200, "move")
		place.step()
		expect(#pinch):toBe(1)
		expect(pinch[1]):toBeNear(40 * 60, 1e-6)
		ada.device.finger(2, 440, 200, "end")
		expect(position):toEqual {
			types.Vector2.new(300, 200),
			types.Vector2.new(-1, -1),
			types.Vector2.new(300, 200),
		}
		ada.device.finger(2, 400, 200, "begin")
		expect(failure(function()
			ada.device.finger(3, 500, 200, "begin")
		end)):toContain "more than two fingers"
		expect(failure(function()
			ada.device.finger(1, 300, 200, "end")
		end)):toContain "lifting the first touch while a second touch is down"
	end)

	it("offers every driver call as an operation and only the calls that a backend has", function(own)
		local _, ada = alone(own, "phone_landscape")
		local names: { string } = {}
		for name in Roblox.inputHost.registry(ada.input).actions do
			table.insert(names, name)
		end
		table.sort(names)
		expect(names):toEqual {
			"input.gamepad",
			"input.key",
			"input.move",
			"input.pointer",
			"input.stick",
			"input.text",
			"input.touch",
			"input.trigger",
			"input.wheel",
		}
		local basic = Roblox.inputHost.registry {
			key = ada.input.key,
			pointer = ada.input.pointer,
			text = ada.input.text,
			close = ada.input.close,
		}
		expect(basic.actions["input.touch"]):toBe(nil)
		expect(basic.actions["input.key"] == nil):toBe(false)
		local rows = listen(ada)
		local registry = Roblox.inputHost.registry(ada.input)
		local report = Core.runCase({
			id = "touch",
			name = "touch through an operation",
			run = function(context: Core.Context)
				context:perform("client", Roblox.inputHost.touch, { id = 4, x = 300, y = 200, phase = "begin" })
			end,
		}, {
			name = "driver",
			capabilities = { "action:input.touch" },
			environment = {},
			now = os.clock,
			invoke = function(request: Core.OperationRequest): unknown
				return registry.actions[request.name].run(request.payload, request)
			end,
		})
		expect(report.passed):toBe(1)
		expect(#rows):toBe(1)
	end)
end)

describe("scenario devices over the simulated driver", function()
	it("clicks, drags, scrolls, swipes and pinches a booted client, and replays the recording", function(own)
		local sources = {
			["client/ui.client.luau"] = [[
				local player = game:GetService("Players").LocalPlayer
				local input = game:GetService("UserInputService")
				local gui = Instance.new("ScreenGui")
				gui.Name, gui.ResetOnSpawn = "Panel", false
				local button = Instance.new("TextButton")
				button.Position, button.Size, button.Parent = UDim2.fromOffset(100, 100), UDim2.fromOffset(100, 100), gui
				button.Activated:Connect(function() print("click") end)
				local list = Instance.new("ScrollingFrame")
				list.Position, list.Size, list.CanvasSize, list.Parent = UDim2.fromOffset(300, 100), UDim2.fromOffset(100, 200), UDim2.fromOffset(0, 2000), gui
				list:GetPropertyChangedSignal("CanvasPosition"):Connect(function() gui:SetAttribute("Scroll", math.round(list.CanvasPosition.Y)) end)
				gui.Parent = player.PlayerGui
				local travel = 0
				input.InputChanged:Connect(function(object)
					if object.UserInputType == Enum.UserInputType.MouseMovement then travel += 1 gui:SetAttribute("Moves", travel) end
				end)
			]],
		}
		local function run(drive: (Place, Client, Scenario.Clock) -> ()): { unknown }
			local place = boot(own, sources, { clients = { { name = "Ada", userId = 1 } } })
			local ada = place.client "client-1"
			drive(place, ada, { now = place.now, sleep = place.sleep })
			place.sleep(1)
			local panel = assert(ada.playerGui:FindFirstChild "Panel")
			local clicks = 0
			for _, entry in place.diagnostics() do
				if entry.text == "click" then
					clicks += 1
				end
			end
			return { clicks, panel:GetAttribute "Scroll", panel:GetAttribute "Moves" }
		end
		local text = ""
		local first = run(function(_place, ada, clock)
			local recorder = Scenario.inputLog.recorder(ada.device, clock.now)
			local device = recorder.device
			Scenario.player.click(device, "left", { x = 150, y = 150 }, clock, 0.1)
			Scenario.player.drag(device, "left", { x = 150, y = 150 }, { x = 500, y = 500 }, clock, 0.2, 4)
			Scenario.player.scroll(device, { x = 350, y = 200 }, -3, clock, 0.1)
			text = Scenario.inputLog.encode(recorder.events(), Lute.encode)
		end)
		expect(first[1]):toBe(1)
		expect(first[2]):toBe(300)
		expect(string.match(text, '"version":(%d)')):toBe "2"
		local second = run(function(_place, ada, clock)
			local replay = Scenario.inputLog.replay(Scenario.inputLog.decode(text, Lute.parse), ada.device, clock)
			expect(replay.released):toEqual {}
		end)
		expect(second):toEqual(first)
	end)

	it("sends two fingers for a pinch and one for a swipe", function(own)
		local place, ada = alone(own, "phone_landscape")
		local rows = listen(ada)
		local clock: Scenario.Clock = { now = place.now, sleep = place.sleep }
		Scenario.player.swipe(ada.device, { x = 200, y = 200 }, { x = 300, y = 200 }, clock, 0.1, 2)
		expect(#rows):toBe(4)
		table.clear(rows)
		Scenario.player.pinch(ada.device, { x = 300, y = 200 }, 100, 40, clock, 0.1, 1)
		local began = 0
		for _, row in rows do
			if string.find(row, "^InputBegan") then
				began += 1
			end
		end
		expect({ began, #rows }):toEqual { 2, 6 }
	end)

	it("holds a stick and a trigger for a duration and always lets go", function(own)
		local place, ada = alone(own, "console")
		local rows = listen(ada)
		local clock: Scenario.Clock = { now = place.now, sleep = place.sleep }
		Scenario.player.stick(ada.device, "Thumbstick1", { x = 0, y = 1 }, clock, 0.1)
		Scenario.player.trigger(ada.device, "ButtonR2", 1, clock, 0.1)
		expect(rows[2]):toBe "InputEnded Thumbstick1 0, 0, 0"
		expect(rows[#rows]):toBe "InputEnded ButtonR2 0, 0, 0"
		expect(failure(function()
			Scenario.player.stick({
				key = ada.device.key,
				touch = ada.device.touch,
				gamepad = ada.device.gamepad,
			}, "Thumbstick1", { x = 0, y = 1 }, clock, 0.1)
		end)):toBe "the input device has no stick"
	end)
end)

return nil
