--!strict

local json = require "@std/json"
local Facts = require "../../src/roblox/device-facts"
local Values = require "../../src/roblox/ui-values"

local TURNED = "Portrait"
local FLAGS = { "touch", "keyboard", "mouse", "gamepad", "tenFoot" }

local function object(value: json.Value, label: string): json.Object
	return assert(json.asObject(value), label .. " is missing from the device capture")
end

local function numbers(value: json.Value, label: string): { number }
	local result: { number } = {}
	for _, entry in assert(json.asArray(value), label .. " is missing from the device capture") do
		table.insert(result, Values.number(entry))
	end
	return result
end

local function names(value: json.Object): { string }
	local result: { string } = {}
	for name in value do
		if type(name) == "string" then
			table.insert(result, name)
		end
	end
	table.sort(result)
	return result
end

local function trimOf(orientation: string, requests: json.Value): { number }?
	local trim: { number }? = nil
	for _, entry in json.asArray(requests) or {} do
		local request = numbers(entry, "a requested size")
		local across, down = request[1], request[2]
		if orientation == TURNED then
			across, down = down, across
		end
		local found = { across - request[3], down - request[4] }
		if trim ~= nil and (trim[1] ~= found[1] or trim[2] ~= found[2]) then
			return nil
		end
		trim = found
	end
	return trim
end

local function displaySize(value: json.Value, id: string): "Small" | "Medium" | "Large"
	if value == "Small" then
		return "Small"
	elseif value == "Medium" then
		return "Medium"
	end
	assert(value == "Large", `{id} has no known display size: {tostring(value)}`)
	return "Large"
end

local function profile(id: string, reading: json.Object): Facts.Profile
	local shapes, requests = object(reading.shapes, id .. " shapes"), object(reading.requests, id .. " requests")
	local result: { [string]: Facts.Shape } = {}
	local shared: json.Object? = nil
	for _, orientation in names(shapes) do
		local label = `{id} {orientation}`
		local facts = object(shapes[orientation], label)
		for _, key in { "displaySize", "preferredInput", "touch", "keyboard", "mouse", "gamepad", "tenFoot" } do
			assert(
				shared == nil or shared[key] == facts[key],
				`{id} changes {key} between orientations; the device facts hold one value per device`
			)
		end
		shared = facts
		local viewport = numbers(facts.viewport, label .. " viewport")
		local inset, topbar = numbers(facts.guiInset, label .. " inset"), numbers(facts.topbar, label .. " topbar")
		assert(
			topbar[3] == viewport[1],
			`{label} has a topbar that ends at {topbar[3]} in a viewport {viewport[1]} wide; capture the devices again in a fresh Play session`
		)
		local none = numbers(object(facts.areas, label .. " areas").None, label .. " full area")
		result[orientation] = {
			viewport = viewport,
			trim = trimOf(orientation, requests[orientation]),
			notch = { -none[1], -none[2] - inset[2], none[3] - viewport[1], none[4] - viewport[2] + inset[2] },
			topbar = { topbar[1], inset[2] },
		}
	end
	local facts = assert(shared, `{id} has no captured shape`)
	local info = json.asObject(reading.info)
	assert(
		facts.gamepad == true or info == nil or info.form ~= "Console",
		`{id} is a console without a gamepad; its virtual gamepad was still changing, so capture the devices again`
	)
	return {
		orientation = if result[TURNED] then Values.string(reading.orientation) else nil,
		displaySize = displaySize(facts.displaySize, id),
		preferredInput = Values.string(facts.preferredInput),
		touch = facts.touch == true,
		keyboard = facts.keyboard == true,
		mouse = facts.mouse == true,
		gamepad = facts.gamepad == true,
		tenFoot = facts.tenFoot == true,
		shapes = result,
	}
end

local function list(values: { number }): string
	local parts: { string } = {}
	for _, value in values do
		table.insert(parts, tostring(if value == 0 then 0 else value))
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

local function shapeSource(shape: Facts.Shape): string
	local trim, notch, topbar = if shape.trim then list(shape.trim) else "nil", list(shape.notch), list(shape.topbar)
	if trim .. notch .. topbar == "{ 0, 0 }{ 0, 0, 0, 0 }{ 164, 58 }" then
		return `plain({table.concat(shape.viewport, ", ")})`
	end
	return `shape({list(shape.viewport)}, {trim}, {notch}, {topbar})`
end

local function profileSource(entry: Facts.Profile, flags: string): string
	local size, input, orientation, shapes = entry.displaySize, entry.preferredInput, entry.orientation, entry.shapes
	local fields: { string } = {}
	for name, shape in shapes do
		table.insert(fields, `{name} = {shapeSource(shape)}`)
	end
	table.sort(fields)
	local fixed, left, right, portrait = shapes.fixed, shapes.LandscapeLeft, shapes.LandscapeRight, shapes[TURNED]
	if fixed and #fields == 1 and orientation == nil then
		return ("still(%q, %q, %q, %s)"):format(size, input, flags, shapeSource(fixed))
	end
	if left and right and portrait and #fields == 3 and orientation == TURNED and input .. flags == "Touchtouch" then
		local landscape = shapeSource(left)
		if landscape == shapeSource(right) then
			return ("handset(%q, %s, %s)"):format(size, landscape, shapeSource(portrait))
		end
	end
	local turned = if orientation then ("%q"):format(orientation) else "nil"
	return ("profile(%s, %q, %q, %q, {\n%s\n})"):format(turned, size, input, flags, table.concat(fields, ",\n"))
end

local function source(profiles: { [string]: Facts.Profile }, engineVersion: string, template: string): string
	local start = string.find(template, "local profiles: ", 1, true)
	assert(start ~= nil, "the device facts module declares its profiles")
	local lines = { "local profiles: { [string]: Profile } = {" }
	local ids: { string } = {}
	for id in profiles do
		table.insert(ids, id)
	end
	table.sort(ids)
	for _, id in ids do
		local entry = profiles[id]
		local flags: { string } = {}
		for index, on in { entry.touch, entry.keyboard, entry.mouse, entry.gamepad, entry.tenFoot } do
			if on then
				table.insert(flags, FLAGS[index])
			end
		end
		local key = if string.match(id, "^[%a_][%w_]*$") then id else ("[%q]"):format(id)
		table.insert(lines, `{key} = {profileSource(entry, table.concat(flags, " "))},`)
	end
	table.insert(lines, "}")
	table.insert(lines, ("\nreturn { engineVersion = %q, profiles = profiles }"):format(engineVersion))
	return string.sub(template, 1, start - 1) .. table.concat(lines, "\n") .. "\n"
end

return { profile = profile, source = source, names = names }
