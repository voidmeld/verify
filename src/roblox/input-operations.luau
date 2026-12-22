--!strict

local Core = require "../core"
local Native = require "./experience-host"
local Values = require "./input-values"

local Parse = Values.parse

local function empty(value: unknown): nil
	assert(value == nil, "expected no result")
	return nil
end

local operations = {
	key = Core.operation<<Values.Key, nil>> { kind = "action", name = "input.key", input = Parse.key, output = empty },
	pointer = Core.operation<<Values.Pointer, nil>> {
		kind = "action",
		name = "input.pointer",
		input = Parse.pointer,
		output = empty,
	},
	text = Core.operation<<string, nil>> { kind = "action", name = "input.text", input = Parse.text, output = empty },
	move = Core.operation<<Values.Point, nil>> {
		kind = "action",
		name = "input.move",
		input = Parse.move,
		output = empty,
	},
	wheel = Core.operation<<Values.Wheel, nil>> {
		kind = "action",
		name = "input.wheel",
		input = Parse.wheel,
		output = empty,
	},
	touch = Core.operation<<Values.Touch, nil>> {
		kind = "action",
		name = "input.touch",
		input = Parse.touch,
		output = empty,
	},
	gamepad = Core.operation<<Values.Control, nil>> {
		kind = "action",
		name = "input.gamepad",
		input = Parse.gamepad,
		output = empty,
	},
	stick = Core.operation<<Values.Stick, nil>> {
		kind = "action",
		name = "input.stick",
		input = Parse.stick,
		output = empty,
	},
	trigger = Core.operation<<Values.Trigger, nil>> {
		kind = "action",
		name = "input.trigger",
		input = Parse.trigger,
		output = empty,
	},
}

local function registry(backend: Values.Backend): Native.Registry
	local actions: { [string]: Native.Endpoint } = {}
	local function add<T>(operation: Core.Operation<T, nil>, run: ((T) -> ())?)
		if run == nil then
			return
		end
		local perform = run
		actions[operation.name] = Core.bindOperation(operation, function(value: T): nil
			perform(value)
			return nil
		end)
	end
	add(operations.key, backend.key)
	add(operations.pointer, backend.pointer)
	add(operations.text, backend.text)
	add(operations.move, backend.move)
	add(operations.wheel, backend.wheel)
	add(operations.touch, backend.touch)
	add(operations.gamepad, backend.gamepad)
	add(operations.stick, backend.stick)
	add(operations.trigger, backend.trigger)
	return { actions = actions, queries = {} }
end

return { operations = operations, registry = registry }
