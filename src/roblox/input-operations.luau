--!strict

local Core = require "../core"
local Native = require "./experience-host"
local Values = require "./input-values"

local Parse = Values.parse

local function empty(value: unknown): nil
	assert(value == nil, "expected no result")
	return nil
end

local function op<T>(name: string, input: (unknown) -> T): Core.Operation<T, nil>
	return Core.operation<<T, nil>> { kind = "action", name = "input." .. name, input = input, output = empty }
end

local operations = {
	key = op("key", Parse.key),
	pointer = op("pointer", Parse.pointer),
	text = op("text", Parse.text),
	move = op("move", Parse.move),
	wheel = op("wheel", Parse.wheel),
	touch = op("touch", Parse.touch),
	gamepad = op("gamepad", Parse.gamepad),
	stick = op("stick", Parse.stick),
	trigger = op("trigger", Parse.trigger),
}

local function registry(backend: Values.Backend): Native.Registry
	local actions: { [string]: Native.Endpoint } = {}
	local function add<T>(operation: Core.Operation<T, nil>, run: ((T) -> ())?)
		if run == nil then
			return
		end
		actions[operation.name] = Core.bindOperation(operation, function(value: T): nil
			run(value)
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
