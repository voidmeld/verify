--!strict

local Core = require "../../src/core"
local Lute = require "../../src/lute"
local NativeCode = require "./native-code"

export type Suite = {
	place: string,
	root: string,
	executor: string,
	context: "Client" | "Server",
	device: string?,
	deadlineSeconds: number,
	cases: string,
}

local HEAD = [==[
local root = game:GetService("ReplicatedStorage")[%q]
local Core = require(root.src.core)
local Roblox = require(root.src.roblox)
local harness = Core.createHarness { now = os.clock }
]==]
local TAIL = [==[

return game:GetService("HttpService"):JSONEncode(Roblox.reportChannel.envelope(runId, harness:run {
	executor = %q,
	environment = { engineVersion = version() },
}))
]==]

return function(suite: Suite): Core.Report
	local result = Lute.studio.run {
		place = suite.place,
		worker = "tools/studio-worker.luau",
		context = suite.context,
		device = suite.device,
		deadlineSeconds = suite.deadlineSeconds,
		code = NativeCode(suite.root, HEAD:format(suite.root) .. suite.cases .. TAIL:format(suite.executor)),
	}
	assert(result.status == "returned", result.detail)
	local report = Core.decode(result.report)
	print(Core.format(report))
	return report
end
