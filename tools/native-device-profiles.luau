--!strict

local Lute = require "../src/lute"
local Files = require "../src/lute/files"

local Viewport = Lute.scenario.viewport

return function()
	local place = Files.temporary "Verify-Device-Profiles.rbxlx"
	Lute.place.build { output = place, roots = { "src/core" }, rootName = "VerifyDeviceProfiles" }
	local launched, problem = Lute.studio.launch { place = place }
	local opened = assert(launched, "device profile launch failed: " .. tostring(problem))
	local session = opened.session
	local last: Lute.ScenarioViewport? = nil
	local failures: { string } = {}
	local ok, failure: unknown = pcall(function()
		for round = 1, 2 do
			for _, name in Viewport.PROFILES do
				local view = Viewport.profile(name)
				last = view
				local label = ("native device profile %s round %d"):format(name, round)
				local reply = session.execute("Edit", Viewport.source(view))
				if not reply.ok or reply.text ~= Viewport.marker(view) then
					local detail = tostring(reply.text or reply.detail)
					table.insert(failures, label .. ": " .. detail)
					print(label .. ": FAILED " .. detail)
					continue
				end
				local checked = session.execute("Edit", Viewport.check(view) .. "\nreturn 'checked'")
				if not checked.ok or checked.text ~= "checked" then
					local detail = tostring(checked.text or checked.detail)
					table.insert(failures, label .. " did not hold its size: " .. detail)
					print(label .. ": FAILED " .. detail)
					continue
				end
				print(("%s: %dx%d"):format(label, view.width, view.height))
			end
		end
	end)
	local view = last
	local reset = if view then session.execute("Edit", Viewport.reset(view)) else nil
	opened.close()
	if not ok then
		error(tostring(failure), 0)
	end
	assert(#failures == 0, "device profiles did not read back:\n" .. table.concat(failures, "\n"))
	assert(reset ~= nil and reset.ok and reset.text == "viewport-reset", "device simulator did not reset")
	print "native device profiles: every named profile read back twice in sorted order"
end
