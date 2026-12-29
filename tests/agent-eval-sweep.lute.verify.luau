--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws = Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local AgentEval = require "../src/agent-eval"
local Lute = require "../src/lute"
local temporary = require "./temporary"

local Sweep, Packet = AgentEval.sweep, AgentEval.blindPacket

local PLAN: AgentEval.SweepPlan = {
	batches = {
		{ id = "east", steps = { { id = "E1", view = "wide", samples = 2 }, { id = "E2", view = "tall" } } },
		{ id = "west", steps = { { id = "W1", view = "wide" } } },
	},
	rows = {
		{ id = "R1", views = { "wide", "tall" }, steps = { "E1", "E2" } },
		{ id = "R2", views = { "wide", "tall" }, steps = { "E1", "E2" } },
		{ id = "R3", views = { "wide" }, steps = { "W1" } },
		{ id = "R4", views = { "tall" }, steps = { "W1" } },
		{ id = "R5", views = { "wide" }, steps = { "W1" }, held = "needs two clients" },
	},
}
local IDENTITY = { commit = "abc", take = "1" }

type World = {
	log: { string },
	saves: number,
	script: { [string]: AgentEval.SweepCapture },
	deps: AgentEval.SweepDeps,
	issued: { AgentEval.SweepGroup },
	stop: string?,
	busy: { [string]: number },
	refused: { [string]: boolean },
	recovered: string?,
}

local function world(): World
	local now = 0
	local self: World
	local deps: AgentEval.SweepDeps = {
		capture = function(step, sample, attempt)
			local name = ("%s#%d@%d"):format(step.id, sample, attempt)
			table.insert(self.log, name)
			return self.script[name]
				or { state = "captured", detail = "", directory = ("run/%s-%d"):format(step.id, sample) }
		end,
		check = function(_, directory)
			if self.refused[directory] then
				return "refused", "a flat frame"
			end
			return "clean", "ok"
		end,
		save = function()
			self.saves += 1
		end,
		now = function(): number
			now += 1
			return now
		end,
		recover = function(): string?
			return self.recovered
		end,
		enter = function(batch): string?
			local left = self.busy[batch.id] or 0
			self.busy[batch.id] = left - 1
			if left > 0 then
				return "locked"
			end
			table.insert(self.log, "enter " .. batch.id)
			return nil
		end,
		leave = function(batch)
			table.insert(self.log, "leave " .. batch.id)
		end,
		issue = function(group)
			table.insert(self.issued, group)
			return true, ""
		end,
		halted = function(): string?
			return self.stop
		end,
	}
	local made: World = {
		log = {},
		saves = 0,
		script = {},
		deps = deps,
		issued = {},
		stop = nil,
		busy = {},
		refused = {},
		recovered = nil,
	}
	self = made
	return made
end

