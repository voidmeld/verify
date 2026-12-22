--!strict

require "./lib/native-part" "native-scenario"

local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Conformance = require "./lib/scenario-conformance"

return function()
	local place = Files.temporary "Verify-Scenario.rbxlx"
	Lute.place.build { output = place, roots = { "src/core", "src/scenario" }, rootName = Conformance.ROOT }
	local launched, problem = Lute.studio.launch { place = place }
	local opened = assert(launched, "scenario launch failed: " .. tostring(problem))
	local ok, outcome =
		pcall(Lute.studio.checkpoints, opened.session, Conformance.options(opened.directory .. "/frames"))
	opened.close()
	if not ok then
		error(tostring(outcome), 0)
	end
	local problems = Conformance.problems(outcome)
	assert(#problems == 0, "native scenario conformance failed:\n" .. table.concat(problems, "\n"))
	print "native scenario: client and server observers, a held read, a late release and the active clock agree"
end
