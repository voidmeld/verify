--!strict

local Test = require "./harness"
local Brief = require "./brief"
local describe, it, expect, throws = Test.describe, Test.it, Test.expect, Brief.throws

local fs = require "@std/fs"
local E = require "../src/agent-eval"
local L = require "../src/lute"
local temporary = require "./temporary"

local Sweep, Packet = E.sweep, E.blindPacket
local ID = { commit = "abc", take = "1" }
local function plan(): E.SweepPlan
	return {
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
end
local PLAN = plan()

type World = {
	log: { string },
	saves: number,
	script: { [string]: E.SweepCapture },
	deps: E.SweepDeps,
	issued: { E.SweepGroup },
	stop: string?,
	busy: { [string]: number },
	refused: { [string]: boolean },
	recovered: string?,
}

local function world(
	onCapture: ((E.SweepStep, number, number) -> E.SweepCapture)?,
	prune: ((E.SweepStep, string) -> boolean)?
): World
	local now = 0
	local self: World
	local deps: E.SweepDeps = {
		capture = onCapture or function(step: E.SweepStep, sample: number, attempt: number): E.SweepCapture
			local name = ("%s#%d@%d"):format(step.id, sample, attempt)
			self.log[#self.log + 1] = name
			return self.script[name]
				or { state = "captured", detail = "", directory = ("run/%s-%d"):format(step.id, sample) }
		end,
		check = function(_, dir)
			local bad = self.refused[dir]
			return if bad then "refused" else "clean", if bad then "a flat frame" else "ok"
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
		enter = function(b): string?
			local left = self.busy[b.id] or 0
			self.busy[b.id] = left - 1
			if left > 0 then
				return "locked"
			end
			self.log[#self.log + 1] = "enter " .. b.id
			return nil
		end,
		leave = function(b)
			self.log[#self.log + 1] = "leave " .. b.id
		end,
		issue = function(g)
			self.issued[#self.issued + 1] = g
			return true, ""
		end,
		halted = function(): string?
			return self.stop
		end,
		pruneGroup = prune,
	}
	local made: World = { log = {}, saves = 0, script = {}, deps = deps, issued = {}, busy = {}, refused = {} }
	self = made
	return made
end

describe("acceptance sweep", function()
	it("captures every sample, checks it and issues each group of rows once", function()
		local h, cp = world(), Sweep.fresh(ID)
		local r = Sweep.run(PLAN, cp, h.deps)
		expect({ r.complete, r.problems, r.counts.clean, #h.issued }):toEqual { true, {}, 4, 2 }
		expect(h.log):toEqual {
			"enter east",
			"E1#1@1",
			"E1#2@1",
			"E2#1@1",
			"leave east",
			"enter west",
			"W1#1@1",
			"leave west",
		}
		expect(h.issued[1].rows):toEqual { "R1", "R2" }
		expect(h.issued[1].directories):toEqual { "run/E1-1", "run/E1-2", "run/E2-1" }
		local st = Sweep.standings(PLAN, cp)
		expect(st[4].state .. ": " .. st[4].detail):toBe "held: no planned step captures tall"
		expect(st[5].state .. ": " .. st[5].detail):toBe "held: needs two clients"
		local again = world()
		expect({ Sweep.run(PLAN, cp, again.deps).complete, again.log, again.issued }):toEqual { true, {}, {} }
	end)

	it("retries a stall, keeps a failure and holds the rows that need it", function()
		local h, cp = world(), Sweep.fresh(ID)
		h.script["E1#1@1"] = { state = "stalled", detail = "no start" }
		h.script["E1#2@1"] = { state = "failed", detail = "door shut" }
		h.refused["run/W1-1"] = true
		local r, st = Sweep.run(PLAN, cp, h.deps), Sweep.standings(PLAN, cp)
		expect({ r.complete, r.counts.clean, r.counts.failed, r.counts.refused, h.issued }):toEqual { false, 2, 1, 1, {} }
		expect({ table.find(h.log, "E1#1@2") ~= nil, table.find(h.log, "E1#2@2") == nil }):toEqual { true, true }
		expect({ st[1].detail, st[3].detail }):toEqual { "E1#2 failed: door shut", "W1#1 refused: a flat frame" }
	end)

	it("leaves a batch after consecutive stalls and resumes only what is due", function()
		local h, cp = world(), Sweep.fresh(ID)
		for _, n in { "E1#1@1", "E1#1@2", "E1#2@1", "E1#2@2" } do
			h.script[n] = { state = "stalled", detail = "no start" }
		end
		local r, again = Sweep.run(PLAN, cp, h.deps), world()
		expect({ #r.problems, r.counts.blocked, r.counts.waiting, r.counts.clean }):toEqual { 1, 2, 1, 1 }
		expect(Sweep.run(PLAN, cp, again.deps).complete):toBe(true)
		expect(again.log):toEqual { "enter east", "E1#1@1", "E1#2@1", "E2#1@1", "leave east" }
	end)

	it("defers an occupied batch once and reports it when it stays occupied", function()
		local h, stuck = world(), world()
		h.busy.east, stuck.busy.east = 1, 5
		expect({ Sweep.run(PLAN, Sweep.fresh(ID), h.deps).complete, h.log[1] }):toEqual { true, "enter west" }
		expect(Sweep.run(PLAN, Sweep.fresh(ID), stuck.deps).problems):toEqual { "east did not start: locked" }
	end)

	it("leaves the batch when a capture raises, and stops when asked", function()
		local cp = Sweep.fresh(ID)
		local h = world(function(): E.SweepCapture
			error("the host broke", 0)
		end)
		throws("the host broke", Sweep.run, PLAN, cp, h.deps, nil)
		expect({ h.log, assert(cp.inflight).step }):toEqual { { "enter east", "leave east" }, "E1" }
		local stop = world()
		stop.stop = "stop file"
		local r = Sweep.run(PLAN, Sweep.fresh(ID), stop.deps)
		expect({ r.halt, r.complete, #stop.log }):toEqual { "stop file", false, 0 }
	end)

	it("recovers an interrupted capture from a decoded checkpoint", function()
		local saved, h = Sweep.fresh(ID), world()
		saved.inflight, h.recovered = { step = "W1", sample = 1, since = 5 }, "run/found"
		local cp = Sweep.resume(Sweep.decode(L.parse(L.encode(saved))), { take = "1", commit = "abc" }, PLAN)
		local r = Sweep.run(PLAN, cp, h.deps, { batches = { "west" } })
		expect({ h.log, r.counts.clean, cp.samples[1].directory }):toEqual { {}, 1, "run/found" }
	end)

	it("refuses a foreign checkpoint, an unplanned sample and a broken plan", function()
		throws("another sweep identity", Sweep.resume, Sweep.fresh { commit = "def" }, ID, PLAN)
		local bad = Sweep.fresh(ID)
		bad.inflight = { step = "E2", sample = 2, since = 0 }
		throws("unplanned sample E2#2", Sweep.resume, bad, ID, PLAN)
		local sample = { step = "E1", sample = 1, state = "clean", detail = "", attempts = 1 }
		throws("names no capture directory", Sweep.decode, { identity = ID, samples = { sample }, issued = {} })
		local broken: E.SweepPlan =
			{ batches = plan().batches, rows = { { id = "R", views = { "a" }, steps = { "X" } } } }
		throws("unplanned step X", Sweep.resume, nil, ID, broken)
	end)

	it("prunes remaining waiting siblings in the same batch group when a canary fails", function()
		local steps: { E.SweepStep } = {
			{ id = "A1", view = "wide", group = "alpha" },
			{ id = "A2", view = "tall", group = "alpha" },
			{ id = "B1", view = "wide", group = "beta" },
			{ id = "A3", view = "wide", samples = 2, group = "alpha" },
		}
		local grouped: E.SweepPlan = {
			batches = { { id = "main", steps = steps } },
			rows = {
				{ id = "RA", views = { "wide", "tall" }, steps = { "A1", "A2", "A3" } },
				{ id = "RB", views = { "wide" }, steps = { "B1" } },
			},
		}
		local function run(detail: string, prune: (E.SweepStep, string) -> boolean)
			local h, cp = world(nil, prune), Sweep.fresh(ID)
			h.script["A1#1@1"] = { state = "failed", detail = detail }
			return Sweep.run(grouped, cp, h.deps), h, cp
		end
		local r, h, cp = run("crash on boot", function(s, d)
			return s.group == "alpha" and d:find("crash", 1, true) ~= nil
		end)
		expect(h.log):toEqual { "enter main", "A1#1@1", "B1#1@1", "leave main" }
		expect({ r.counts.failed, r.counts.clean, r.counts.waiting }):toEqual { 4, 1, 0 }
		for _, s in cp.samples do
			if s.step == "A2" or s.step == "A3" then
				expect({ s.state, s.detail }):toEqual { "failed", "skipped after canary A1 failed: crash on boot" }
			end
		end
		local kept = run("transient", function(_, d)
			return d:find("crash", 1, true) ~= nil
		end)
		expect({ kept.counts.failed, kept.counts.clean }):toEqual { 1, 4 }
	end)
end)

describe("blind packet", function()
	local function lineup(third: string?): E.BlindLineup
		local items: { E.BlindItem } = {}
		for i, id in { "boar", "wolf", "bear" } do
			local f2 = if i == 3 then third or "2" else "2"
			items[i] = {
				id = id,
				answer = id:upper(),
				prefix = "h-",
				shots = { { frame = id .. "_1", file = "1" }, { frame = id .. "_2", file = f2 } },
			}
		end
		return { name = "animals", prompt = { "# Name each animal", "", "BOAR, WOLF or BEAR." }, items = items }
	end
	local function frames(root: string): { [string]: { [string]: string } }
		local views: { [string]: { [string]: string } } = {}
		for _, v in { "wide", "tall" } do
			views[v] = {}
			for _, id in { "boar", "wolf", "bear" } do
				for i = 1, 2 do
					views[v][("%s_%d"):format(id, i)] = ("%s/%s-%s-%d.png"):format(root, v, id, i)
				end
			end
		end
		return views
	end

	it("hides every item behind a seeded code", function()
		local p = Packet.build(lineup(), { seed = 7, frames = frames "in" })
		expect(#p.files):toBe(13)
		for _, f in p.files do
			expect(f.path:find("boar", 1, true)):toBe(nil)
		end
		expect((p.files[1].contents or ""):find(p.key.entries[1].code, 1, true) ~= nil):toBe(true)
		expect(Packet.build(lineup(), { seed = 7, frames = frames "in" }).key):toEqual(p.key)
		local codes: { [string]: boolean }, n = {}, 0
		for seed = 1, 5 do
			local c = Packet.build(lineup(), { seed = seed, frames = frames "in" }).key.entries[1].code
			if not codes[c] then
				codes[c], n = true, n + 1
			end
		end
		expect(n > 1):toBe(true)
	end)

	it("refuses a missing frame and an item that its files give away", function()
		throws("give it away", Packet.build, lineup "closeup", { seed = 1, frames = frames "in" })
		local short, mixed = frames "in", frames "in"
		short.tall, mixed.wide.bear_1 = {}, "in/bear.jpg"
		throws("the view tall has no frame", Packet.build, lineup(), { seed = 1, frames = short })
		throws("give it away", Packet.build, lineup(), { seed = 1, frames = mixed })
	end)

	it("writes the packet apart from its key", function(_, context)
		local root = temporary(context, "verify-blind-packet")
		local views, files = frames(root), E.lute.loader().files
		for _, v in views do
			for name, path in v do
				fs.writeStringToFile(path, name)
			end
		end
		local p = Packet.build(lineup(), { seed = 3, frames = views })
		Packet.write(root .. "/packet", root .. "/key.json", p, files, L.encode)
		local e = p.key.entries[1]
		expect(fs.readFileToString(("%s/packet/tall/%s/2.png"):format(root, e.code))):toBe(e.id .. "_2")
		expect(Packet.decodeKey(L.parse(fs.readFileToString(root .. "/key.json")))):toEqual(p.key)
		throws("outside the packet", Packet.write, root .. "/other", root .. "/other/key.json", p, files, L.encode)
		throws("already exists", Packet.write, root .. "/packet", root .. "/key.json", p, files, L.encode)
	end)

	it("grades reviewers against a quorum", function()
		local key = Packet.build(lineup(), { seed = 3, frames = frames "in" }).key
		local ok: { [string]: string }, bad: { [string]: string } = {}, {}
		for i, e in key.entries do
			ok[e.code], bad[e.code] = " " .. e.answer:lower(), if i == 1 then "OTHER" else e.answer
		end
		local split = Packet.grade(key, { ok, bad, bad }, { reviewers = 3, agree = 2 / 3 })
		expect(split.faults):toEqual { key.entries[1].id .. " was told apart by 1 of 3 reviewers" }
		local g1 = Packet.grade(key, { ok, ok, bad }, { reviewers = 3, agree = 2 / 3 }).ok
		local g2 = Packet.grade(key, { ok }, { reviewers = 3, agree = 0.5 }).ok
		local g3 = Packet.grade(key, {}, { reviewers = 1, agree = 0.5 }).ok
		expect({ g1, g2, g3 }):toEqual { true, false, false }
	end)
end)

return nil
