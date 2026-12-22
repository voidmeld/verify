--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"
local Core = require "../src/core"
local temporary = require "./temporary"
local Lute = require "../src/lute"
local Wire = require "../src/lute/wire"

local SOURCE = "return { speed = 16, sound = true, sound2 = false }\n"

type Bench = {
	root: string,
	source: string,
	planted: { string },
	options: (faults: { Lute.Fault }) -> Lute.FaultOptions,
}

local function bench(context: Core.Context): Bench
	local root = temporary(context, "verify-faults")
	fs.createDirectory(root .. "/tree/src", { makeParents = true })
	local source = root .. "/tree/src/walk.luau"
	fs.writeStringToFile(source, SOURCE)
	local planted: { string } = {}
	return {
		root = root,
		source = source,
		planted = planted,
		options = function(faults: { Lute.Fault }): Lute.FaultOptions
			return {
				worktree = root .. "/tree",
				directory = root .. "/faults",
				faults = faults,
				run = function(fault: Lute.Fault?): { Lute.FaultRun }
					local text = fs.readFileToString(source)
					table.insert(planted, if fault ~= nil then fault.name else "clean")
					local slow = text:find("speed = 16", 1, true) == nil
					local silent = text:find("sound = true", 1, true) == nil
					return {
						{ checks = { { name = "walks_fast", ok = not slow, detail = "" } } },
						{
							checks = {
								{ name = "steps_are_heard", ok = not silent, detail = "" },
								{ name = "arrives_in_time", ok = not (slow and silent), detail = "" },
							},
						},
					}
				end,
			}
		end,
	}
end

local function slow(): Lute.Fault
	return {
		name = "slow",
		file = "src/walk.luau",
		find = "speed = 16",
		replace = "speed = 1",
		caught = { "walks_fast" },
	}
end

