--!strict

require "./lib/native-part" "native-gui-control"

local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local NativeRunner = require "./lib/native-runner"
local fixture = require "../tests/fixtures/gui-control"

local ROOT = "VerifyGuiControl"

return function()
	local place = Files.temporary "Verify-Gui-Control.rbxlx"
	Lute.place.build { output = place, roots = { "src/core", "src/roblox", "src/scenario" }, rootName = ROOT }
	local report = NativeRunner {
		place = place,
		root = ROOT,
		executor = "native-gui-control",
		context = "Client",
		device = "hd_1080",
		deadlineSeconds = 120,
		cases = ([[
harness:case("native control press", function(check)
	check:expect((function(...)
%s
	end)(require(root.src.scenario).control, Roblox.guiTarget)):toBe(true)
end)]]):format(fixture),
	}
	assert(report.total == 1 and report.passed == 1, "a native control press differs from the simulated one")
	print "native control: scroll, cover, disabled and hidden outcomes match the simulated place"
end
