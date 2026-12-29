--!strict

local Test, Brief, temporary, Scripted =
	require "./harness", require "./brief", require "./temporary", require "./scripted-studio"
local describe, it, expect, constant = Test.describe, Test.it, Test.expect, Brief.constant
local fs, Checkpoints = require "@std/fs", require "../src/lute/studio-checkpoints"
local Lute = require "../src/lute"
local Kit = require "./lib/observer-fixture"
local obs, drive, found = Kit.obs, Kit.drive, Kit.found
local IDLE, DONE, LOST, held, passed = Scripted.IDLE, Scripted.DONE, Scripted.LOST, Scripted.held, Scripted.passed
local at = Scripted.at

describe("checkpoint drive observers", function()
	it("fails an install when the first hold ended while a data model was not ready", function(_, ctx)
		local root, list = temporary(ctx, "verify-observers-slow-model"), { obs("ledger", "read", "watch", "Server") }
		for _, states in { { held "entry", held "exit", DONE }, { held "entry", passed "entry", DONE } } do
			local self, probes = Scripted.fake(root, states), 0
			self.respond = function(code): Lute.StudioExchange?
				if code ~= "return 'verify-observer-ready'" then
					return nil
				end
				probes += 1
				return if probes == 1 then { status = "answered", result = Scripted.failure "no Server" } else nil
			end
			local out = drive(self, root, list)
			local rec, last = found(out, "ledger"), out.checkpoints[#out.checkpoints]
			expect({ rec.status, rec.detail, last.name, last.image }):toEqual {
				"failed",
				"install: the hold at entry had ended",
				"entry",
				nil,
			}
		end
	end)

	it("sees a hold that came and went between two polls", function(_, ctx)
		local root, list, missed =
			temporary(ctx, "verify-observers-fast-hold"),
			{ obs("frames", "read frames", "watch") },
			"its hold ended before the driver captured it"
		local second, both =
			'{"checkpoint":"exit","held":true,"holds":["entry","exit"]}',
			'{"checkpoint":"exit","held":false,"holds":["entry","exit"]}'
		local cases: { { s: { string }, l: { [string]: string }, o: string } } = {
			{ s = { second, DONE }, l = { entry = missed }, o = "failed" },
			{ s = { both, DONE }, l = { entry = missed, exit = missed }, o = "failed" },
			{ s = { '{"done":true,"holds":["entry"]}' }, l = { entry = missed }, o = "failed" },
			{ s = { IDLE, second, DONE }, l = { entry = missed }, o = "read" },
		}
		for _, c in cases do
			local self, late: { [string]: string } = Scripted.fake(root, c.s), {}
			local out = drive(self, root, list)
			for _, row in out.checkpoints do
				if row.late then
					expect(row.image):toBeNil()
					late[row.name] = tostring(row.detail)
				end
			end
			expect({ out.status, late, found(out, "frames").status, at(self, "watch") ~= nil }):toEqual {
				"done",
				c.l,
				c.o,
				c.o == "read",
			}
		end
		local broken = drive(Scripted.fake(root, { '{"held":false,"holds":[1]}' }), root, list)
		expect(broken.status):toBe "timed_out"
		expect(tostring(broken.detail)):toContain "unreadable poll"
	end)

	it("fails a read that returns nothing", function(_, ctx)
		local root = temporary(ctx, "verify-observers-empty")
		local self = Scripted.fake(root, { DONE })
		self.replies["read frames"], self.replies.page = "", ""
		local out = drive(self, root, { obs("frames", "read frames"), obs("trace", constant "read frames") })
		for _, rec in out.observations do
			expect({ rec.status, rec.detail, rec.text }):toEqual { "failed", "read: returned nothing" }
		end
	end)

	it("keeps reading after a page function raises, at a hold and at the end", function(_, ctx)
		local root = temporary(ctx, "verify-observers-raise")
		local function broken(): string
			error("no offset", 0)
		end
		local self = Scripted.fake(root, { held "entry", DONE })
		local out = drive(self, root, {
			obs("a", broken, nil, nil, "entry"),
			obs("b", "read b", nil, nil, "entry"),
			obs("c", broken),
			obs("d", "read d"),
		})
		expect({ out.status, at(self, "release:entry") ~= nil, found(out, "b").status, found(out, "d").status }):toEqual {
			"done",
			true,
			"read",
			"read",
		}
		for _, name in { "a", "c" } do
			local rec = found(out, name)
			expect({ rec.status, rec.detail }):toEqual { "failed", "read raised: no offset" }
		end
	end)

	it("fails a text read that fills a whole page, because the rest may be cut off", function(_, ctx)
		local root = temporary(ctx, "verify-observers-cut")
		local self = Scripted.fake(root, { DONE })
		self.replies = { ["read long"] = "abcd", ["read short"] = "abc" }
		local out = drive(self, root, { obs("long", "read long"), obs("short", "read short") }, function(o)
			o.pageBytes = 4
		end)
		expect({ found(out, "long").detail, found(out, "short").text }):toEqual {
			"read: 4 bytes may be cut off; give read as a function of offset and size",
			"abc",
		}
	end)

	it("stops reading pages at the deadline of the drive", function(_, ctx)
		local root = temporary(ctx, "verify-observers-endless")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.respond = function(code): Lute.StudioExchange?
			if code ~= "endless" then
				return nil
			end
			self.clock.now += 10
			return { status = "answered", result = Scripted.text "abcd" }
		end
		local endless = constant "endless"
		local out = drive(self, root, { obs("hold", endless, nil, nil, "entry"), obs("last", endless) }, function(o)
			o.pageBytes, o.deadlineSeconds = 4, 60
		end)
		expect({ found(out, "hold").detail, found(out, "last").detail, at(self, "stop play") ~= nil }):toEqual {
			"read: more pages remained after 24 bytes at the deadline",
			"read: more pages remained after 12 bytes at the deadline",
			true,
		}
	end)

	it("stops at once and names the cause wherever the session is lost", function(_, ctx)
		local root = temporary(ctx, "verify-observers-lost")
		local list = {
			obs("a", "read a", "watch a", "Server", "entry"),
			obs("b", "read b", "watch b", "Server", "entry"),
			obs("c", "read c"),
			obs("d", "read d"),
		}
		local lost, gone =
			"studio_mcp_exited; the request may have been applied (possibly_sent)", "the session was lost"
		local cases: { { at: string, st: string, d: string?, ds: { string? }, nv: string } } = {
			{ at = "poll", st = "faulted", d = "poll: " .. lost, ds = { gone, gone, gone, gone }, nv = "watch a" },
			{
				at = "release:entry",
				st = "faulted",
				d = "release entry: " .. lost,
				ds = { nil, nil, gone, gone },
				nv = "read c",
			},
			{
				at = "return 'verify-observer-ready'",
				st = "faulted",
				d = "Server readiness: " .. lost,
				ds = { gone, gone, gone, gone },
				nv = "watch a",
			},
			{
				at = "watch a",
				st = "faulted",
				d = "observer a: install: " .. lost,
				ds = { "install: " .. lost, gone, gone, gone },
				nv = "watch b",
			},
			{
				at = "read a",
				st = "faulted",
				d = "observer a: read: " .. lost,
				ds = { "read: " .. lost, gone, gone, gone },
				nv = "read b",
			},
			{ at = "read c", st = "done", ds = { nil, nil, "read: " .. lost, gone }, nv = "read d" },
		}
		for _, c in cases do
			local self = Scripted.fake(root, { held "entry", DONE })
			self.exchanges[c.at] = LOST
			local out = drive(self, root, list)
			expect({ out.status, out.detail, at(self, c.nv), at(self, "stop play") ~= nil }):toEqual {
				c.st,
				c.d,
				nil,
				true,
			}
			for i, rec in out.observations do
				expect(rec.detail):toBe(c.ds[i])
			end
		end
	end)

	it("marks a checkpoint whose hold ended before the driver released it", function(_, ctx)
		local root = temporary(ctx, "verify-late-release")
		local self = Scripted.fake(root, { held "entry", held "exit", DONE })
		self.replies["release:entry"], self.replies["release:exit"] = "late|entry", "released|exit"
		local out = Checkpoints.drive(Scripted.session(self), Scripted.options(self, root, nil))
		expect({
			out.status,
			out.checkpoints[1].late,
			out.checkpoints[2].late,
			out.warnings,
			fs.exists(root .. "/frames/01-entry.png"),
		}):toEqual {
			"done",
			true,
			nil,
			{ "checkpoint entry: the hold ended before the driver released it" },
			true,
		}
	end)
end)

return nil
