--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Core = require "../src/core"
local Lute = require "../src/lute"
local temporary = require "./temporary"

local Runner = Lute.multiRunner

local function meeting(): Lute.MultiScenario
	return {
		id = "meeting",
		entry = "tests/meeting.luau",
		hosts = { "studio", "simulator" },
		actors = { "server", "client-1" },
		steps = { "greet" },
		clientEntry = "tests/meeting-client.luau",
		players = 2,
		deadlineSeconds = 30,
	}
end

local seen = Core.operation {
	kind = "query",
	name = "seen",
	input = function(value: unknown): nil
		assert(value == nil, "expected no payload")
		return nil
	end,
	output = function(value: unknown): boolean
		return value == true
	end,
}

local function report(observed: { string }, fail: boolean?): Core.Report
	return Core.runCase({
		id = "meeting",
		name = "meeting",
		requires = { "query:seen" },
		run = function(context)
			for _, actor in observed do
				context:perform(actor, seen, nil)
			end
			context:step("greet", function()
				context:expect(fail == true):toBe(false)
			end)
		end,
	}, {
		name = "memory",
		capabilities = { "query:seen" },
		environment = {},
		now = os.clock,
		sleep = function() end,
		invoke = constant(true),
	})
end

local function field(path: string, name: string): unknown
	local decoded = Lute.parse(fs.readFileToString(path))
	assert(type(decoded) == "table")
	for key, value in decoded do
		if key == name then
			return value
		end
	end
	return nil
end

describe("multi-client runner", function()
	it("selects a scenario only on a host that it declares", function()
		local registry = Runner.define { meeting() }
		expect(assert(Runner.select(registry, "meeting", "simulator")).id):toBe "meeting"
		expect({ Runner.select(registry, "meeting", "player") }):toEqual { nil, "host_unsupported" }
		expect({ Runner.select(registry, "parade") }):toEqual { nil, "scenario_unknown" }
		expect(function()
			Runner.define { meeting(), meeting() }
		end):toThrow "registered twice"
	end)

	it("passes the clients to Studio and writes a receipt for a complete run", function(_, context)
		local root = temporary(context, "verify-multi-specs")
		local given: Lute.PlatformOptions? = nil
		local outcome = Runner.run {
			scenario = meeting(),
			root = root,
			runId = "run-1",
			revision = "abc",
			basePlace = constant "base.rbxlx",
			platform = function(options)
				given = options
				return { report = report { "server", "client-1" }, directory = root, reportPath = "" }
			end,
		}
		expect({ outcome.ok, outcome.stage, outcome.reason }):toEqual { true, "finished", nil }
		expect(outcome.actors):toEqual { server = 1, ["client-1"] = 1 }
		local options = assert(given)
		expect({ options.players, options.basePlace, options.clientEntry }):toEqual {
			2,
			"base.rbxlx",
			"tests/meeting-client.luau",
		}
		expect({ field(outcome.receipt, "ok"), field(outcome.receipt, "revision") }):toEqual { true, "abc" }
		expect(field(outcome.receipt, "contract")):toBe(Runner.CONTRACT)
	end)

	it("keeps Studio options away from the simulator", function(_, context)
		local root = temporary(context, "verify-multi-specs")
		local given: Lute.PlatformOptions? = nil
		Runner.run {
			scenario = meeting(),
			host = "simulator",
			root = root,
			runId = "run-1",
			revision = "abc",
			basePlace = function(): string
				error "the simulator needs no base place"
			end,
			platform = function(options)
				given = options
				return { report = report { "server", "client-1" }, directory = root, reportPath = "" }
			end,
		}
		local options = assert(given)
		expect({ options.host, options.players, options.clientEntry }):toEqual { "simulator", nil, nil }
	end)

	it("writes a refused receipt for a failed stage, a silent actor and a broken launch", function(_, context)
		local root = temporary(context, "verify-multi-specs")
		local count = 0
		local function run(result: () -> Core.Report, base: (() -> string)?): Lute.MultiRunOutcome
			count += 1
			local outcome = Runner.run {
				scenario = meeting(),
				root = root,
				runId = "run-" .. count,
				revision = "abc",
				basePlace = base,
				platform = function()
					return { report = result(), directory = root, reportPath = "" }
				end,
			}
			expect({ outcome.ok, field(outcome.receipt, "ok") }):toEqual { false, false }
			expect(field(outcome.receipt, "stage")):toBe(outcome.stage)
			return outcome
		end
		expect(run(function()
			return report({ "server", "client-1" }, true)
		end).stage):toBe "greet"
		local silent = run(function()
			return report { "server" }
		end)
		expect({ silent.stage, silent.reason }):toEqual { "actors", "no observation from client-1" }
		expect(run(function(): Core.Report
			error("Studio is closed", 0)
		end).reason):toBe "Studio is closed"
		expect(run(function()
			return report { "server" }
		end, function(): string
			error("no project", 0)
		end).stage):toBe "base"
		expect(function()
			Runner.run { scenario = meeting(), root = root, runId = "run-1", revision = "abc" }
		end):toThrow "already exists"
	end)
end)

return nil
