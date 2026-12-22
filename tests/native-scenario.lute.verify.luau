--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local temporary = require "./temporary"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Conformance = require "../tools/lib/scenario-conformance"

local function answered(ok: boolean, value: string): Lute.StudioResponse
	return {
		ok = ok,
		delivery = "answered",
		refused = false,
		expired = false,
		text = if ok then value else nil,
		detail = if ok then nil else value,
	}
end

local function drive(own: (() -> ()) -> (), directory: string): Lute.StudioCheckpointOutcome
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local boot = Roblox.bootPlace({
		projectPath = "tests/fixtures/scenario-place/default.project.json",
		identity = { universeId = 0, placeId = 0, placeVersion = 0 },
		subject = { name = "Visitor", userId = 7, jobId = "scenario-conformance" },
		aliases = {},
		firstViewport = { x = 800, y = 600 },
		finalViewport = { x = 800, y = 600 },
		frames = 1,
		engineProvidedInput = false,
	}, {
		newEngine = bridge.placeEngine,
		host = Lute.fixture.host,
		cache = Roblox.createPlaceCache(Lute.fixture.host),
		files = Lute.fixture.files,
	})
	local runtime = boot.runtime
	local scheduler = boot.engine.environment.scheduler
	own(function()
		for index = #runtime.closeHandlers, 1, -1 do
			runtime.closeHandlers[index]()
		end
	end)
	local session: Checkpoints.Session = {
		execute = function(_datamodel: string, code: string): Lute.StudioResponse
			local finished, ok, reply: unknown = false, false, nil
			scheduler.spawn(function()
				ok, reply = pcall(function(): unknown
					local value = Lute.chunk.load(code, { environment = runtime.globals })()
					return value
				end)
				finished = true
			end)
			for _ = 1, 400 do
				if finished then
					break
				end
				runtime.step(0.05)
			end
			return answered(finished == true and ok == true, tostring(reply))
		end,
		play = function(): Lute.StudioResponse
			return answered(true, "ok")
		end,
		capture = function(): Lute.StudioResponse
			return answered(true, "captured")
		end,
		console = function(): Lute.StudioResponse
			return answered(true, "")
		end,
	}
	local options = Conformance.options(directory)
	options.now = scheduler.clock
	options.wait = function(seconds: number)
		runtime.step(seconds)
	end
	return Checkpoints.drive(session, options)
end

describe("scenario conformance commands", function()
	it("agree with the simulated place", function(own, context)
		local outcome = drive(own, temporary(context, "verify-scenario-conformance"))
		expect(Conformance.problems(outcome)):toEqual {}
	end)

	it("name each behavior that differs", function(own, context)
		local outcome = drive(own, temporary(context, "verify-scenario-difference"))
		outcome.checkpoints[2].late = nil
		outcome.observations[1].text = "0"
		outcome.observations[2].status, outcome.observations[2].text = "failed", nil
		outcome.observations[2].detail = "no Server data model"
		expect(Conformance.problems(outcome)):toEqual {
			"slow released late: wanted true, observed false",
			"client monitor kept running: wanted true, observed false",
			"server observer: wanted true, observed no Server data model",
		}
	end)
end)

return nil
