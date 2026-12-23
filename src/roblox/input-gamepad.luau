--!strict

local Controls = require "./input-controls"
local Environment = require "./environment"
local Datatypes = require "./datatypes"
local EnumTypes = require "./datatypes/enum"

type Instance = Environment.Instance
local function create(
	env: Environment.Environment,
	library: Datatypes.Library,
	input: (unknown) -> Instance,
	emit: (string, Instance) -> (),
	settled: ((code: string, value: number) -> ())?
)
	local states: { [string]: { Instance } } = {}
	local byCode: { [string]: { [unknown]: Instance } } = {}
	local held: { [string]: number } = {}
	local function ensure(kind: EnumTypes.EnumItem): ({ Instance }?, { [unknown]: Instance }?)
		local name = kind.Name
		if not name:match "^Gamepad[1-8]$" then
			return nil, nil
		end
		local entries = states[name]
		if entries == nil then
			local list, map: { [unknown]: Instance } = {}, {}
			for _, code in Controls.CONTROLS do
				local object, keyCode = input(kind), library.Enum.KeyCode:FromName(code)
				env.publish(object, "KeyCode", keyCode)
				env.publish(object, "UserInputState", library.Enum.UserInputState.End)
				table.insert(list, object)
				if keyCode ~= nil then
					map[keyCode] = object
				end
			end
			states[name], byCode[name] = list, map
			return list, map
		end
		return entries, byCode[name]
	end
	local function state(kind: EnumTypes.EnumItem): { Instance }
		local entries = ensure(kind)
		return if entries then table.clone(entries) else {}
	end
	local function find(code: unknown): Instance?
		local _, map = ensure(library.Enum.UserInputType.Gamepad1)
		return if map and code ~= nil then map[code] else nil
	end
	local function change(control: string, x: number, y: number, z: number)
		local target = find(library.Enum.KeyCode:FromName(control))
		if target == nil then
			error("unsupported_simulated_input: unknown controller control " .. control, 0)
		end
		local before = env.propertyOf(target, "Position")
		local bx, by, bz = Environment.read(before, "X"), Environment.read(before, "Y"), Environment.read(before, "Z")
		assert(type(bx) == "number" and type(by) == "number" and type(bz) == "number")
		if bx == x and by == y and bz == z then
			return
		end
		env.publish(target, "Position", library.Vector3.new(x, y, z))
		env.publish(target, "Delta", library.Vector3.new(x - bx, y - by, z - bz))
		local analog, trigger = Controls.STICKS[control] == true, Controls.TRIGGERS[control] == true
		local ended = x == 0 and y == 0 and z == 0
		if trigger then
			env.publish(target, "UserInputState", library.Enum.UserInputState.Change)
			emit("InputChanged", target)
			env.publish(target, "Delta", library.Vector3.zero)
		end
		if not trigger or ended or bz == 0 then
			local phase = if ended then "End" elseif analog then "Change" else "Begin"
			env.publish(target, "UserInputState", library.Enum.UserInputState:FromName(phase))
			emit(if ended then "InputEnded" elseif analog then "InputChanged" else "InputBegan", target)
		end
		if trigger and settled then
			settled(control, z)
		end
	end
	local function axis(pos: string, neg: string): number
		return (held[pos] or 0) - (held[neg] or 0)
	end
	local function key(code: string, down: boolean)
		if code == "One" or code == "Tab" then
			error(
				"VirtualInput::SendKey: key is permanently bound to a CoreGUI core action. VirtualInput cannot process this key.",
				0
			)
		elseif code == "U" then
			error("unsupported_simulated_input: virtual controller system menu", 0)
		end
		local control = Controls.BUTTONS[code] or Controls.STICK_AXES[code]
		local value = if down then 1 else 0
		if control == nil or (Controls.STICK_AXES[code] == nil and (held[code] or 0) == value) then
			return
		end
		held[code] = if Controls.STICK_AXES[code] then (held[code] or 0) + (if down then 1 else -1) else value
		local x, y, z = 0, 0, value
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
		isDown = function(code: unknown): boolean
			local target = find(code)
			local z = if target then Environment.read(env.propertyOf(target, "Position"), "Z") else 0
			return type(z) == "number" and z > 0
		end,
	}
end

return { create = create }
