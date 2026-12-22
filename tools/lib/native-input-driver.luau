--!strict

local Core = require "../../src/core"
local Files = require "../../src/lute/files"
local Lute = require "../../src/lute"
local NativeCode = require "./native-code"

local FIXTURES = { "tests/fixtures/input-device-mouse.luau", "tests/fixtures/input-device-touches.luau" }
local CODE = [==[
local root = game:GetService("ReplicatedStorage").VerifyInputDriver
local Core = require(root.src.core)
local Roblox = require(root.src.roblox)
local fixtures = root.tests.fixtures
local simulator = game:GetService("StudioDeviceSimulatorService")
local harness = Core.createHarness { now = os.clock }
local function drive(name, body)
	harness:case(name, function(check)
		local driver = assert(Roblox.inputHost.native(), "UserInputService:CreateVirtualInput is unavailable")
		check:defer(driver.close)
		local wrong = body(Roblox.inputHost.device(driver))
		if #wrong > 0 then
			check:attach("differences.txt", "text/plain", table.concat(wrong, "\n"))
		end
		check:expect(#wrong):toBe(0)
	end)
end
drive("native device mouse", require(fixtures["input-device-mouse"]))
drive("native device touches", function(device)
	simulator:SetDeviceAsync("iphone_14")
	simulator:SetOrientationAsync(Enum.ScreenOrientation.LandscapeLeft)
	task.wait(1)
	local ok, result = pcall(require(fixtures["input-device-touches"]), device)
	simulator:StopSimulationAsync()
	assert(ok, result)
	return result
end)
return game:GetService("HttpService"):JSONEncode(Roblox.reportChannel.envelope(runId, harness:run {
	executor = "native-input-driver",
	environment = { engineVersion = version() },
}))
]==]

return function()
	local place = Files.temporary "Verify-Input-Driver.rbxlx"
	Lute.place.build {
		output = place,
		roots = { "src/core", "src/roblox" },
		modules = FIXTURES,
		rootName = "VerifyInputDriver",
	}
	local result = Lute.studio.run {
		place = place,
		worker = "tools/studio-worker.luau",
		context = "Client",
		device = "hd_1080",
		deadlineSeconds = 120,
		code = NativeCode("VerifyInputDriver", CODE),
	}
	assert(result.status == "returned", result.detail)
	local report = Core.decode(result.report)
	print(Core.format(report))
	for _, case in report.results do
		for _, artifact in case.artifacts do
			print(case.name .. "\n  " .. string.gsub(artifact.content or "", "\n", "\n  "))
		end
	end
	assert(
		report.total == #FIXTURES and report.passed == #FIXTURES,
		"the native input driver differs from the simulated one"
	)
	print "native input driver: mouse and simultaneous touch rows match the simulated driver"
end
