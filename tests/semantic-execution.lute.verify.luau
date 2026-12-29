--!strict

local Test = require "./harness"
local nothing = require("./brief").nothing
local describe, it = Test.describe, Test.it
local F = require "./lib/checks-fixture"
local eq, val = F.eq, F.val
local ReportModel = require "../src/core/report"
local Verify = require "../src/core"
local Bdd = require "../src/bdd"
local Operations = require "../src/core/operations"
local Lute = require "../src/lute"

local count = Verify.operation {
	kind = "query",
	name = "count",
	input = nothing,
	output = function(v: unknown): number
		assert(type(v) == "number", "count must be a number")
		return v
	end,
}
local function mkHost(
	invoke: (Operations.Request) -> unknown,
	now: (() -> number)?,
	sleep: ((number) -> ())?,
	env: { [string]: string }?
): Operations.Host
	return {
		name = "memory",
		capabilities = { "query:count" },
		environment = env or {},
		now = now or val(0),
		sleep = sleep,
		invoke = invoke,
	}
end
local function queryCount(c: Verify.Context)
	c:perform("server", count, nil)
end
local function runCase(
	host: Operations.Host,
	name: string,
	run: ((Verify.Context) -> ())?,
	cleanup: number?
): Verify.Report
	return Verify.runCase(
		{ name = name, timeoutSeconds = 1, cleanupTimeoutSeconds = cleanup, run = run or queryCount },
		host
	)
end
local function mkHarness(now: (() -> number)?)
	return Verify.createHarness { now = now or val(0) }
end

