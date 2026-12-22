--!strict

local Core = require "../../src/core"
local Files = require "../../src/lute/files"
local Lute = require "../../src/lute"
local NativeCode = require "./native-code"
local events = require "../../tests/fixtures/event-order"
local frames = require "../../tests/fixtures/frame-order"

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

return function()
	local place = Files.temporary "Verify-Event-Order.rbxlx"
	Lute.place.build { output = place, roots = { "src/core", "src/roblox" }, rootName = ROOT }
	local contexts: { "Client" | "Server" } = { "Client", "Server" }
	for _, context in contexts do
		local result = Lute.studio.run {
			place = place,
			worker = "tools/studio-worker.luau",
			context = context,
			deadlineSeconds = 120,
			code = NativeCode(ROOT, HEAD .. case("frame order", frames) .. case("event order", events) .. TAIL),
		}
		assert(result.status == "returned", result.detail)
		local report = Core.decode(result.report)
		print(Core.format(report))
		assert(report.total == 2 and report.passed == 2, context .. " frames or events ran in another order")
		for _, row in report.results do
			print(("native %s, %s: %s"):format(row.name, context, assert(row.artifacts[1].content)))
		end
	end
end