describe("acceptance sweep", function()
	it("captures every sample, checks it and issues each group of rows once", function()
		local host, checkpoint = world(), Sweep.fresh(IDENTITY)
		local report = Sweep.run(PLAN, checkpoint, host.deps)
		expect({ report.complete, report.problems, report.counts.clean }):toEqual { true, {}, 4 }
		expect(host.log):toEqual {
			"enter east",
			"E1#1@1",
			"E1#2@1",
			"E2#1@1",
			"leave east",
			"enter west",
			"W1#1@1",
			"leave west",
		}
		expect(#host.issued):toBe(2)
		expect(host.issued[1].rows):toEqual { "R1", "R2" }
		expect(host.issued[1].directories):toEqual { "run/E1-1", "run/E1-2", "run/E2-1" }
		local states: { string } = {}
		for index, standing in Sweep.standings(PLAN, checkpoint) do
			states[index] = standing.state .. ": " .. standing.detail
		end
		expect(states[4]):toBe "held: no planned step captures tall"
		expect(states[5]):toBe "held: needs two clients"

		local again = world()
		expect(Sweep.run(PLAN, checkpoint, again.deps).complete):toBe(true)
		expect({ again.log, again.issued }):toEqual { {}, {} }
	end)

	it("retries a stall, keeps a failure and holds the rows that need it", function()
		local host, checkpoint = world(), Sweep.fresh(IDENTITY)
		host.script["E1#1@1"] = { state = "stalled", detail = "no start" }
		host.script["E1#2@1"] = { state = "failed", detail = "door shut" }
		host.refused["run/W1-1"] = true
		local report = Sweep.run(PLAN, checkpoint, host.deps)
		expect(report.complete):toBe(false)
		expect({ report.counts.clean, report.counts.failed, report.counts.refused }):toEqual { 2, 1, 1 }
		expect(table.find(host.log, "E1#1@2") ~= nil):toBe(true)
		expect(table.find(host.log, "E1#2@2")):toBe(nil)
		expect(host.issued):toEqual {}
		expect(Sweep.standings(PLAN, checkpoint)[1].detail):toBe "E1#2 failed: door shut"
		expect(Sweep.standings(PLAN, checkpoint)[3].detail):toBe "W1#1 refused: a flat frame"
	end)

	it("leaves a batch after consecutive stalls and resumes only what is due", function()
		local host, checkpoint = world(), Sweep.fresh(IDENTITY)
		for _, name in { "E1#1@1", "E1#1@2", "E1#2@1", "E1#2@2" } do
			host.script[name] = { state = "stalled", detail = "no start" }
		end
		local report = Sweep.run(PLAN, checkpoint, host.deps)
		expect(#report.problems):toBe(1)
		expect({ report.counts.blocked, report.counts.waiting, report.counts.clean }):toEqual { 2, 1, 1 }
		local again = world()
		expect(Sweep.run(PLAN, checkpoint, again.deps).complete):toBe(true)
		expect(again.log):toEqual { "enter east", "E1#1@1", "E1#2@1", "E2#1@1", "leave east" }
	end)

	it("defers an occupied batch once and reports it when it stays occupied", function()
		local host = world()
		host.busy.east = 1
		expect(Sweep.run(PLAN, Sweep.fresh(IDENTITY), host.deps).complete):toBe(true)
		expect(host.log[1]):toBe "enter west"
		local stuck = world()
		stuck.busy.east = 5
		expect(Sweep.run(PLAN, Sweep.fresh(IDENTITY), stuck.deps).problems):toEqual { "east did not start: locked" }
	end)

	it("leaves the batch when a capture raises, and stops when asked", function()
		local host, checkpoint = world(), Sweep.fresh(IDENTITY)
		local deps = table.clone(host.deps)
		local raising: AgentEval.SweepDeps = {
			capture = function()
				error("the host broke", 0)
			end,
			check = deps.check,
			save = deps.save,
			now = deps.now,
			enter = deps.enter,
			leave = deps.leave,
		}
		expect(function()
			Sweep.run(PLAN, checkpoint, raising)
		end):toThrow "the host broke"
		expect(host.log):toEqual { "enter east", "leave east" }
		expect(assert(checkpoint.inflight).step):toBe "E1"

		local stopped = world()
		stopped.stop = "stop file"
		local report = Sweep.run(PLAN, Sweep.fresh(IDENTITY), stopped.deps)
		expect({ report.halt, report.complete, #stopped.log }):toEqual { "stop file", false, 0 }
	end)

	it("recovers an interrupted capture from a decoded checkpoint", function()
		local saved = Sweep.fresh(IDENTITY)
		saved.inflight = { step = "W1", sample = 1, since = 5 }
		local decoded = Sweep.decode(Lute.parse(Lute.encode(saved)))
		local host = world()
		host.recovered = "run/found"
		local checkpoint = Sweep.resume(decoded, { take = "1", commit = "abc" }, PLAN)
		local report = Sweep.run(PLAN, checkpoint, host.deps, { batches = { "west" } })
		expect(host.log):toEqual {}
		expect({ report.counts.clean, checkpoint.samples[1].directory }):toEqual { 1, "run/found" }
	end)

	it("refuses a foreign checkpoint, an unplanned sample and a broken plan", function()
		throws("another sweep identity", Sweep.resume, Sweep.fresh { commit = "def" }, IDENTITY, PLAN)
		local foreign = Sweep.fresh(IDENTITY)
		foreign.inflight = { step = "E2", sample = 2, since = 0 }
		throws("unplanned sample E2#2", Sweep.resume, foreign, IDENTITY, PLAN)
		expect(function()
			Sweep.decode {
				identity = IDENTITY,
				samples = { { step = "E1", sample = 1, state = "clean", detail = "", attempts = 1 } },
				issued = {},
			}
		end):toThrow "names no capture directory"
		expect(function()
			Sweep.resume(
				nil,
				IDENTITY,
				{ batches = PLAN.batches, rows = { { id = "R", views = { "a" }, steps = { "X" } } } }
			)
		end):toThrow "unplanned step X"
	end)

	it("prunes remaining waiting siblings in the same batch group when a canary fails", function()
		local grouped: AgentEval.SweepPlan = {
			batches = {
				{
					id = "main",
					steps = {
						{ id = "A1", view = "wide", group = "alpha" },
						{ id = "A2", view = "tall", group = "alpha" },
						{ id = "B1", view = "wide", group = "beta" },
						{ id = "A3", view = "wide", samples = 2, group = "alpha" },
					},
				},
			},
			rows = {
				{ id = "RA", views = { "wide", "tall" }, steps = { "A1", "A2", "A3" } },
				{ id = "RB", views = { "wide" }, steps = { "B1" } },
			},
		}
		local function withPrune(host: World, prune: (AgentEval.SweepStep, string) -> boolean): AgentEval.SweepDeps
			return {
				capture = host.deps.capture,
				check = host.deps.check,
				save = host.deps.save,
				now = host.deps.now,
				enter = host.deps.enter,
				leave = host.deps.leave,
				pruneGroup = prune,
			}
		end
		local host, checkpoint = world(), Sweep.fresh(IDENTITY)
		host.script["A1#1@1"] = { state = "failed", detail = "crash on boot" }
		local report = Sweep.run(
			grouped,
			checkpoint,
			withPrune(host, function(step, detail)
				return step.group == "alpha" and string.find(detail, "crash", 1, true) ~= nil
			end)
		)
		expect(host.log):toEqual { "enter main", "A1#1@1", "B1#1@1", "leave main" }
		expect({ report.counts.failed, report.counts.clean, report.counts.waiting }):toEqual { 4, 1, 0 }
		for _, sample in checkpoint.samples do
			if sample.step == "A2" or sample.step == "A3" then
				expect(sample.state):toBe "failed"
				expect(sample.detail):toBe "skipped after canary A1 failed: crash on boot"
			end
		end

		local keepHost, keepCheckpoint = world(), Sweep.fresh(IDENTITY)
		keepHost.script["A1#1@1"] = { state = "failed", detail = "transient" }
		local kept = Sweep.run(
			grouped,
			keepCheckpoint,
			withPrune(keepHost, function(_, detail)
				return string.find(detail, "crash", 1, true) ~= nil
			end)
		)
		expect({ kept.counts.failed, kept.counts.clean }):toEqual { 1, 4 }
	end)
end)

describe("blind packet", function()
	local function lineup(third: string?): AgentEval.BlindLineup
		local items: { AgentEval.BlindItem } = {}
		for index, id in { "boar", "wolf", "bear" } do
			items[index] = {
				id = id,
				answer = string.upper(id),
				prefix = "h-",
				shots = {
					{ frame = id .. "_1", file = "1" },
					{ frame = id .. "_2", file = if index == 3 then third or "2" else "2" },
				},
			}
		end
		return { name = "animals", prompt = { "# Name each animal", "", "BOAR, WOLF or BEAR." }, items = items }
	end
	local function frames(root: string): { [string]: { [string]: string } }
		local views: { [string]: { [string]: string } } = {}
		for _, view in { "wide", "tall" } do
			views[view] = {}
			for _, id in { "boar", "wolf", "bear" } do
				for index = 1, 2 do
					views[view][("%s_%d"):format(id, index)] = ("%s/%s-%s-%d.png"):format(root, view, id, index)
				end
			end
		end
		return views
	end

	it("hides every item behind a seeded code", function()
		local packet = Packet.build(lineup(), { seed = 7, frames = frames "in" })
		expect(#packet.files):toBe(1 + 3 * 2 * 2)
		for _, file in packet.files do
			expect(string.find(file.path, "boar", 1, true)):toBe(nil)
		end
		expect(string.find(packet.files[1].contents or "", packet.key.entries[1].code, 1, true) ~= nil):toBe(true)
		expect(Packet.build(lineup(), { seed = 7, frames = frames "in" }).key):toEqual(packet.key)
		local codes: { [string]: boolean } = {}
		for seed = 1, 5 do
			codes[Packet.build(lineup(), { seed = seed, frames = frames "in" }).key.entries[1].code] = true
		end
		local distinct = 0
		for _ in codes do
			distinct += 1
		end
		expect(distinct > 1):toBe(true)
	end)

	it("refuses a missing frame and an item that its files give away", function()
		throws("give it away", Packet.build, lineup "closeup", { seed = 1, frames = frames "in" })
		local short = frames "in"
		short.tall = {}
		throws("the view tall has no frame", Packet.build, lineup(), { seed = 1, frames = short })
		local mixed = frames "in"
		mixed.wide.bear_1 = "in/bear.jpg"
		throws("give it away", Packet.build, lineup(), { seed = 1, frames = mixed })
	end)

	it("writes the packet apart from its key", function(_, context)
		local root = temporary(context, "verify-blind-packet")
		local views = frames(root)
		for _, view in views do
			for name, path in view do
				fs.writeStringToFile(path, name)
			end
		end
		local packet = Packet.build(lineup(), { seed = 3, frames = views })
		local files = AgentEval.lute.loader().files
		Packet.write(root .. "/packet", root .. "/key.json", packet, files, Lute.encode)
		local entry = packet.key.entries[1]
		expect(fs.readFileToString(("%s/packet/tall/%s/2.png"):format(root, entry.code))):toBe(entry.id .. "_2")
		expect(Packet.decodeKey(Lute.parse(fs.readFileToString(root .. "/key.json")))):toEqual(packet.key)
		expect(function()
			Packet.write(root .. "/other", root .. "/other/key.json", packet, files, Lute.encode)
		end):toThrow "outside the packet"
		throws("already exists", Packet.write, root .. "/packet", root .. "/key.json", packet, files, Lute.encode)
	end)

	it("grades reviewers against a quorum", function()
		local key = Packet.build(lineup(), { seed = 3, frames = frames "in" }).key
		local right: { [string]: string }, wrong: { [string]: string } = {}, {}
		for index, entry in key.entries do
			right[entry.code] = " " .. string.lower(entry.answer)
			wrong[entry.code] = if index == 1 then "OTHER" else entry.answer
		end
		expect(Packet.grade(key, { right, right, wrong }, { reviewers = 3, agree = 2 / 3 }).ok):toBe(true)
		local split = Packet.grade(key, { right, wrong, wrong }, { reviewers = 3, agree = 2 / 3 })
		expect(split.faults):toEqual { key.entries[1].id .. " was told apart by 1 of 3 reviewers" }
		expect(Packet.grade(key, { right }, { reviewers = 3, agree = 0.5 }).ok):toBe(false)
		expect(Packet.grade(key, {}, { reviewers = 1, agree = 0.5 }).ok):toBe(false)
	end)
end)

return nil
