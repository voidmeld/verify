--!strict

local Test = require "./harness"
local PF = require "./lib/place-fixture"
local it, expect = Test.it, Test.expect

local Lute = require "../src/lute"
local fixture = require "./fixtures/script-context"

for _, mode in { "default", "legacy", "modern" } do
	it("boots " .. mode .. " scripts only in their native contexts and locations", function(own)
		local legacy = mode ~= "modern"
		local project = fixture.project(if mode == "default" then nil else legacy)
		local sources = table.clone(fixture.sources)
		sources["fixture.project.json"] = Lute.encode(project)
		local report = PF.boot(own, sources, nil, {
			projectPath = "fixture.project.json",
			frames = 1,
			observe = function(stage, view)
				if stage == "server" or stage == "client" then
					local source = "local modern = "
						.. tostring(not legacy)
						.. "\nlocal side = "
						.. string.format("%q", if stage == "server" then "Server" else "Client")
						.. "\n"
						.. fixture.assertions
					expect(Lute.chunk.load(source, { environment = view.runtime.globals })()):toBe(true)
				end
			end,
		})
		expect(report.diagnostics):toEqual {}
		expect(#report.serverScripts):toBe(if legacy then 2 else 5)
		expect(#report.clientScripts):toBe(if legacy then 4 else 6)
	end)
end

return nil
