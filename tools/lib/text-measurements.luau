--!strict

local json = require "@std/json"

local function numbers(value: json.Value, label: string): { json.Value }
	local list = assert(json.asArray(value), label .. " needs an array")
	assert(#list == 100, label .. " needs 100 sizes")
	local result: { json.Value } = {}
	for _, entry in list do
		assert(type(entry) == "number" and entry >= 0, label .. " needs non-negative numbers")
		table.insert(result, entry)
	end
	return result
end

local function refresh(face: json.Object, capture: json.Object): json.Object
	local recorded = assert(json.asObject(face.measurements), "the face records no measurements")
	local version = capture.engineVersion
	assert(type(version) == "string" and version ~= "", "the capture names no engine version")
	assert(capture.uniformHeights == true, "native heights differ between measured strings at one size")
	local widths = assert(json.asObject(capture.widths), "the capture holds no widths")
	local measurements = json.object {}
	for text in recorded do
		if type(text) == "string" then
			measurements[text] = numbers(widths[text], "the capture of " .. text)
		end
	end
	for text in widths do
		assert(type(text) ~= "string" or measurements[text] ~= nil, "the capture measures an unrecorded string")
	end
	local result = table.clone(face)
	result.measurements = measurements
	result.measurementHeights = numbers(capture.heights, "the captured heights")
	result.measurementEngineVersion = version
	return result
end

return { refresh = refresh }
