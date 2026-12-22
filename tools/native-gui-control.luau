--!strict

require "./lib/native-part" "native-gui-control"

local Core = require "../src/core"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local NativeCode = require "./lib/native-code"
local fixture = require "../tests/fixtures/gui-control"

local ROOT = "VerifyGuiControl"

return function()
	local place = Files.temporary "Verify-Gui-Control.rbxlx"
	Lute.place.build {
		output = place,
		roots = { "src/core", "src/roblox", "src/scenario" },
		rootName = ROOT,
	}
	local result = Lute.studio.run {
		place = place,
		worker = "tools/studio-worker.luau",
		context = "Client",
		device = "hd_1080",
		deadlineSeconds = 120,
		code = NativeCode(
			ROOT,
			([[
local root = game:GetService("ReplicatedStorage")[%q]
local Core = require(root.src.core)
local Roblox = require(root.src.roblox)
local Scenario = require(root.src.scenario)
local harness = Core.createHarness { now = os.clock }
harness:case("native control press", function(check)
	check:expect((function(...)
%s
	end)(Scenario.control, Roblox.guiTarget)):toBe(true)
end)
return game:GetService("HttpService"):JSONEncode(Roblox.reportChannel.envelope(runId, harness:run {
	executor = "native-gui-control",
	environment = { engineVersion = version() },
}))
]]):format(ROOT, fixture)
		),
	}
	assert(result.status == "returned", result.detail)
	local report = Core.decode(result.report)
	print(Core.format(report))
	assert(report.total == 1 and report.passed == 1, "a native control press differs from the simulated one")
	print "native control: scroll, cover, disabled and hidden outcomes match the simulated place"
end
