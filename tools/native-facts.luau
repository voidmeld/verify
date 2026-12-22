--!strict

require "./lib/native-part" "native-facts"

local fs = require "@std/fs"
local json = require "@std/json"
local Archive = require "../src/lute/text-metrics-archive"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Check = require "./lib/native-check"
local Facts = require "./lib/native-facts"
local Faces = require "./lib/text-faces"

local Viewport = Lute.scenario.viewport

local DATA = ".lute/tmp/native-facts"
local FIXTURES = "tests/fixtures/"

local function recorded(path: string): json.Object
	return assert(json.asObject(json.deserialize(fs.readFileToString(path))), path .. " is not a recorded object")
end

local function checkProfiles(session: Facts.Session, result: Facts.Outcome)
	local first = Viewport.profile(Viewport.PROFILES[1])
	local current = session.execute("Edit", Viewport.scaling(first))
	local mode = Viewport.scalingMode(current.text)
	if mode == nil then
		result.failed("device simulator scaling mode", current.text or current.detail)
		return
	end
	for round = 1, 2 do
		for _, name in Viewport.PROFILES do
			local view = Viewport.profile(name)
			local label = ("native device profile %s round %d"):format(name, round)
			local reply = session.execute("Edit", Viewport.source(view))
			if not reply.ok or reply.text ~= Viewport.marker(view) then
				result.failed(label, reply.text or reply.detail)
				continue
			end
			local checked = session.execute("Edit", Viewport.check(view) .. "\nreturn 'checked'")
			if not checked.ok or checked.text ~= "checked" then
				result.failed(label .. " did not hold its size", checked.text or checked.detail)
				continue
			end
			print(`{label}: {view.width}x{view.height}`)
		end
	end
	local reset = session.execute("Edit", Viewport.reset(first, mode))
	if not reset.ok or reset.text ~= "viewport-reset" then
		result.failed("device simulator reset", reset.text or reset.detail)
	end
end

local function checkAll(session: Facts.Session, result: Facts.Outcome)
	local entered, detail = Facts.enter(session, "Client")
	if not entered then
		result.failed("play", detail)
		return
	end
	local wantedLabels, wantedDevices =
		recorded(FIXTURES .. "text-label-readings.json"), recorded(FIXTURES .. "device-readings.json")
	local scale, unmeasured = Facts.displayScale(session)
	if scale ~= wantedLabels.displayScale or scale ~= wantedDevices.displayScale then
		result.failed(
			"display scale",
			if scale == nil
				then unmeasured
				else ("the recorded facts hold at display scale %s and this display is at %s; Studio must run on such a display"):format(
					tostring(wantedLabels.displayScale),
					tostring(scale)
				)
		)
		return
	end
	local options: Facts.Options = { directory = DATA, log = function() end }
	for _, face in Faces.faces do
		local label = "native text " .. face.name
		local comparison, problem = Facts.compareFace(session, options, face)
		local facts = if comparison ~= nil then json.asObject(comparison.facts) else nil
		if facts == nil then
			result.failed(label, problem)
		elseif facts.differing ~= 0 then
			result.failed(label, tostring(facts.description))
		else
			print(`{label}: {tostring(facts.compared)} measurements agree`)
		end
	end
	local labels, problem = Facts.captureLabels(session, require "../tests/fixtures/text-label-cases")
	if labels == nil then
		result.failed("native text labels", problem)
	else
		for _, difference in Check.compared("native text labels", wantedLabels.facts, labels.facts) do
			result.failed("native text labels", difference)
		end
		print(`native text labels: {#assert(json.asArray(labels.facts))} readings compared`)
	end
	local devices = Facts.captureDevices(session, nil, function() end, result)
	if devices ~= nil then
		devices.engineVersion, devices.displayScale = wantedDevices.engineVersion, scale
		for _, difference in Check.compared("native devices", wantedDevices, devices) do
			result.failed("native devices", difference)
		end
		print "native devices: every built-in simulator device compared"
	end
	checkProfiles(session, result)
end

return function()
	fs.createDirectory(DATA, { makeParents = true })
	for _, entry in fs.listDirectory(DATA) do
		fs.remove(DATA .. "/" .. entry.name)
	end
	for name, read in Archive.open(fs.readFileToString "src/lute/fixtures/text/metrics.json") do
		fs.writeStringToFile(`{DATA}/{name}.luau`, "return " .. string.format("%q", json.serialize(read())))
	end
	local place = Files.temporary "Verify-Native-Conformance.rbxlx"
	Lute.place.build {
		output = place,
		roots = { "src/core", DATA },
		modules = { "tools/lib/text-conformance.luau" },
		rootName = Facts.ROOT,
	}
	local launched, problem = Lute.studio.launch {
		place = place,
		device = "hd_1080",
		launchSeconds = 300,
		callSeconds = 90,
		runSeconds = 1800,
	}
	local opened = assert(launched, "native facts launch failed: " .. tostring(problem))
	local session = Facts.session(opened.session)
	local result = Facts.outcome(function(line: string)
		print(line)
	end)
	local ok, failure: unknown = pcall(checkAll, session, result)
	opened.close()
	if not ok then
		error(tostring(failure), 0)
	end
	assert(#result.failures == 0, ("%d recorded facts differ from the live engine"):format(#result.failures))
	print "native facts: every recorded text face, label and device agrees with the live engine"
end
