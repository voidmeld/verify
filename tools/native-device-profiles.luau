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
	local ok, failure: unknown = pcall(function()
		for round = 1, 2 do
			for _, name in Viewport.PROFILES do
				local view = Viewport.profile(name)
				last = view
				local reply = session.execute("Edit", Viewport.source(view))
				assert(
					reply.ok and reply.text == Viewport.marker(view),
					("device profile %s did not read back in round %d: %s"):format(
						name,
						round,
						tostring(reply.text or reply.detail)
					)
				)
				local checked = session.execute("Edit", Viewport.check(view) .. "\nreturn 'checked'")
				assert(checked.ok and checked.text == "checked", "device profile " .. name .. " did not hold its size")
				print(("native device profile %s: %dx%d"):format(name, view.width, view.height))
			end
		end
	end)
	local view = last
	local reset = if view then session.execute("Edit", Viewport.reset(view)) else nil
	opened.close()
	if not ok then
		error(tostring(failure), 0)
	end
	assert(reset ~= nil and reset.ok and reset.text == "viewport-reset", "device simulator did not reset")
	print "native device profiles: every named profile read back twice in sorted order"
end