describe("planted faults", function()
	it("passes when each fault fails its own check and leaves the worktree as it was", function(_, context)
		local self = bench(context)
		local outcome = Lute.faults.run(self.options {
			slow(),
			{
				name = "silent",
				file = "src/walk.luau",
				find = "sound = true",
				replace = "sound = false",
				caught = { "steps_are_heard" },
			},
		})
		expect(outcome.ok):toBe(true)
		expect(self.planted):toEqual { "clean", "slow", "silent" }
		expect({ outcome.rows[1].status, outcome.rows[2].status }):toEqual { "caught", "caught" }
		expect(outcome.rows[1].failed):toEqual { "walks_fast" }
		expect(outcome.uncaught):toEqual {}
		expect(fs.readFileToString(self.source)):toBe(SOURCE)
		local saved = Wire.record(Wire.parse(fs.readFileToString(self.root .. "/faults/faults.json")))
		expect(saved.ok):toBe(true)
		expect(fs.exists(self.root .. "/faults/planted.json")):toBe(false)
	end)

	it("reports a fault that nothing catches", function(_, context)
		local self = bench(context)
		local outcome = Lute.faults.run(self.options {
			{
				name = "quiet flag",
				file = "src/walk.luau",
				find = "sound2 = false",
				replace = "sound2 = true",
				caught = { "steps_are_heard" },
			},
			slow(),
		})
		expect(outcome.ok):toBe(false)
		expect(outcome.uncaught):toEqual { "quiet flag" }
		expect(outcome.rows[1].status):toBe "uncaught"
		expect(outcome.rows[1].detail):toBe "still passed: steps_are_heard"
		expect(outcome.rows[2].status):toBe "caught"
	end)

	it("separates a fault that also breaks unrelated checks from an allowed side effect", function(_, context)
		local self = bench(context)
		local both: Lute.Fault = {
			name = "both",
			file = "src/walk.luau",
			find = "speed = 16, sound = true",
			replace = "speed = 1, sound = false",
			caught = { "walks_fast" },
			allowed = { "steps_are_heard" },
		}
		local outcome = Lute.faults.run(self.options { both })
		expect(outcome.ok):toBe(false)
		expect({ outcome.rows[1].status, outcome.rows[1].detail }):toEqual { "unrelated", "also failed: arrives_in_time" }
		expect(outcome.uncaught):toEqual {}
		local allowed: Lute.Fault = {
			name = both.name,
			file = both.file,
			find = both.find,
			replace = both.replace,
			caught = both.caught,
			allowed = { "steps_are_heard", "arrives_in_time" },
		}
		expect(Lute.faults.run(self.options { allowed }).ok):toBe(true)
	end)

	it("never counts a run that did not finish or an edit that did not apply as a catch", function(_, context)
		local self = bench(context)
		local options = self.options { slow() }
		local base = options.run
		local function outcomeOf(run: (Lute.Fault) -> { read [number]: Lute.FaultRun }): Lute.FaultRow
			local outcome = Lute.faults.run {
				worktree = options.worktree,
				directory = options.directory,
				faults = options.faults,
				run = function(fault: Lute.Fault?): { read [number]: Lute.FaultRun }
					return if fault == nil then base(nil) else run(fault)
				end,
			}
			expect(outcome.ok):toBe(false)
			expect(fs.readFileToString(self.source)):toBe(SOURCE)
			return outcome.rows[1]
		end
		local raised = outcomeOf(function(): { Lute.FaultRun }
			error("the build broke", 0)
		end)
		expect({ raised.status, raised.detail }):toEqual { "broken", "the build broke" }
		local refused = outcomeOf(function(): { Lute.FaultRun }
			return {
				{
					stage = "attach",
					detail = "no Studio",
					checks = { { name = "walks_fast", ok = false, detail = "nothing reported this check" } },
				},
			}
		end)
		expect({ refused.status, refused.detail }):toEqual { "broken", "the run stopped at attach: no Studio" }
		local empty = outcomeOf(function(): { Lute.FaultRun }
			return { { detail = "no declaration" } }
		end)
		expect(empty.detail):toBe "the run reported no checks: no declaration"
	end)

	it(
		"refuses an edit that does not match once, a check that the clean run lacks and an outside file",
		function(_, context)
			local self = bench(context)
			local function broken(find: string, caught: string, file: string?): string?
				local outcome = Lute.faults.run(self.options {
					{
						name = "edit",
						file = file or "src/walk.luau",
						find = find,
						replace = "x",
						caught = { caught },
					},
				})
				expect(outcome.rows[1].status):toBe "broken"
				expect(fs.readFileToString(self.source)):toBe(SOURCE)
				return outcome.rows[1].detail
			end
			expect(broken("speed = 17", "walks_fast")):toBe "the text to replace occurs 0 times in src/walk.luau; it must occur once"
			expect(broken("sound", "walks_fast")):toBe "the text to replace occurs 2 times in src/walk.luau; it must occur once"
			expect(broken("speed = 16", "walks_fsat")):toBe "the clean run has no check named walks_fsat"
			expect(tostring(broken("speed = 16", "walks_fast", "../outside.luau"))):toContain "leaves the worktree"
			expect(#self.planted):toBe(4)
		end
	)

	it("plants nothing when the clean run fails", function(_, context)
		local self = bench(context)
		fs.writeStringToFile(self.source, "return { speed = 1, sound = true }\n")
		local outcome = Lute.faults.run(self.options { slow() })
		expect(outcome.ok):toBe(false)
		expect(outcome.detail):toBe "the clean run did not pass: walks_fast"
		expect(self.planted):toEqual { "clean" }
		expect(outcome.rows):toEqual {}
	end)

	it("restores a fault that an interrupted run left behind", function(_, context)
		local self = bench(context)
		local planted = SOURCE:gsub("speed = 16", "speed = 1")
		fs.createDirectory(self.root .. "/faults")
		local journal = self.root .. "/faults/planted.json"
		fs.writeStringToFile(
			journal,
			Lute.encode { name = "slow", path = self.source, original = SOURCE, planted = planted }
		)
		fs.writeStringToFile(self.source, planted)
		local outcome = Lute.faults.run(self.options { slow() })
		expect({ outcome.ok, outcome.recovered }):toEqual { true, "slow" }
		expect(fs.readFileToString(self.source)):toBe(SOURCE)

		fs.writeStringToFile(
			journal,
			Lute.encode { name = "slow", path = self.source, original = SOURCE, planted = planted }
		)
		fs.writeStringToFile(self.source, "return { mine = true }\n")
		local ok, reason: unknown = pcall(Lute.faults.restore, self.root .. "/faults")
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "changed while the fault slow was planted"
		expect(fs.readFileToString(self.source)):toBe "return { mine = true }\n"
		expect(fs.exists(journal)):toBe(true)
	end)

	it("notes an absolute path for a relative worktree, so that any later process can restore it", function(_, context)
		local self = bench(context)
		if system.win32 then
			return
		end
		local _, depth = tostring(process.cwd()):gsub("/", "")
		local noted: { string } = {}
		local options = self.options { slow() }
		local outcome = Lute.faults.run {
			worktree = ("../"):rep(depth) .. options.worktree:sub(2),
			directory = options.directory,
			faults = options.faults,
			run = function(fault: Lute.Fault?): { read [number]: Lute.FaultRun }
				if fault ~= nil then
					local journal = Core.shape.record(
						Lute.parse(fs.readFileToString(options.directory .. "/planted.json")),
						"planted fault"
					)
					table.insert(noted, tostring(journal.path))
				end
				return options.run(fault)
			end,
		}
		expect(outcome.ok):toBe(true)
		expect(#noted):toBe(1)
		expect(noted[1]:sub(1, 1)):toBe "/"
		expect(fs.readFileToString(self.source)):toBe(SOURCE)
	end)

	it("turns the entries of a sweep into runs", function()
		local viewport = Lute.scenario.viewport.profile "desktop"
		local runs = Lute.faults.fromSweep {
			ok = false,
			failed = { "desktop" },
			skipped = {},
			entries = {
				{
					viewport = "desktop",
					case = { name = "desktop", viewport = viewport, values = {} },
					runId = "a",
					ok = false,
					detail = "cannot reserve",
				},
			},
		}
		expect(runs):toEqual { { stage = "reserve", detail = "cannot reserve" } }
	end)
end)

return nil
