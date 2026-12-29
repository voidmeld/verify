--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local PF = require "./lib/place-fixture"
local W = require "./lib/input-world"
local it, expect, throws, m = Test.it, Test.expect, PF.throws, W.m
local Roblox = require "../src/roblox"

it("moves and destroys plain trees without enumerating them for actions", function(own)
	local _, env = PF.engine(own)
	local folder = env.createInstance "Folder"
	env.createInstance("Folder", { Parent = folder })
	local scans = 0
	env.fakeOn(folder, "GetDescendants", function()
		scans += 1
		return {}
	end)
	folder.Parent = env.root
	folder:Destroy()
	expect(scans):toBe(0)
end)

it("a scriptable input binding feeds its action and refuses other binding types", function(own)
	local engine, env = PF.engine(own)
	local action = env.createInstance("InputAction", { Parent = engine.game })
	local scripted = env.createInstance("InputBinding", {
		Type = Roblox.datatypes.Enum.InputBindingType.Scriptable,
		Parent = action,
	})
	local automatic = env.createInstance("InputBinding", { Parent = action })
	local state = env.method(action, "GetState")
	m(env, scripted, "Fire", true)
	expect(state(action)):toBe(true)
	throws("", env.method(scripted, "Fire"), scripted, 1)
	throws("", env.method(automatic, "Fire"), automatic, false)
	action.Enabled = false
	m(env, scripted, "Fire", false)
	expect(state(action)):toBe(false)
end)

it("scripted input actions retain state and suppress duplicate transitions", function(own)
	local engine, env = PF.engine(own)
	local action = env.createInstance("InputAction", { Parent = engine.game })
	local fire, state = env.method(action, "Fire"), env.method(action, "GetState")
	local events = W.log(env, action, { "Pressed", "Released", "StateChanged" }, function(_, name)
		local current = state(action)
		return name .. ":" .. tostring(current)
	end)
	expect(state(action)):toBe(false)
	action.Enabled = false
	fire(action, true)
	expect(state(action)):toBe(false)
	action.Enabled = true
	fire(action, false)
	fire(action, true)
	fire(action, true)
	fire(action, false)
	fire(action, false)
	expect(events):toEqual { "Pressed:true", "StateChanged:true", "Released:false", "StateChanged:false" }
	throws("", fire, action, 1)
	expect(state(action)):toBe(false)
end)

it("directional input actions validate their state and emit no button events", function(own)
	local engine, env, library = PF.engine(own)
	local entries: { { kind: string, zero: unknown, value: unknown } } = {
		{ kind = "Direction1D", zero = 0, value = 0.5 },
		{ kind = "Direction2D", zero = library.Vector2.zero, value = library.Vector2.new(0.5, -0.5) },
		{ kind = "Direction3D", zero = library.Vector3.zero, value = library.Vector3.new(0.5, -0.5, 0.25) },
	}
	for _, entry in entries do
		local kind = library.Enum.InputActionType[entry.kind]
		local action = env.createInstance("InputAction", { Type = kind, Parent = engine.game })
		local fire, state = env.method(action, "Fire"), env.method(action, "GetState")
		expect(state(action)):toEqual(entry.zero)
		fire(action, entry.value)
		fire(action, entry.value)
		expect(state(action)):toEqual(entry.value)
		expect(env.signalOf(action, "StateChanged").fires()):toBe(2)
		expect(env.signalOf(action, "Pressed").fires()):toBe(0)
		expect(env.signalOf(action, "Released").fires()):toBe(0)
		throws("", fire, action, true)
		expect(state(action)):toEqual(entry.value)
	end
end)

it(
	"input action lifecycle matches the shared Studio sequence",
	Client.matches("Actions", "input-action-probe", 120, { require "./fixtures/input-action-probe" })
)

it("reparenting a container resets its pressed actions and ignores destroyed ones", function(own)
	local engine, env = PF.engine(own)
	local folder = env.createInstance("Folder", { Parent = engine.game })
	local pressed = env.createInstance("InputAction", { Parent = folder })
	local destroyed = env.createInstance("InputAction", { Parent = folder })
	local state = env.method(pressed, "GetState")
	expect(state(pressed)):toBe(false)
	m(env, pressed, "Fire", true)
	expect(state(pressed)):toBe(true)
	local released = W.count(env, destroyed, "Released")
	m(env, destroyed, "Fire", true)
	m(env, destroyed, "Destroy")
	env.step(0)
	local settled = released()
	folder.Parent = nil
	env.step(0)
	expect(state(pressed)):toBe(false)
	expect(released()):toBe(settled)
end)

it("reparenting a container leaves actions outside it pressed", function(own)
	local engine, env = PF.engine(own)
	local inside = env.createInstance("Folder", { Parent = engine.game })
	local outside = env.createInstance("Folder", { Parent = engine.game })
	local held = env.createInstance("InputAction", { Parent = inside })
	local bystander = env.createInstance("InputAction", { Parent = outside })
	local nested = env.createInstance("Folder", { Parent = inside })
	local deep = env.createInstance("InputAction", { Parent = nested })
	for _, action in { held, bystander, deep } do
		m(env, action, "Fire", true)
	end
	inside.Parent = nil
	env.step(0)
	expect(m(env, held, "GetState")):toBe(false)
	expect(m(env, deep, "GetState")):toBe(false)
	expect(m(env, bystander, "GetState")):toBe(true)
end)

it("preferred bindings follow the input device and binding reparenting", function(own)
	local engine, env, library = PF.engine(own)
	local service = engine.service "UserInputService"
	local function prefer(device: string)
		env.poke(service, "PreferredInput", library.Enum.PreferredInput[device])
	end
	prefer "KeyboardAndMouse"
	local container = env.createInstance "Folder"
	local action = env.createInstance("InputAction", { Parent = container })
	local keyboard = env.createInstance("InputBinding", { KeyCode = library.Enum.KeyCode.K, Parent = action })
	local gamepad = env.createInstance("InputBinding", { KeyCode = library.Enum.KeyCode.ButtonX, Parent = action })
	local touch = env.createInstance("InputBinding", { UIButton = env.createInstance "TextButton", Parent = action })
	container.Parent = engine.game
	expect(action.PreferredBinding):toBe(keyboard)
	own(function()
		container:Destroy()
	end)
	local bump, changed = PF.counter()
	local connection = action:GetPropertyChangedSignal("PreferredBinding"):Connect(bump)
	own(function()
		connection:Disconnect()
	end)
	prefer "Gamepad"
	expect(action.PreferredBinding):toBe(gamepad)
	keyboard.DisplayName = "Keyboard"
	local field = env.createInstance("TextBox", { Parent = container })
	for _, text in { "t", "ty", "typ", "type" } do
		field.Text = text
	end
	expect(action.PreferredBinding):toBe(gamepad)
	expect(changed()):toBe(1)
	gamepad.Parent = nil
	expect(action.PreferredBinding):toBe(nil)
	gamepad.Parent = action
	expect(action.PreferredBinding):toBe(gamepad)
	prefer "Touch"
	expect(action.PreferredBinding):toBe(touch)
	local button = touch.UIButton
	touch.UIButton = nil
	expect(action.PreferredBinding):toBe(nil)
	touch.UIButton = button
	expect(action.PreferredBinding):toBe(touch)
	touch:Destroy()
	expect(action.PreferredBinding):toBe(nil)
	prefer "KeyboardAndMouse"
	expect(action.PreferredBinding):toBe(keyboard)
	keyboard.KeyCode = library.Enum.KeyCode.ButtonY
	expect(action.PreferredBinding):toBe(nil)
end)

return nil
