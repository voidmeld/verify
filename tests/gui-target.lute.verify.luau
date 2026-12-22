--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Scenario = require "../src/scenario"
local Vm = require "../src/roblox/value"
local controlFixture = require "./fixtures/gui-control"

local SCENE = [==[
local screen = Instance.new("ScreenGui")
screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screen.Parent = game.Players.LocalPlayer.PlayerGui
local list = Instance.new("ScrollingFrame")
list.Position, list.Size = UDim2.fromOffset(100, 50), UDim2.fromOffset(200, 300)
list.CanvasSize, list.ScrollBarThickness = UDim2.fromOffset(0, 1200), 0
list.Parent = screen
local button = Instance.new("TextButton")
button.Position, button.Size = UDim2.fromOffset(20, 800), UDim2.fromOffset(120, 40)
button.Parent = list
local label = Instance.new("TextLabel")
label.Size, label.Parent = UDim2.fromScale(1, 1), button
local shade = Instance.new("Frame")
shade.Size, shade.ZIndex, shade.Active, shade.Visible = UDim2.fromScale(1, 1), 10, true, false
shade.BackgroundTransparency, shade.Parent = 1, screen
local virtual = game:GetService("UserInputService"):CreateVirtualInput()
local clicks = 0
button.Activated:Connect(function() clicks += 1 end)
return {
	button = button,
	shade = shade,
	set = function(name, property, value)
		({ button = button, list = list, shade = shade, screen = screen, label = label })[name][property] = value
	end,
	clicks = function() return clicks end,
	mouse = function(_, x, y, down)
		virtual:SendMousePosition(Vector2.new(x, y))
		virtual:SendMouseButton(Vector2.new(x, y), Enum.UserInputType.MouseButton1, down)
	end,
	wheel = function(x, y, delta)
		virtual:SendMousePosition(Vector2.new(x, y))
		virtual:SendPointerAction(Vector2.new(x, y), { Wheel = delta })
	end,
}
]==]

type Scene = {
	button: unknown,
	shade: unknown,
	set: (name: string, property: string, value: unknown) -> (),
	clicks: () -> number,
	mouse: (button: string, x: number, y: number, down: boolean) -> (),
	wheel: (x: number, y: number, delta: number) -> (),
}
type Stage = {
	scene: Scene,
	target: Scenario.ControlTarget,
	press: () -> Scenario.ControlOutcome,
	runtime: Roblox.PlaceRuntime,
	spawn: (work: () -> ()) -> (),
}

local INSET = { X = 0, Y = 36 }

local OBJECTS = [==[
local function object(classes, values)
	values.IsA = function(_, class) return string.find(" " .. classes .. " ", " " .. class .. " ", 1, true) ~= nil end
	return values
end
local function box(x, y, width, height)
	return { X = x, Y = y }, { X = width, Y = height }
end
local function gui(classes, x, y, width, height, values)
	values.AbsolutePosition, values.AbsoluteSize = box(x, y, width, height)
	if values.Visible == nil then values.Visible = true end
	return object("GuiObject " .. classes, values)
end
local screen = object("LayerCollector", { Enabled = true })
screen.AbsolutePosition, screen.AbsoluteSize = box(0, 0, 800, 600)
local panel = gui("Frame", 100, 100, 200, 200, { ClipsDescendants = true, Parent = screen })
local row = gui("Frame", 0, 0, 10, 10, { ClipsDescendants = false, Parent = panel })
local button = gui("GuiButton", 80, 250, 60, 90, { Active = true, ClipsDescendants = true, Parent = row })
local covers = {
	label = gui("TextLabel", 0, 0, 800, 600, { Active = false }),
	active = gui("Frame", 0, 0, 800, 600, { Active = true }),
	button = gui("GuiButton", 0, 0, 800, 600, { Active = false }),
	box = gui("TextBox", 0, 0, 800, 600, { Active = false }),
	inert = gui("GuiButton", 0, 0, 800, 600, { Active = true, Interactable = false }),
}
local asked, hits = {}, {}
return {
	button = button,
	asked = asked,
	cover = function(name)
		table.clear(hits)
		if name ~= "nothing" then
			table.insert(hits, covers[name])
			table.insert(hits, button)
		end
	end,
	services = {
		guiService = { GetGuiInset = function() return { X = 8, Y = 36 } end },
		playerGui = { GetGuiObjectsAtPosition = function(_, x, y)
			table.insert(asked, { x, y })
			return hits
		end },
	},
}
]==]

