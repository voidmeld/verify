--!strict

local Environment = require "./environment"
local Datatypes = require "./datatypes"
local EnumTypes = require "./datatypes/enum"

type Instance = Environment.Instance
local buttons: { [string]: string } = {
	Two = "DPadLeft",
	Three = "DPadDown",
	Four = "DPadRight",
	Seven = "ButtonY",
	Eight = "ButtonX",
	Nine = "ButtonA",
	Zero = "ButtonB",
	Q = "ButtonSelect",
	R = "ButtonL1",
	O = "ButtonR1",
	E = "ButtonL2",
	P = "ButtonR2",
	F = "ButtonL3",
	H = "ButtonR3",
}
local sticks: { [string]: string } = {
	W = "Thumbstick1",
	A = "Thumbstick1",
	S = "Thumbstick1",
	D = "Thumbstick1",
	I = "Thumbstick2",
	J = "Thumbstick2",
	K = "Thumbstick2",
	L = "Thumbstick2",
}
local controls = {
	"ButtonStart",
	"ButtonA",
	"ButtonSelect",
	"ButtonB",
	"ButtonX",
	"ButtonY",
	"ButtonL1",
	"ButtonR1",
	"ButtonL2",
	"ButtonR2",
	"ButtonL3",
	"ButtonUp",
	"ButtonR3",
	"ButtonLeft",
	"DPadUp",
	"DPadDown",
	"DPadLeft",
	"DPadRight",
	"Thumbstick1",
	"Thumbstick2",
	"ButtonCenter",
	"ButtonBack",
	"ButtonDown",
	"ButtonRight",
}

local STICKS: { [string]: boolean } = { Thumbstick1 = true, Thumbstick2 = true }
local TRIGGERS: { [string]: boolean } = { ButtonL2 = true, ButtonR2 = true }
local STICK_KEYS: { [string]: { right: string, left: string, up: string, down: string } } = {
	Thumbstick1 = { right = "D", left = "A", up = "W", down = "S" },
	Thumbstick2 = { right = "L", left = "J", up = "I", down = "K" },
}
local BUTTON_KEYS: { [string]: string } = {}
for key, control in buttons do
	BUTTON_KEYS[control] = key
end

local function create(
	env: Environment.Environment,
	library: Datatypes.Library,
	input: (unknown) -> Instance,
	emit: (string, Instance) -> (),
	settled: ((code: string, value: number) -> ())?
)
	local states: { [string]: { Instance } } = {}
	local held: { [string]: number } = {}
	local function state(kind: unknown): { Instance }
		assert(EnumTypes.isItem(kind) and EnumTypes.enumType(kind) == "UserInputType", "expected Enum.UserInputType")
		local name = tostring(kind):match "([^%.]+)$" or ""
		if not name:match "^Gamepad[1-8]$" or kind ~= library.Enum.UserInputType:FromName(name) then
			return {}
		end
		local entries = states[name]
		if entries == nil then
			entries = {}
			for _, code in controls do
				local object = input(kind)
				env.publish(object, "KeyCode", library.Enum.KeyCode:FromName(code))
				env.publish(object, "UserInputState", library.Enum.UserInputState.End)
				table.insert(entries, object)
			end
			states[name] = entries
		end
		return table.clone(entries)
	end
	local function find(control: string): Instance
		for _, candidate in state(library.Enum.UserInputType.Gamepad1) do
			if env.propertyOf(candidate, "KeyCode") == library.Enum.KeyCode:FromName(control) then
				return candidate
			end
		end
		error("unsupported_simulated_input: unknown controller control " .. control, 0)
	end
	local function change(control: string, x: number, y: number, z: number)
		local target = find(control)
		local before = env.propertyOf(target, "Position")
		local beforeX, beforeY, beforeZ =
			Environment.read(before, "X"), Environment.read(before, "Y"), Environment.read(before, "Z")
		assert(type(beforeX) == "number" and type(beforeY) == "number" and type(beforeZ) == "number")
		if beforeX == x and beforeY == y and beforeZ == z then
			return
		end
		env.publish(target, "Position", library.Vector3.new(x, y, z))
		env.publish(target, "Delta", library.Vector3.new(x - beforeX, y - beforeY, z - beforeZ))
		local analog, trigger = STICKS[control] == true, TRIGGERS[control] == true
		local ended = x == 0 and y == 0 and z == 0
		if trigger then
			env.publish(target, "UserInputState", library.Enum.UserInputState.Change)
			emit("InputChanged", target)
			env.publish(target, "Delta", library.Vector3.zero)
		end
		if not trigger or ended or beforeZ == 0 then
			local phase = if ended then "End" elseif analog then "Change" else "Begin"
			env.publish(target, "UserInputState", library.Enum.UserInputState:FromName(phase))
			emit(if ended then "InputEnded" elseif analog then "InputChanged" else "InputBegan", target)
		end
		if trigger and settled then
			settled(control, z)
		end
	end
	local function axis(positive: string, negative: string): number
		return (held[positive] or 0) - (held[negative] or 0)
	end
	local function key(code: string, down: boolean)
		if code == "One" or code == "Tab" then
			error(
				"VirtualInput::SendKey: key is permanently bound to a CoreGUI core action. VirtualInput cannot process this key.",
				0
			)
		end
		if code == "U" then
			error("unsupported_simulated_input: virtual controller system menu", 0)
		end
		local control = buttons[code] or sticks[code]
		local value = if down then 1 else 0
		if control == nil or (sticks[code] == nil and (held[code] or 0) == value) then
			return
		end
		held[code] = if sticks[code] then (held[code] or 0) + (if down then 1 else -1) else value
		local x, y, z = 0, 0, if down then 1 else 0
		if control == "Thumbstick1" then
			x, y, z = axis("D", "A"), axis("W", "S"), 0
		elseif control == "Thumbstick2" then
			x, y, z = axis("L", "J"), axis("I", "K"), 0
		end
		change(control, x, y, z)
	end
	return {
		state = state,
		key = key,
		change = change,
		isDown = function(control: string): boolean
			local z = Environment.read(env.propertyOf(find(control), "Position"), "Z")
			return type(z) == "number" and z > 0
		end,
	}
end

return {
	create = create,
	STICKS = STICKS,
	TRIGGERS = TRIGGERS,
	CONTROLS = controls,
	STICK_KEYS = STICK_KEYS,
	BUTTON_KEYS = BUTTON_KEYS,
}
