--!strict

local json = require "@std/json"
local Facts = require "../../src/roblox/device-facts"
local Values = require "../../src/roblox/ui-values"

local TURNED = "Portrait"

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
			notch = {
				-none[1],
				-none[2] - inset[2],
				none[3] - viewport[1],
				none[4] - viewport[2] + inset[2],
			},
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
		table.insert(lines, if string.match(id, "^[%a_][%w_]*$") then `{id} = \{` else ("[%q] = {"):format(id))
		if entry.orientation ~= nil then
			table.insert(lines, ("orientation = %q,"):format(entry.orientation))
		end
		table.insert(lines, ("displaySize = %q,"):format(entry.displaySize))
		table.insert(lines, ("preferredInput = %q,"):format(entry.preferredInput))
		table.insert(lines, `touch = {entry.touch},`)
		table.insert(lines, `keyboard = {entry.keyboard},`)
		table.insert(lines, `mouse = {entry.mouse},`)
		table.insert(lines, `gamepad = {entry.gamepad},`)
		table.insert(lines, `tenFoot = {entry.tenFoot},`)
		table.insert(lines, "shapes = {")
		local orientations: { string } = {}
		for orientation in entry.shapes do
			table.insert(orientations, orientation)
		end
		table.sort(orientations)
		for _, orientation in orientations do
			local shape = entry.shapes[orientation]
			table.insert(
				lines,
				("%s = { viewport = %s, %snotch = %s, topbar = %s },"):format(
					orientation,
					list(shape.viewport),
					if shape.trim then "trim = " .. list(shape.trim) .. ", " else "",
					list(shape.notch),
					list(shape.topbar)
				)
			)
		end
		table.insert(lines, "},\n},")
	end
	table.insert(lines, "}")
	table.insert(lines, ("\nreturn { engineVersion = %q, profiles = profiles }"):format(engineVersion))
	return string.sub(template, 1, start - 1) .. table.concat(lines, "\n") .. "\n"
end

return { profile = profile, source = source, names = names }
