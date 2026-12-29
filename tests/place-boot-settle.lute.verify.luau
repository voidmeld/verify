--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Environment = require "../src/roblox/environment"

local FRAME_SECONDS = 1 / 60
local boot = require("./lib/place-fixture").boot

describe("place boot settleEarly", function()
	it("stops early on a quiescent place and keeps the full budget when disabled", function(own)
		local early = boot(own, {}, {}, { frameSeconds = FRAME_SECONDS, settleEarly = true })
		expect(early.engine.environment.scheduler.clock()):toBeCloseTo(11 * FRAME_SECONDS)
		local full = boot(own, {}, {}, { frameSeconds = FRAME_SECONDS })
		expect(full.engine.environment.scheduler.clock()):toBeCloseTo(249 * FRAME_SECONDS)
		local explicit = boot(own, {}, {}, { frameSeconds = FRAME_SECONDS, frames = 5 })
		expect(explicit.engine.environment.scheduler.clock()):toBeCloseTo(14 * FRAME_SECONDS)
	end)

	it("waits for delayed tasks and temporary frame listeners before settling early", function(own)
		local sources = {
			["main.server.luau"] = table.concat({
				'local RunService = game:GetService("RunService")',
				"local ticks = 0",
				"local conn",
				"conn = RunService.Heartbeat:Connect(function()",
				"	ticks += 1",
				"	if ticks >= 12 then",
				"		conn:Disconnect()",
				"		shared.ticks = ticks",
				"	end",
				"end)",
				"task.delay(0.3, function()",
				"	shared.delayed = true",
				"end)",
			}, "\n"),
		}
		local tree = { ServerScriptService = { Main = { ["$path"] = "main.server.luau" } } }
		local report = boot(own, sources, tree, { frameSeconds = FRAME_SECONDS, settleEarly = true })
		expect(report.diagnostics):toEqual {}
		expect(Environment.read(report.runtime.globals.shared, "ticks")):toBe(12)
		expect(Environment.read(report.runtime.globals.shared, "delayed")):toBe(true)
		local frames = math.round(report.engine.environment.scheduler.clock() / FRAME_SECONDS)
		expect(frames < 60):toBe(true)
	end)

	it("runs the full frame cap when a RunService listener stays connected", function(own)
		local sources = {
			["loop.server.luau"] = table.concat({
				'local RunService = game:GetService("RunService")',
				"shared.count = 0",
				"RunService.Heartbeat:Connect(function()",
				"	shared.count += 1",
				"end)",
			}, "\n"),
		}
		local tree = { ServerScriptService = { Loop = { ["$path"] = "loop.server.luau" } } }
		local report = boot(own, sources, tree, { frameSeconds = FRAME_SECONDS, frames = 12, settleEarly = true })
		expect(report.engine.environment.scheduler.clock()):toBeCloseTo(21 * FRAME_SECONDS)
		expect(Environment.read(report.runtime.globals.shared, "count")):toBe(21)
	end)
end)

return nil
