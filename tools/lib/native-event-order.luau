--!strict

local fs = require "@std/fs"

local Core = require "../../src/core"
local Files = require "../../src/lute/files"
local Lute = require "../../src/lute"
local NativeCode = require "./native-code"
local events = require "../../tests/fixtures/event-order"
local frames = require "../../tests/fixtures/frame-order"
local tasks = require "../../tests/fixtures/task-order"

local ROOT = "VerifyEventOrder"
local HEAD = [==[
local root = game:GetService("ReplicatedStorage").VerifyEventOrder
local Core = require(root.src.core)
local Roblox = require(root.src.roblox)
local harness = Core.createHarness { now = os.clock }
]==]
local TAIL = [==[
return game:GetService("HttpService"):JSONEncode(Roblox.reportChannel.envelope(runId, harness:run {
	executor = "native-event-order",
	environment = { engineVersion = version() },
}))
]==]

local function case(name: string, probe: string): string
	return ("harness:case(%q, function(check) check:attach('result.txt', 'text/plain', (function()\n%s\nend)()) end)\n"):format(
		name,
		probe
	)
end

type Run = { context: "Client" | "Server", behavior: "Immediate" | "Deferred" }
local RUNS: { Run } = {
	{ context = "Client", behavior = "Immediate" },
	{ context = "Client", behavior = "Deferred" },
	{ context = "Server", behavior = "Immediate" },
	{ context = "Server", behavior = "Deferred" },
}
local BEHAVIORS = { Immediate = 1, Deferred = 2 }
local WORKSPACE = '<Item class="Workspace">'

local function build(behavior: "Immediate" | "Deferred"): string
	local place = Files.temporary(("Verify-Event-Order-%s.rbxlx"):format(behavior))
	Lute.place.build { output = place, roots = { "src/core", "src/roblox" }, rootName = ROOT }
	local text, count = string.gsub(
		fs.readFileToString(place),
		WORKSPACE,
		('%s<Properties><token name="SignalBehavior2">%d</token></Properties>'):format(WORKSPACE, BEHAVIORS[behavior])
	)
	assert(count == 1, "the place needs one Workspace")
	fs.writeStringToFile(place, text)
	return place
end

return function()
	local places = { Immediate = build "Immediate", Deferred = build "Deferred" }
	for _, run in RUNS do
		local result = Lute.studio.run {
			place = places[run.behavior],
			worker = "tools/studio-worker.luau",
			context = run.context,
			deadlineSeconds = 120,
			code = NativeCode(
				ROOT,
				HEAD .. case("frame order", frames) .. case("event order", events) .. case("task order", tasks) .. TAIL
			),
		}
		assert(result.status == "returned", result.detail)
		local report = Core.decode(result.report)
		print(("%s, %s signals"):format(run.context, run.behavior))
		print(Core.format(report))
		assert(
			report.total == 3 and report.passed == 3,
			("%s frames, or %s events or tasks, ran in another order"):format(run.context, run.behavior)
		)
		for _, row in report.results do
			print(("native %s, %s: %s"):format(row.name, run.context, assert(row.artifacts[1].content)))
		end
		for index = 2, 3 do
			local signals = assert(report.results[index].artifacts[1].content)
			assert(
				string.find(signals, run.behavior, 1, true) == 1,
				"Studio ran " .. signals .. " for " .. run.behavior
			)
		end
	end
end
