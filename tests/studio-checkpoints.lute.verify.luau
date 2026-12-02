--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Attach = require "../src/lute/studio-attach"
local Checkpoints = require "../src/lute/studio-checkpoints"

type Response = Lute.StudioResponse
type Call = { kind: string, datamodel: string?, code: string?, stem: string? }

local function answered(text: string?): Response
	return { ok = true, delivery = "answered", refused = false, expired = false, text = text }
end

local function failed(detail: string, delivery: ("unsent" | "possibly_sent" | "answered")?): Response
	return { ok = false, delivery = delivery or "answered", refused = false, expired = false, detail = detail }
end

type Fake = { session: Checkpoints.Session, calls: { Call }, kinds: () -> { string } }

local function fake(states: { string }, overrides: { [string]: Response }?): Fake
	local calls: { Call } = {}
	local index = 0
	local replies = overrides or {}
	local session: Checkpoints.Session = {
		execute = function(datamodel: string, code: string): Response
			table.insert(calls, { kind = "execute", datamodel = datamodel, code = code })
			local override = replies[code]
			if override ~= nil then
				return override
			end
			if code == "poll" then
				index = math.min(index + 1, #states)
				return answered(states[index])
			end
			local offset = string.match(code, "^page:(%d+)$")
			if offset ~= nil then
				local whole = '{"passed":3,"failed":0}'
				return answered(string.sub(whole, tonumber(offset) or 1, (tonumber(offset) or 1) + 9))
			end
			return answered(code)
		end,
		play = function(start: boolean): Response
			table.insert(calls, { kind = if start then "play" else "stop" })
			return replies[if start then "play" else "stop"] or answered "ok"
		end,
		capture = function(options: Attach.CaptureOptions?): Response
			local stem = if options ~= nil then options.stem else nil
			table.insert(calls, { kind = "capture", stem = stem })
			local response = answered "captured"
			response.artifact = { reference = "frames/" .. tostring(stem) .. ".png", mediaType = "image/png" }
			return response
		end,
		console = function(): Response
			table.insert(calls, { kind = "console" })
			return answered "console text"
		end,
	}
	return {
		session = session,
		calls = calls,
		kinds = function(): { string }
			local kinds: { string } = {}
			for _, call in calls do
				table.insert(kinds, if call.kind == "execute" then tostring(call.code) else call.kind)
			end
			return kinds
		end,
	}
end

local function options(extra: { [string]: unknown }?): Checkpoints.Options
	local settings: Checkpoints.Options = {
		directory = "frames",
		arm = "arm",
		poll = "poll",
		release = function(name: string): string
			return "release:" .. name
		end,
		reset = "reset",
		pollSeconds = 0,
		deadlineSeconds = 5,
		expected = { "gate", "camp", "boss" },
	}
	if extra ~= nil and extra.result == true then
		settings.result = function(offset: number, _size: number): string
			return "page:" .. offset
		end
		settings.pageBytes = 10
	end
	return settings
end

describe("studio checkpoint drive", function()
	it("captures each held checkpoint once, releases it, reads the result and restores Edit", function()
		local self = fake {
			"{}",
			'{"checkpoint":"gate","held":true}',
			'{"checkpoint":"gate","held":true}',
			'{"checkpoint":"camp","held":false}',
			'{"checkpoint":"camp","held":true}',
			'{"done":true}',
		}
		local outcome = Lute.studio.checkpoints(self.session, options { result = true })
		expect(outcome.status):toBe "done"
		expect(outcome.result):toBe '{"passed":3,"failed":0}'
		expect(outcome.console):toBe "console text"
		expect(outcome.stopped):toBe(true)
		expect(outcome.reset):toBe(true)
		expect(#outcome.checkpoints):toBe(2)
		expect(outcome.checkpoints[1].name):toBe "gate"
		local image = outcome.checkpoints[1].image
		expect(if image ~= nil then image.reference else nil):toBe "frames/01-gate.png"
		expect(outcome.checkpoints[2].name):toBe "camp"
		expect(outcome.missing):toEqual { "boss" }
		expect(self.kinds()):toEqual {
			"arm",
			"play",
			"poll",
			"poll",
			"capture",
			"release:gate",
			"poll",
			"poll",
			"poll",
			"capture",
			"release:camp",
			"poll",
			"page:1",
			"page:11",
			"page:21",
			"console",
			"stop",
			"reset",
		}
		expect(self.calls[1].datamodel):toBe "Edit"
		expect(self.calls[3].datamodel):toBe "Client"
	end)

	it("does not start Play when arming fails", function()
		local self = fake({ '{"done":true}' }, { arm = failed "arm refused" })
		local outcome = Checkpoints.drive(self.session, options())
		expect(outcome.status):toBe "faulted"
		expect(outcome.detail):toBe "arm: arm refused (answered)"
		expect(self.kinds()):toEqual { "arm", "console", "reset" }
	end)

	it("stops Play and reports the release that failed", function()
		local self = fake({ '{"checkpoint":"gate","held":true}' }, { ["release:gate"] = failed "checkpoint_moved" })
		local outcome = Checkpoints.drive(self.session, options())
		expect(outcome.status):toBe "faulted"
		expect(outcome.detail):toBe "release gate: checkpoint_moved (answered)"
		expect(outcome.stopped):toBe(true)
		expect(outcome.missing):toEqual { "camp", "boss" }
	end)

	it("times out when the scenario never finishes and still stops Play", function()
		local self = fake({ "{}" }, { poll = failed "scenario_hold_refused" })
		local settings = options()
		settings.deadlineSeconds = 0.05
		local outcome = Checkpoints.drive(self.session, settings)
		expect(outcome.status):toBe "timed_out"
		expect(outcome.detail):toBe "the scenario did not finish before its deadline; last poll: scenario_hold_refused (answered)"
		expect(outcome.stopped):toBe(true)
		expect(outcome.reset):toBe(true)
	end)

	it("stops at once and stops Play when the poll reports a refusal", function()
		local self = fake { '{"refused":"hold destination refused"}' }
		local outcome = Checkpoints.drive(self.session, options())
		expect(outcome.status):toBe "refused"
		expect(outcome.detail):toBe "the scenario refused: hold destination refused"
		expect(outcome.stopped):toBe(true)
		expect(outcome.reset):toBe(true)
	end)

	it("faults when a lost session interrupts polling", function()
		local lost = failed("session_lost: studio_mcp_exited", "possibly_sent")
		lost.sessionLost = true
		local self = fake({ "{}" }, { poll = lost })
		local outcome = Checkpoints.drive(self.session, options())
		expect(outcome.status):toBe "faulted"
		expect(outcome.detail):toBe "poll: session_lost: studio_mcp_exited (possibly_sent)"
	end)

	it("reports a failed stop instead of a finished run", function()
		local self = fake({ '{"done":true}' }, { stop = failed "stop refused" })
		local outcome = Checkpoints.drive(self.session, options())
		expect(outcome.status):toBe "faulted"
		expect(outcome.detail):toBe "stop play: stop refused (answered)"
		expect(outcome.stopped):toBe(false)
		expect(outcome.reset):toBe(false)
	end)
end)

return nil