local function stage(own: (() -> ()) -> (), inset: { X: number, Y: number }): Stage
	local roots: { Roblox.Instance } = {}
	local placed: Roblox.PlaceRuntime? = nil
	local bridge = Lute.fixture.bridge(nil, {
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
			screenArea = function(screen)
				return assert(placed).screenArea(screen)
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	local runtime = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = {} }, {
		aliases = {},
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		host = Lute.fixture.host,
		client = { name = "Controls", userId = 1, viewport = { x = 800, y = 600 } },
		beforeRender = assert(bridge.layout).step,
	})
	placed = runtime
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	local playerGui = assert(assert(runtime.localPlayer):FindFirstChild "PlayerGui")
	table.insert(roots, playerGui)
	local input = Roblox.inputHost.simulated(bridge.environment, {
		playerGui = playerGui,
		inputService = engine.service "UserInputService",
		layout = assert(bridge.layout),
		inset = function()
			return inset
		end,
		library = engine.datatypes,
		activationWindowSeconds = 0.5,
		read = assert(bridge.ui).styled,
	})
	own(input.close)
	local built = Lute.chunk.load(SCENE, { environment = runtime.globals })()
	local object: unknown = Vm.read(built, "button")
	local scene: Scene = {
		button = object,
		shade = Vm.read(built, "shade"),
		set = function(name: string, property: string, value: unknown)
			Vm.invoke(Vm.read(built, "set"), name, property, value)
		end,
		clicks = function(): number
			local count: unknown = Vm.invoke(Vm.read(built, "clicks"))
			return if type(count) == "number" then count else 0
		end,
		mouse = function(button: string, x: number, y: number, down: boolean)
			Vm.invoke(Vm.read(built, "mouse"), button, x, y, down)
		end,
		wheel = function(x: number, y: number, delta: number)
			Vm.invoke(Vm.read(built, "wheel"), x, y, delta)
		end,
	}
	runtime.step(1 / 60)
	local target = Roblox.guiTarget.of(function(): unknown
		return scene.button
	end, {
		playerGui = playerGui,
		guiService = {
			GetGuiInset = function()
				return inset
			end,
		},
	})
	local time = 0
	local clock: Scenario.Clock = {
		now = function(): number
			return time
		end,
		sleep = function(seconds: number)
			for _ = 1, math.max(1, math.round(seconds * 60)) do
				time += 1 / 60
				runtime.step(1 / 60)
			end
		end,
	}
	return {
		scene = scene,
		target = target,
		runtime = runtime,
		spawn = function(work: () -> ())
			bridge.environment.scheduler.spawn(work)
		end,
		press = function(): Scenario.ControlOutcome
			return Scenario.control.press {
				target = target,
				pointer = Scenario.control.mouse({ mouse = scene.mouse, wheel = scene.wheel }, clock),
				timing = {
					clock = clock,
					confirm = function(): boolean
						return scene.clicks() > 0
					end,
					timeoutSeconds = 5,
					confirmSeconds = 0.5,
				},
			}
		end,
	}
end

describe("a GUI object as a control", function()
	it("scrolls a button into view and clicks it through its label", function(own)
		local self = stage(own, INSET)
		local before = assert(self.target.see())
		expect(before.rect):toEqual { x = 120, y = 850 + INSET.Y, width = 120, height = 40 }
		expect(before.shown):toBe(nil)
		expect(before.scroll):toEqual { x = 100, y = 50 + INSET.Y, width = 200, height = 300 }
		local outcome = self.press()
		expect({ outcome.reason, self.scene.clicks() }):toEqual { "confirmed", 1 }
		expect(outcome.scrolls > 1):toBe(true)
		local shown = assert(assert(self.target.see()).shown)
		expect(shown.y >= 50 + INSET.Y and shown.y + shown.height <= 350 + INSET.Y):toBe(true)
	end)

	it("adds the inset on both axes and shows only what every clipping ancestor leaves", function()
		local built = Lute.chunk.load(OBJECTS, {
			environment = { string = string, table = table },
		})()
		local services = Vm.read(built, "services")
		local target = Roblox.guiTarget.of(function(): unknown
			return Vm.read(built, "button")
		end, { playerGui = Vm.read(services, "playerGui"), guiService = Vm.read(services, "guiService") })
		local seen = assert(target.see())
		expect(seen.rect):toEqual { x = 88, y = 286, width = 60, height = 90 }
		expect(seen.shown):toEqual { x = 108, y = 286, width = 40, height = 50 }
		expect(seen.scroll):toBe(nil)
		local reached: { [string]: boolean } = {}
		for _, name in { "label", "active", "button", "box", "inert", "nothing" } do
			Vm.invoke(Vm.read(built, "cover"), name)
			reached[name] = target.reaches { x = 120, y = 300 }
		end
		expect(reached):toEqual {
			label = true,
			active = false,
			button = false,
			box = false,
			inert = true,
			nothing = false,
		}
		expect(Vm.read(Vm.read(built, "asked"), 1)):toEqual { 112, 264 }
	end)

	it("gives the outcomes that the native fixture expects", function(own)
		local self = stage(own, { X = 0, Y = 0 })
		local runtime = self.runtime
		local body = Lute.chunk.load(controlFixture, { environment = runtime.globals })
		local finished, ok, answer: unknown = false, false, nil
		self.spawn(function()
			ok, answer = pcall(body, Scenario.control, Roblox.guiTarget)
			finished = true
		end)
		for _ = 1, 3000 do
			if finished then
				break
			end
			runtime.step(1 / 60)
		end
		assert(ok, if finished then tostring(answer) else "the fixture did not finish")
		expect(answer):toBe(true)
	end)

	it("sees an active shade in front, a hidden ancestor, a disabled button and a missing object", function(own)
		local self = stage(own, INSET)
		self.scene.set("shade", "Visible", true)
		local covered = self.press()
		expect({ covered.reason, covered.presses }):toEqual { "covered", 0 }
		self.scene.set("shade", "Visible", false)
		self.scene.set("list", "Visible", false)
		expect(assert(self.target.see()).visible):toBe(false)
		self.scene.set("list", "Visible", true)
		self.scene.set("screen", "Enabled", false)
		expect(assert(self.target.see()).visible):toBe(false)
		self.scene.set("screen", "Enabled", true)
		self.scene.set("list", "Interactable", false)
		expect(assert(self.target.see()).enabled):toBe(false)
		self.scene.set("list", "Interactable", true)
		self.scene.set("button", "Active", false)
		expect(assert(self.target.see()).enabled):toBe(false)
		self.scene.set("button", "Active", true)
		self.scene.set("shade", "Active", false)
		self.scene.set("shade", "Visible", true)
		self.scene.button = self.scene.shade
		expect(assert(self.target.see()).enabled):toBe(true)
		self.scene.button = nil
		expect(self.target.see()):toBe(nil)
		expect(self.scene.clicks()):toBe(0)
	end)
end)

return nil