describe("one case execution model", function()
	it("typed host evidence survives worker wire, decode and merge", function()
		local host = mkHost(function(req)
			return Verify.bindOperation(count, val(7)).run(req.payload, req)
		end, nil, nil, { runtime = "memory" })
		local report = runCase(host, "typed observation", function(c)
			local v: number = c:perform("server", count, nil)
			c:expect(v):toBe(7)
		end)
		local merged = Verify.merge({ Verify.decode(Lute.decode(Lute.encode(report))) }, "merged", {})
		local obs = assert(merged.results[1].evidence).observations[1]
		eq(
			{ obs.value, merged.results[1].steps[obs.step].name, Verify.observationParity(report, merged).status },
			{ 7, "query count", "passed" }
		)
	end)
	it("canonical report retains changed observations and rejects dangling evidence", function()
		local host = mkHost(val(1))
		local first = runCase(host, "observed")
		host.invoke = val(2)
		local second = runCase(host, "observed")
		local same = ReportModel.canonical(first) == ReportModel.canonical(second)
		assert(second.results[1].evidence).observations[1].step = 99
		eq({ same, (pcall(Verify.decode, second)) }, { false, false })
	end)
	it("a host throwing after its deadline is still a timeout", function()
		local time = 0
		local host = mkHost(function()
			time = 2
			error "native request exceeded its bound"
		end, function()
			return time
		end)
		local r = runCase(host, "late fault")
		eq({ r.timedOut, r.results[1].steps[1].status }, { 1, "timed_out" })
	end)
	it("foreign error tables cannot run metamethods in the failure classifier", function()
		local inspected, cleaned = 0, 0
		local function inspect(): never
			inspected += 1
			error "error metamethod must not run"
		end
		local fault, h = setmetatable({}, { __index = inspect, __iter = inspect }), mkHarness()
		h:case("foreign error", function(c)
			c:defer(function()
				cleaned += 1
			end)
			error(fault)
		end)
		local r = h:run { executor = "memory" }
		eq({ r.failed, r.results[1].failures[1].phase, inspected, cleaned }, { 1, "case", 0, 1 })
	end)
	it("ordinary and BDD cases use the same deadline and cleanup classifier", function()
		local time, cleaned = 0, 0
		local h = mkHarness(function()
			return time
		end)
		Bdd.create(h).it("deadline", {
			timeoutSeconds = 1,
			run = function(own)
				own(function()
					cleaned += 1
					error "cleanup defect"
				end)
				time += 2
			end,
		})
		local r = h:run { executor = "clock" }
		local f = r.results[1].failures
		eq({ r.timedOut, cleaned, f[1].outcome, f[2].phase }, { 1, 1, "timed_out", "cleanup" })
	end)
	it("unsupported and unselected cases acquire no host", function()
		local bound, h = 0, mkHarness()
		h:case("unsupported", {
			requires = { "query:count" },
			run = function()
				error "should not enter"
			end,
		})
		local function bind(): Operations.Host
			bound += 1
			error "unexpected bind"
		end
		local r1 = h:run { executor = "empty", bind = bind }
		local r2 = h:run { executor = "empty", selection = { ids = { "missing" } }, bind = bind }
		eq({ r1.unsupported, r2.total, bound }, { 1, 0, 0 })
	end)
	it("partially acquired host cleanup survives setup failure", function()
		local released, h = false, mkHarness()
		h:case("setup", function()
			error "body must not run"
		end)
		local r = h:run {
			executor = "setup",
			bind = function(c): Operations.Host
				c:defer(function()
					released = true
				end)
				error "readiness failed"
			end,
		}
		eq({ r.failed, r.results[1].failures[1].phase, released }, { 1, "setup", true })
	end)
	it("cancelled execution stops mutations and preserves cleanup", function()
		local cancel, cleaned, h = false, false, mkHarness()
		h:case("cancel", function(c)
			c:defer(function()
				cleaned = true
			end)
			cancel = true
			c:step("must not execute", function()
				error "executed"
			end)
		end)
		local r = h:run {
			executor = "cancel",
			cancelled = function()
				return cancel
			end,
		}
		eq({ r.cancelled, cleaned }, { 1, true })
	end)
	it("query waits share the virtual clock and never retry a mutation", function()
		local time, queries = 0, 0
		local host = mkHost(function()
			queries += 1
			return queries
		end, function()
			return time
		end, function(s)
			time += s
		end)
		local r1 = runCase(host, "readiness", function(c)
			local v: number = c:await("client", count, nil, function(x)
				return x == 3
			end, 0.1)
			c:expect(v):toBe(3)
		end)
		local action = Verify.operation { kind = "action", name = "count", input = nothing, output = count.output }
		local r2 = runCase(host, "invalid wait", function(c)
			c:await("client", action, nil, val(true), 0.1)
		end)
		eq({ r1.passed, time, r2.failed, queries }, { 1, 0.2, 1, 3 })
	end)
	it("recovery operations receive a fresh bounded cleanup budget", function()
		local time, recovered = 0, false
		local host = mkHost(function(req)
			assert(req.deadline > time and req.deadline <= time + 2, "invalid cleanup deadline")
			recovered = true
			return 0
		end, function()
			return time
		end)
		local r = runCase(host, "recover", function(c)
			c:defer(function()
				c:perform("server", count, nil)
			end)
			time = 3
		end, 2)
		eq({ r.timedOut, recovered, #r.results[1].failures }, { 1, true, 1 })
	end)
	it("malformed query output is a step failure rather than an unchecked cast", function()
		local r = runCase(mkHost(val "seven"), "bad output")
		eq({ r.failed, r.results[1].failures[1].phase }, { 1, "step" })
	end)
end)

describe("JSON values on the wire", function()
	it("encodes and parses plain JSON values that are not reports", function()
		local v = { name = "run", samples = { 1, 2.5 }, nested = { ok = true } }
		eq({ Lute.parse(Lute.encode(v)), Lute.encode { 1, 2, 3 }, Lute.encode "text" }, { v, "[1,2,3]", '"text"' })
	end)
	it("refuses to encode a value that JSON cannot hold and to decode a non-report", function()
		eq({ (pcall(Lute.encode, F.noop)), (pcall(Lute.decode, Lute.encode { name = "run" })) }, { false, false })
	end)
end)
return nil
