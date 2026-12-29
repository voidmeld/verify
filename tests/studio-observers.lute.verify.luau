--!strict

local Test, Brief, temporary, Scripted =
	require "./harness", require "./brief", require "./temporary", require "./scripted-studio"
local describe, it, expect, constant = Test.describe, Test.it, Test.expect, Brief.constant
local Checkpoints = require "../src/lute/studio-checkpoints"
local Lute = require "../src/lute"
local Kit = require "./lib/observer-fixture"
local obs, drive, found = Kit.obs, Kit.drive, Kit.found
local IDLE, DONE, held, passed = Scripted.IDLE, Scripted.DONE, Scripted.held, Scripted.passed
local labels, at = Scripted.labels, Scripted.at

local function modelOf(self: Scripted.Fake, code: string): string?
	for _, ev in self.events do
		if ev.label == code then
			return tostring(ev.arguments.datamodel_type)
		end
	end
	return nil
end

describe("checkpoint drive observers", function()
	it("installs before the first release and reads at a hold or before Play stops", function(_, ctx)
		local root = temporary(ctx, "verify-observers")
		local self = Scripted.fake(root, { held "entry", IDLE, held "exit", DONE })
		self.replies = { ["read frames"] = '{"jumps":0}', ["read ledger"] = "3", ["read exit"] = "open" }
		local out = drive(self, root, {
			obs("frames", "read frames", "watch frames"),
			obs("ledger", "read ledger", "watch ledger", "Server"),
			obs("door", "read exit", nil, nil, "exit"),
		}, function(o)
			o.result = constant "page"
		end)
		local frames, door = found(out, "frames"), found(out, "door")
		expect({
			out.status,
			out.warnings,
			modelOf(self, "watch frames"),
			modelOf(self, "watch ledger"),
			modelOf(self, "read ledger"),
		}):toEqual {
			"done",
			{},
			"Client",
			"Server",
			"Server",
		}
		expect(labels(self)):toEqual(
			string.split(
				"play,poll,return 'verify-observer-ready',watch frames,watch ledger,screen_capture,release:entry,poll,poll,screen_capture,read exit,release:exit,poll,page,read frames,read ledger,get_console_output,stop play",
				","
			)
		)
		expect({
			frames.status,
			frames.context,
			frames.text,
			frames.installedAt,
			frames.readAt ~= nil,
			door.text,
			door.at,
			door.installedAt,
		}):toEqual {
			"read",
			"Client",
			'{"jumps":0}',
			100,
			true,
			"open",
			"exit",
		}
	end)

	it("keeps the first checkpoint held until every data model answers", function(_, ctx)
		local root, probes = temporary(ctx, "verify-observers-late"), 0
		local self = Scripted.fake(root, { held "entry", held "entry", held "entry", DONE })
		self.respond = function(code, dm): Lute.StudioExchange?
			if code ~= "return 'verify-observer-ready'" then
				return nil
			end
			expect(dm):toBe "Server"
			probes += 1
			return if probes < 3 then { status = "answered", result = Scripted.failure "no Server data model" } else nil
		end
		local out = drive(self, root, { obs("ledger", "read", "watch", "Server") })
		local ls = labels(self)
		expect({
			out.status,
			probes,
			assert(table.find(ls, "watch")) < assert(table.find(ls, "release:entry")),
			found(out, "ledger").status,
		}):toEqual { "done", 3, true, "read" }
	end)

	it("reports an install that errors and never repeats it or reads after it", function(_, ctx)
		local root = temporary(ctx, "verify-observers-install")
		local self = Scripted.fake(root, { held "entry", IDLE, DONE })
		self.errors.watch = "attempt to index nil"
		local out, installs = drive(self, root, { obs("frames", "read", "watch") }), 0
		for _, label in labels(self) do
			installs += if label == "watch" then 1 else 0
		end
		local rec = found(out, "frames")
		expect({ out.status, rec.status, rec.detail, out.warnings, installs, at(self, "read") }):toEqual {
			"done",
			"failed",
			"install: attempt to index nil (answered)",
			{ "observer frames: install: attempt to index nil (answered)" },
			1,
			nil,
		}
	end)

	it("reports a read that errors and still reads the other observers", function(_, ctx)
		local root = temporary(ctx, "verify-observers-read")
		local self = Scripted.fake(root, { held "entry", DONE })
		self.errors["read broken"] = "monitor is gone"
		local out = drive(self, root, { obs("broken", "read broken", nil, nil, "entry"), obs("whole", "read whole") })
		local b = found(out, "broken")
		expect({ b.status, b.detail, found(out, "whole").status, at(self, "release:entry") ~= nil }):toEqual {
			"failed",
			"read: monitor is gone (answered)",
			"read",
			true,
		}
	end)

	it("names an observer whose checkpoint never paused and still reads the rest after a timeout", function(_, ctx)
		local root = temporary(ctx, "verify-observers-skipped")
		local out = drive(Scripted.fake(root, { held "entry", IDLE }), root, {
			obs("door", "read exit", nil, nil, "exit"),
			obs("frames", "read frames", "watch"),
		})
		local d = found(out, "door")
		expect({ out.status, d.status, d.detail, found(out, "frames").status }):toEqual {
			"timed_out",
			"skipped",
			"checkpoint exit did not pause",
			"read",
		}
	end)

	it("says why nothing was installed when the run ends first", function(_, ctx)
		local root, list = temporary(ctx, "verify-observers-refused"), { obs("frames", "read", "watch") }
		local refused = drive(Scripted.fake(root, { '{"refused":"no route"}' }), root, list)
		local unarmed, absent = Scripted.fake(root, { DONE }), Scripted.fake(root, { DONE })
		unarmed.errors.arm, absent.errors["return 'verify-observer-ready'"] = "no seat", "no Server data model"
		local stopped = drive(unarmed, root, list, function(o)
			o.arm = "arm"
		end)
		local waited = drive(absent, root, { obs("ledger", "read", nil, "Server") })
		expect({
			refused.status,
			refused.observations[1].detail,
			stopped.observations[1].detail,
			waited.observations[1].status,
		}):toEqual {
			"refused",
			"the run ended before the observers were installed",
			"Play did not start",
			"skipped",
		}
		expect(waited.observations[1].detail):toContain "Server readiness: no Server data model"
	end)

	it("reads a long observation in pages", function(_, ctx)
		local root = temporary(ctx, "verify-observers-pages")
		local self = Scripted.fake(root, { DONE })
		self.replies = { ["1:4"] = "abcd", ["5:4"] = "ef" }
		local out = drive(self, root, {
			obs("trace", function(offset: number, size: number): string
				return ("%d:%d"):format(offset, size)
			end),
		}, function(o)
			o.pageBytes = 4
		end)
		expect(found(out, "trace").text):toBe "abcdef"
	end)

	it("refuses an invalid observer before Play starts", function(_, ctx)
		local root = temporary(ctx, "verify-observers-invalid")
		local self = Scripted.fake(root, { DONE })
		local function detail(list: { Checkpoints.Observer }): string?
			local out = drive(self, root, list)
			expect(out.status):toBe "faulted"
			return out.detail
		end
		local decoded: { Checkpoints.Observer } = {}
		Lute.chunk.load(
			"table.insert(observers, { name = 'a' })",
			{ environment = { table = table, observers = decoded } }
		)()
		expect({
			detail { obs("a b", "x"), obs("a_b", "y") },
			detail { obs("HUD", "x"), obs("hud", "y") },
			detail { { name = "a", context = "Edit", read = "x" } },
			detail { obs("a", "x", nil, nil, "") },
			detail { obs("", "x") },
			detail(decoded),
			at(self, "play"),
		}):toEqual {
			"observer name a_b is used twice, ignoring case",
			"observer name hud is used twice, ignoring case",
			"observer a needs the context Client or Server, not Edit",
			"observer a has an empty at, read or install",
			"observer 1 needs a name",
			"observer a needs a read, as Luau text or a page function",
			nil,
		}
	end)

	it("asks an install again until it is ready and holds the first checkpoint until then", function(_, ctx)
		local root, entry = temporary(ctx, "verify-observers-ask-again"), held "entry"
		local self = Scripted.fake(root, { entry, entry, entry, entry, entry, DONE })
		self.replies = { ["read frames"] = "3", ["read clock"] = "9" }
		local answers = { "not_ready", "not_ready|no character yet", "not_ready\n", " not_ready | later " }
		self.respond = function(code): Lute.StudioExchange?
			local ans = if code == "watch frames" then table.remove(answers, 1) else nil
			return if ans ~= nil then { status = "answered", result = Scripted.text(ans) } else nil
		end
		local out, counts: { [string]: number } =
			drive(
				self,
				root,
				{ obs("frames", "read frames", "watch frames"), obs("clock", "read clock", "watch clock") }
			),
			{}
		for _, ev in self.events do
			counts[ev.label] = (counts[ev.label] or 0) + 1
		end
		expect({
			out.status,
			out.warnings,
			counts["watch frames"],
			counts["watch clock"],
			assert(at(self, "screen_capture")) >= assert(found(out, "frames").installedAt),
			found(out, "frames").text,
		}):toEqual {
			"done",
			{},
			5,
			1,
			true,
			"3",
		}
	end)

	it("fails an install that is never ready with its last reason", function(_, ctx)
		local root = temporary(ctx, "verify-observers-never-ready")
		local cases: { { s: { string }, st: string, d: string?, o: string } } = {
			{
				s = { held "entry" },
				st = "timed_out",
				d = "the scenario did not finish before its deadline; last observer frames: install: it was not ready: no character",
				o = "install: the run ended while it was not ready: no character",
			},
			{
				s = { held "entry", passed "entry", DONE },
				st = "done",
				o = "install: the hold at entry had ended while it was not ready: no character",
			},
		}
		for _, c in cases do
			local self = Scripted.fake(root, c.s)
			self.replies = { watch = "not_ready|no character" }
			local out = drive(self, root, { obs("frames", "read frames", "watch") })
			local rec = found(out, "frames")
			expect({ out.status, out.detail, rec.status, rec.detail, at(self, "read frames") }):toEqual {
				c.st,
				c.d,
				"failed",
				c.o,
				nil,
			}
		end
	end)

	it("fails an install that comes after the first hold or after the scenario finished", function(_, ctx)
		local root, list =
			temporary(ctx, "verify-observers-too-late"),
			{ obs("frames", "read frames", "watch"), obs("clock", "read clock") }
		for _, c in
			{
				{ s = { passed "entry", DONE }, d = "install: the hold at entry had ended" },
				{ s = { DONE }, d = "install: the scenario had finished" },
			}
		do
			local self = Scripted.fake(root, c.s)
			local out = drive(self, root, list)
			local f = found(out, "frames")
			expect({ f.status, f.detail, at(self, "watch"), at(self, "read frames"), found(out, "clock").status }):toEqual {
				"failed",
				c.d,
				nil,
				nil,
				"read",
			}
		end
	end)
end)

return nil
