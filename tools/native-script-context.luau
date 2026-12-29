--!strict

require "./lib/native-part" "native-script-context"

local fs = require "@std/fs"
local Lute = require "../src/lute"
local Eval = require "../src/agent-eval"
local Files = require "../src/lute/files"
local fixture = require "../tests/fixtures/script-context"
local NativeRunner = require "./lib/native-runner"

return function()
	local directory = Files.claimDirectory(Files.temporary "verify-script-context")
	local services = Eval.lute.services()
	local sides: { "Server" | "Client" } = { "Server", "Client" }
	local ok, failure = pcall(function()
		for path, source in fixture.sources do
			fs.writeStringToFile(directory .. "/" .. path, source)
		end
		for _, legacy in { true, false } do
			local project, base = directory .. "/fixture.project.json", directory .. "/fixture.rbxlx"
			fs.writeStringToFile(project, Lute.encode(fixture.project(legacy)))
			local built = services.execute { argv = { "rojo", "build", project, "-o", base }, deadlineSeconds = 60 }
			assert(built.started and built.exitcode == 0 and not built.timedOut, built.stderr)
			local place = directory .. "/bundled.rbxlx"
			Lute.place.build {
				output = place,
				basePlace = base,
				roots = { "src/core", "src/roblox" },
				rootName = "VerifyScriptContext",
			}
			for _, side in sides do
				local report = NativeRunner {
					place = place,
					root = "VerifyScriptContext",
					executor = "native-script-context",
					context = side,
					deadlineSeconds = 120,
					cases = ([[
harness:case("native script context", function(check)
    task.wait(0.2)
    check:expect((function()
local modern = %s
local side = %q
%s
    end)()):toBe(true)
end)]]):format(tostring(not legacy), side, fixture.assertions),
				}
				assert(report.total == 1 and report.passed == 1, "native script context conformance failed")
			end
		end
	end)
	fs.removeDirectory(directory, { recursive = true })
	assert(ok, tostring(failure))
end
