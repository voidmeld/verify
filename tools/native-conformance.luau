--!strict

local process = require "@std/process"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local case = require "../examples/instance-case"

require "./native-ui-layout"()
require "./native-facts"()
require "./native-script-context"()
require "./native-scenario"()
require "./native-gui-control"()
require "./lib/native-input-driver"()
require "./lib/native-event-order"()

local Files = require "../src/lute/files"
local Place = require "../src/lute/place"
local place = process.args[2] or Files.temporary "Verify-Conformance.rbxlx"
local function runBackend(context: "Server" | "Client", code: string, finalCapture: boolean?): Core.BatchOutcome
	Place.build {
		output = place,
		roots = { "src/core", "src/roblox" },
		modules = { "examples/instance-case.luau" },
		rootName = "VerifySemanticFixture",
		request = code,
		logCollectors = true,
	}
	return Lute.studio.run {
		identity = if context == "Server" then { placeId = 123, universeId = 456 } else nil,
		place = place,
		worker = "tools/studio-worker.luau",
		context = context,
		code = code,
		runner = true,
		finalCapture = finalCapture,
	}
end
local result = runBackend(
	"Server",
	[[
assert(game.PlaceId == 123 and game.GameId == 456, 'configured Studio identity must reach the server')
assert(game:GetService('TextChatService').ChatVersion == Enum.ChatVersion.TextChatService, 'generated places must use TextChatService')
local root = game:GetService('ReplicatedStorage').VerifySemanticFixture
local Core = require(root.src.core)
local Roblox = require(root.src.roblox)
local case = require(root.examples['instance-case'])
local report = Core.runCase(case, Roblox.instanceHost.native('server').host)
local broken = Roblox.instanceHost.native('server')
broken.registry.operations.actions['instance.setProperty'] = {run = function() return nil end}
local failed = Core.runCase(case, broken.host)
assert(failed.failed == 1, 'native mutation defect escaped the case')
return game:GetService('HttpService'):JSONEncode(Roblox.reportChannel.envelope(runId, report))
]]
)
assert(result.status == "returned", result.detail)
local report = Core.decode(result.report)
local simulated = Core.runCase(case, Roblox.instanceHost.simulated("server").host)
local parity = Core.observationParity(simulated, report)
print(Core.format(report))
assert(parity.status == "passed", "native observation parity failed")

local timeout = Lute.studio.run {
	place = place,
	worker = "tools/studio-worker.luau",
	deadlineSeconds = 35,
	code = "while true do end",
}
assert(timeout.status == "timed_out", "wedged engine must time out: " .. tostring(timeout.detail))
print "native conformance: server parity, defect detection and enforced timeout passed"

require "./native-logs"()
