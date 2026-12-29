--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Gate = require "../src/gate"
local Lute = require "../src/lute"
local Files = require "../src/lute/files"
local LuteRuntime = require "../src/lute/runtime"
local Test = require "./harness"
local F = require "./lib/gate-fixture"

local describe, it, expect = Test.describe, Test.it, Test.expect
local ROOT, WIN, NL = ".lute/tmp/verify-gate-test", F.WIN, F.NL
local H = F.luteHost(ROOT)
local rec, st, dt, sh, eq, has, cp = F.rec, F.st, F.dt, F.sh, F.eq, F.has, F.cp
local rawFx, fx, goodFx, specs, runG, runIn = H.rawFx, H.fx, H.goodFx, H.specs, H.runG, H.runIn
local virtRt, runRt, cutting, talk, runCli = H.virtRt, H.runRt, H.cutting, H.talk, H.cli

describe("shared gate process slots", function()
	local function exercise(limit: number, cmdFail: boolean?, dl: number?): (Gate.Outcome, number, number, number)
		local act, peak, wrk, wPeak, oPeak, cmdAct = 0, 0, 0, 0, 0, false
		local rt: LuteRuntime.Runtime
		rt = virtRt(function(argv: { string }): LuteRuntime.ProcessResult
			local w = table.find(argv, "examples/worker.luau")
			act += 1
			peak = math.max(peak, act)
			if w then
				wrk += 1
				wPeak, oPeak = math.max(wPeak, wrk), if cmdAct then math.max(oPeak, wrk) else oPeak
				rt.time.wait(0.15)
				local u = Lute.decodeBatch(fs.readFileToString(argv[w + 1])).units[1]
				fs.writeStringToFile(argv[w + 2], Lute.encode(F.passRpt(u.locator .. "::pass", u.locator)))
				wrk -= 1
			else
				cmdAct = true
				rt.time.wait(0.05)
				cmdAct = false
			end
			act -= 1
			if w == nil and cmdFail then
				error("process start failed", 0)
			end
			return { ok = true, exitcode = 0, stdout = "", stderr = "" }
		end)
		local locs = { "one", "two", "three", "four", "five", "six" }
		local sp = specs(locs, { exclusive = false, isolate = true, workers = 4, deadlineSeconds = dl or 5 })
		local ps = { F.cmd("command", { argv = { "probe-command" }, exclusive = false }), sp }
		return runRt(rt, "process-slots", ps, { concurrency = 2 }, limit), peak, wPeak, oPeak
	end
	it("shares slots, releases on start failure, respects deadlines and rejects invalid limits", function()
		local ok, pk, wp, op = exercise(4)
		assert(
			ok.acceptance.verdict == "release" and Gate.testCases(ok).passed == 7 and pk == 4 and op == 3 and wp == 4
		)
		local fl, fp = exercise(1, true)
		assert(st(fl, "command") == "failed" and st(fl, "specs") == "passed" and fp == 1)
		local tm, tp, tw = exercise(1, false, 0.02)
		assert(st(tm, "command") == "passed" and st(tm, "specs") == "failed")
		assert(Gate.testCases(tm).timedOut == 6 and tp == 1 and tw == 0)
		for _, limit in { 0, -1, 1.5, math.huge, math.nan } do
			expect(function()
				exercise(limit)
			end):toThrow "processLimit must be a positive integer"
		end
	end)
end)

describe("gate commands and run-bound reports on the Lute host", function()
	it("captures exit codes, logs, signals, deadlines, concurrency, env/cwd and dependency order", function()
		local codes =
			runIn("exit-codes", { sh("good", "echo fine"), sh("bad", "echo to-out; echo to-err >&2; exit 4") })
		local b = rec(codes, "bad")
		assert(st(codes, "good") == "passed" and b.status == "failed" and b.exitcode == 4)
		assert(b.log ~= nil and b.log.stderr == "to-err" .. NL and codes.acceptance.verdict == "failed")
		assert(codes.execution.report.total == 2)
		local txt = fs.readFileToString(assert(b.log.reference))
		has(txt, "to-out")
		has(txt, "exit 4")
		if not WIN then
			local k = runIn(
				"killed",
				{ sh("self", "kill -KILL $$"), sh("watchdog", "kill -KILL $PPID", { deadlineSeconds = 2 }) }
			)
			for _, id in { "self", "watchdog" } do
				local r = rec(k, id)
				assert(r.status == "failed" and r.exitcode == 137)
			end
			eq(k.acceptance.verdict, "failed")
		end
		local hung = runIn("deadline", { sh("hung", "sleep 600; echo late", { deadlineSeconds = 1 }) })
		local hr = rec(hung, "hung")
		assert(hr.status == "timed_out" and hr.timedOut and assert(hr.log).stdout == "")
		assert(not hung.acceptance.releasable)
		local dir = ROOT .. "/meet"
		if fs.exists(dir) then
			fs.removeDirectory(dir, { recursive = true })
		end
		Files.ensureDirectory(dir)
		local function guest(id: string): Gate.ProducerDraft
			local av = { tostring(process.execPath()), "run", "tests/programs/meet.luau", dir, id, "2" }
			return F.cmd(id, { argv = av })
		end
		eq(runIn("overlap", { guest "a", guest "b" }, { concurrency = 2 }).acceptance.verdict, "release")
		local act, pk = 0, 0
		local rt: LuteRuntime.Runtime
		rt = virtRt(function(): LuteRuntime.ProcessResult
			act += 1
			pk = math.max(pk, act)
			rt.time.wait(1)
			act -= 1
			return { ok = true, exitcode = 0, stdout = "", stderr = "" }
		end)
		local ps = { sh("a", "sleep 1"), sh("b", "sleep 1"), sh("c", "sleep 1") }
		local lim = runRt(rt, "concurrent", ps, { concurrency = 2 })
		assert(lim.acceptance.verdict == "release" and pk == 2 and rt.time.clock() >= 2 and rt.time.clock() < 3)
		local dl = runIn(
			"run-deadline",
			{ sh("first", "sleep 600"), sh("second", "echo never") },
			{ deadlineSeconds = 1 }
		)
		assert(st(dl, "first") == "timed_out" and st(dl, "second") == "timed_out" and dl.acceptance.verdict == "failed")
		has(dt(dl, "second"), "run deadline")
		Files.ensureDirectory(ROOT .. "/cwd")
		local envScript = 'test "$GATE_PROBE" = yes && test -n "$HOME" && test "$(basename "$(pwd)")" = cwd'
		local prb = sh("probe", envScript, { env = { GATE_PROBE = "yes" }, cwd = ROOT .. "/cwd" })
		local ctx = runIn("context", { prb, sh("wrong", 'test "$GATE_PROBE" = yes') })
		assert(st(ctx, "probe") == "passed" and st(ctx, "wrong") == "failed")
		local mk = ROOT .. "/order.txt"
		Files.ensureDirectory(ROOT)
		Files.removeIfPresent(mk)
		local function app(id: string, after: { string }?): Gate.ProducerDraft
			local wCmd = ("echo %s>>%s"):format(id, (string.gsub(mk, "/", "\\")))
			local av = if WIN
				then { "cmd", "/c", wCmd }
				else { "/bin/sh", "-c", 'printf "%s " "$1" >> ' .. mk, "sh", id }
			return F.cmd(id, { argv = av, after = after })
		end
		local ord = runIn("ordered", { app("third", { "second" }), app("second", { "first" }), app "first" })
		assert(ord.acceptance.verdict == "release")
		eq(fs.readFileToString(mk), if WIN then "first\r\nsecond\r\nthird\r\n" else "first second third ")
	end)
	it("accepts only the current run's report and refuses missing, foreign, malformed or stale reports", function()
		local function stage(rid: string, id: string, bnd: string, name: string): string
			local d = `{ROOT}/{rid}`
			Files.ensureDirectory(d)
			local s = `{d}/{id}-source.json`
			Lute.gate.writeReport(s, bnd, F.passRpt(name, "probe"))
			return s
		end
		local rid = "bound-1"
		local cur = F.cmd(
			"current",
			{ argv = cp(stage(rid, "current", rid, "check-one")), report = { cases = { "check-one" } } }
		)
		local fgn = F.cmd("foreign", { argv = cp(stage(rid, "foreign", "another-run", "check-one")), report = {} })
		local o = runIn("bound", {
			sh("silent", "true", { report = {} }),
			cur,
			fgn,
			sh("garbage", 'printf "not json" > "$1"', { report = {} }),
		}, nil, rid)
		assert(st(o, "silent") == "failed" and st(o, "current") == "passed" and rec(o, "current").reportAccounted)
		assert(st(o, "foreign") == "failed" and st(o, "garbage") == "failed" and o.acceptance.verdict == "failed")
		has(dt(o, "silent"), "without the expected report")
		has(dt(o, "foreign"), "not the current run")
		local sd = ROOT .. "/stale-1"
		Files.ensureDirectory(sd)
		Lute.gate.writeReport(sd .. "/probe.report.json", "stale-1", F.passRpt("old", "probe"))
		local stl = runIn("stale", { sh("probe", "true", { report = {} }) }, nil, "stale-1")
		assert(st(stl, "probe") == "failed")
		has(dt(stl, "probe"), "no report file was written")
	end)
end)

describe("test modules, isolation, selection and persistence on the Lute host", function()
	it("runs spec modules, fails empty/broken/missing modules and missing workers", function()
		local good, emp = goodFx "good", rawFx("empty", "return function() end")
		local brk = rawFx("broken", 'return function() error("registration broke", 0) end')
		local miss = ROOT .. "/modules/absent.verify.luau"
		local ok = runIn("modules-ok", { specs({ good }, { deadlineSeconds = 60 }) })
		assert(st(ok, "specs") == "passed" and rec(ok, "specs").reportAccounted and ok.acceptance.verdict == "release")
		local eo = runIn("modules-empty", { specs({ emp }, { deadlineSeconds = 60 }) })
		assert(st(eo, "specs") == "failed")
		has(dt(eo, "specs"), "reported no case")
		local bo = runIn("modules-broken", { specs({ brk }, { deadlineSeconds = 60 }) })
		local mo = runIn("modules-missing", { specs({ miss }, { deadlineSeconds = 60 }) })
		local nw = runIn("no-worker", { F.specs("examples/none.luau", { "x.verify.luau" }) })
		assert(st(bo, "specs") == "failed" and bo.acceptance.verdict == "failed" and st(mo, "specs") == "failed")
		assert(mo.execution.report.failed >= 1 and st(nw, "specs") == "failed" and not nw.acceptance.releasable)
	end)
	it("isolates sources, reuses pooled workers, attributes faults and handles merge refusals", function(_, cc)
		rawFx("leak-state", "return { leaked = false }")
		local lReq = 'local s = require("./leak-state.verify") return function(h) '
		local pol = rawFx("polluter", lReq .. 'h:case("pollutes", function() s.leaked = true end) end')
		local obs = rawFx("observer", lReq .. 'h:case("clean", function(c) c:expect(s.leaked):toBe(false) end) end')
		local shr = runIn("shared-process", { specs { pol, obs } })
		assert(st(shr, "specs") == "failed")
		has(dt(shr, "specs"), "observer.verify.luau::clean")
		assert(st(runIn("pooled-process", { specs({ pol, obs }, { workers = 2 }) }), "specs") == "passed")
		local iso = runIn("isolated-process", { specs({ pol, obs }, { isolate = true, workers = 2 }) })
		assert(st(iso, "specs") == "passed" and #iso.producers == 1)
		assert(Gate.testCases(iso).total == 2 and iso.acceptance.verdict == "release")
		local srcs: { string } = {}
		local pBody =
			'local p = require "@std/process"\nreturn function(h) h:case("worker-" .. p.pid(), function() end) end'
		for i = 1, 5 do
			table.insert(srcs, rawFx("pool-" .. i, pBody))
		end
		local pld = Gate.testCases(runIn("pool-reuse", { specs(srcs, { workers = 2 }) }))
		local pids: { [string]: boolean }, pc = {}, 0
		for _, res in pld.results do
			local pid = assert(res.name:match "worker%-(%d+)$")
			if not pids[pid] then
				pids[pid], pc = true, pc + 1
			end
		end
		eq({ pld.passed, pc }, { 5, 2 })
		local gd, brk =
			goodFx "isolated-good", rawFx("isolated-broken", 'return function() error("registration broke", 0) end')
		local hng, ms = rawFx("isolated-hung", "while true do end"), ROOT .. "/modules/isolated-absent.verify.luau"
		local flt =
			runRt((cutting(hng)), "isolated-faults", { specs({ gd, brk, ms, hng }, { isolate = true, workers = 4 }) })
		local fr, fc = rec(flt, "specs"), Gate.testCases(flt)
		assert(fr.status == "failed" and fc.total == 4 and fc.passed == 1 and fc.failed + fc.timedOut == 3)
		local bads: { string }, exps = {}, { brk, hng, ms }
		for _, res in fc.results do
			if res.status ~= "passed" then
				table.insert(bads, tostring(res.source))
			end
		end
		table.sort(bads)
		table.sort(exps)
		eq({ bads, flt.acceptance.failed }, { exps, { "specs" } })
		has(fr.detail, "3 of 4 reported case(s) did not pass")
		local f1 = fx("duplicate-first", 'h:case("collision", function() end)')
		local f2 = fx("duplicate-second", 'h:case("collision", function() end)')
		local wkBody =
			'local L = require("../../../../src/lute")\nL.worker({ load = function(l) return require("../../../../" .. string.sub(l, 1, -6)) end }, { caseIdStyle = "bare" })'
		local wk = rawFx("duplicate-worker", wkBody)
		local cFmt =
			'local L, G = require("../../../../src/lute"), require("../../../../src/gate")\nlocal o = L.gate.run(G.define({ id = "duplicate-terminal", producers = {{ id = "specs", kind = "tests", worker = %q, locators = {%q, %q}, isolate = true, workers = 2, deadlineSeconds = 6 }} }), {directory = %q})\nassert(o.producers[1].status == "failed" and string.find(o.producers[1].detail or "", "duplicate result id", 1, true) and o.acceptance.verdict == "failed")'
		local ctrl = rawFx("duplicate-controller", string.format(cFmt, wk, f1, f2, ROOT .. "/duplicate-terminal"))
		local dr = require("../src/lute/bounded").run({ tostring(process.execPath()), "run", ctrl }, 8)
		assert(not dr.timedOut and dr.exitcode == 0)
		local bg, bh = goodFx "budget-good", rawFx("budget-hung", "while true do end")
		local rt, lims = cutting(bh)
		local dlo = runRt(
			rt,
			"source-deadline",
			{ specs({ bh, bg }, { isolate = true, workers = 1, sourceDeadlineSeconds = 120 }) }
		)
		cc:attach("source-deadline-outcome.json", "application/json", Lute.encode(dlo))
		eq(lims, { [bh] = "120", [bg] = "120" })
		local dc = Gate.testCases(dlo)
		assert(dc.passed == 1 and dc.timedOut == 1)
		for _, res in dc.results do
			if res.status == "timed_out" then
				eq(res.source, bh)
			end
		end
		F.bad({ F.specs("w", { "a" }, { sourceDeadlineSeconds = 1 }) }, "needs isolate = true")
	end)
	it("filters workers by tier/name, substitutes tier in commands and persists/reruns outcomes", function()
		local tBody =
			'h:case("quick", {tags = {"tier:fast"}, run = function() end}) h:case("long", {tags = {"tier:slow"}, run = function() end}) h:case("always", function() end)'
		local td = fx("tiered", tBody)
		local tg = F.def({ specs({ td }, { tier = "fast" }), sh("other", "echo ok") }, nil, "tier-args")
		local to = runG(tg, "tier-args", { tiers = { "fast" } })
		local tr = rec(to, "specs")
		assert(tr.status == "passed" and #tr.deselected == 1 and to.acceptance.verdict == "selected")
		has(tr.deselected[1], "long")
		eq({ to.scope.deselected, to.acceptance.skippedByTier }, { tr.deselected, {} })
		eq(to.acceptance.notSelected, { "other" })
		local mc = runG(tg, "named-case", { ids = { "specs" }, cases = { "x" } })
		assert(mc.acceptance.verdict == "failed")
		has(mc.acceptance.reasons[1], "were not found")
		local nm = fx("named", 'h:case("opens the door", function() end) h:case("closes the window", function() end)')
		local ng = F.def({ specs { nm }, sh("other", "echo ok") }, nil, "name-args")
		local hit = runG(ng, "name-hit", { nameContains = "the door" })
		assert(
			st(hit, "specs") == "passed" and #rec(hit, "specs").deselected == 1 and hit.acceptance.verdict == "selected"
		)
		local miss = runG(ng, "name-miss", { nameContains = "garage" })
		eq({ hit.acceptance.notSelected, miss.acceptance.verdict }, { { "other" }, "failed" })
		local av = if WIN
			then { "cmd", "/c", "if x{tier}==xfast (exit 0) else (exit 1)" }
			else { "/bin/sh", "-c", 'test "$1" = fast', "sh", "{tier}" }
		local cg = F.def({ F.cmd("probe", { argv = av, tier = "fast" }), sh("other", "echo ok") }, nil, "tier-command")
		local cp1 = st(runG(cg, "tier-command", { tiers = { "fast" } }), "probe")
		eq({ cp1, st(runG(cg, "tier-command-none"), "probe") }, { "passed", "failed" })
		local mg, md = F.def({ sh("probe", "true") }, nil, "malformed-outcome"), ROOT .. "/malformed-outcome"
		Files.ensureDirectory(md)
		local mal = Lute.encode { schemaVersion = Gate.SCHEMA_VERSION, gate = mg.id, digest = mg.digest }
		fs.writeStringToFile(md .. "/latest.json", mal)
		local mo, mr = Lute.gate.last(mg, { directory = md })
		assert(mo == nil)
		has(mr, "invalid")
		local bld: Gate.ProducerDraft = table.clone(sh("assemble", "false"))
		bld.kind = "build"
		local bg, bd = F.def({ bld, sh("probe", "true") }, nil, "rerun-build"), ROOT .. "/rerun-build"
		local bf = runG(bg, "rerun-build-1", nil, bd)
		assert(rec(bf, "assemble").kind == "build" and st(bf, "assemble") == "failed")
		local bl, br = Lute.gate.last(bg, { directory = bd })
		assert(br == nil)
		local bs = assert(Gate.rerun(assert(bl)))
		eq(bs.ids, { "assemble" })
		local ba = runG(bg, "rerun-build-2", bs, bd)
		assert(st(ba, "assemble") == "failed" and st(ba, "probe") == "not_selected")
		local bBody =
			'h:case("fails", function(c) c:expect(1):toBe(2) end) h:case("holds", function(c) c:expect(1):toBe(1) end)'
		local bad = fx("rerun-bad", bBody)
		local rg, rd = F.def({ specs { bad } }, nil, "rerun-gate"), ROOT .. "/rerun"
		eq(runG(rg, "rerun-1", nil, rd).acceptance.verdict, "failed")
		local rl = assert(Lute.gate.last(rg, { directory = rd }))
		local rs = assert(Gate.rerun(rl))
		eq({ rl.runId, rs.ids, #assert(rs.cases) }, { "rerun-1", { "specs" }, 1 })
		local ra = runG(rg, "rerun-2", rs, rd)
		assert(st(ra, "specs") == "failed" and #rec(ra, "specs").deselected == 1 and ra.acceptance.verdict == "failed")
		local ref, rr = Lute.gate.last(F.def({ specs { bad } }, nil, "other-gate"), { directory = rd })
		local none, ab = Lute.gate.last(rg, { directory = ROOT .. "/never" })
		assert(ref == nil and none == nil)
		has(rr, "another gate")
		has(ab, "no earlier outcome")
	end)
end)

describe("the gate command line", function()
	local function df(mods: { string }): Gate.Draft
		return { id = "cli-gate", producers = { sh("alpha", "echo ok"), specs(mods, { deadlineSeconds = 30 }) } }
	end
	local function join(ls: { string }): string
		return table.concat(ls, "\n")
	end
	it("handles CLI flags, census/silent narrowing, watchdog kills and error exit codes", function()
		local nm =
			fx("cli-named", 'h:case("opens the door", function() end) h:case("closes the window", function() end)')
		local ls, cli = talk()
		local function okCli(args: { string }, needle: string?)
			assert(runCli(cli, df { nm }, args, "cli") == 0)
			if needle ~= nil then
				has(join(ls), needle)
			end
		end
		okCli({ "--list" }, "alpha")
		okCli({}, "gate: PASSED")
		okCli({ "--only", "alpha" }, "NARROWED")
		okCli({ "--name", "door" }, 'name "door"')
		okCli { "--explain", "alpha" }
		okCli { "--only", "alpha", "--rerun" }
		if not WIN then
			for _, e in { { s = "KILL", c = 137 }, { s = "TERM", c = 143 } } do
				local kl, kc = talk()
				local ks = "kill -" .. e.s .. ' "$PPID"; sleep 1; exit 7'
				local kd: Gate.Draft =
					{ id = "killed-watchdog", producers = { sh("slow", ks, { deadlineSeconds = 3 }) } }
				eq(runCli(kc, kd, {}, "killed-watchdog"), 1)
				local out = join(kl)
				has(out, "gate: FAILED")
				has(out, tostring(e.c))
				assert(string.find(out, "releasable)", 1, true) == nil)
			end
		end
		local s1, sq =
			fx("cli-silent-a", 'h:case("opens", function() end)'), rawFx("cli-silent-b", "return function() end")
		local sb = df { s1, sq }
		sb.producers[2].silent = { sq }
		assert(runCli(cli, sb, {}, "cli-silent") == 0 and runCli(cli, sb, { "--file", s1 }, "cli-silent") == 0)
		local c1 = fx("cli-census-a", 'h:case("opens", function() end) h:case("closes", function() end)')
		local c2 = fx("cli-census-b", 'h:case("lone", function() end)')
		local function census(miss: string?): Gate.Draft
			local b, ids = df { c1, c2 }, { c1 .. "::opens", c1 .. "::closes", c2 .. "::lone" }
			if miss ~= nil then
				table.insert(ids, miss)
			end
			b.producers[2].cases = ids
			return b
		end
		local cl, cc = talk()
		for _, a in
			{
				{},
				{ "--file", c1 },
				{ "--file", c2 },
				{ "--name", "lone" },
				{ "--only", "specs", "--case", c2 .. "::lone" },
			}
		do
			eq(runCli(cc, census(), a, "cli-census"), 0)
		end
		local loose = census()
		loose.producers[2].cases = { "opens", "closes", "lone" }
		eq(runCli(cc, census(c2 .. "::absent"), { "--file", c1 }, "cli-census"), 0)
		eq(runCli(cc, census(c1 .. "::absent"), { "--file", c1 }, "cli-census"), 1)
		has(join(cl), "missing case(s)")
		eq(runCli(cc, census(c2 .. "::absent"), {}, "cli-census"), 1)
		eq(runCli(cc, loose, { "--file", c1 }, "cli-census"), 0)
		local fn = fx("cli-file", 'h:case("opens the door", function() end)')
		local fo = fx("cli-other", 'h:case("lone", function() end)')
		local fl, fc = talk()
		eq(runCli(fc, df { fn, fo }, { "--file", fn }, "cli-file"), 0)
		has(join(fl), "NARROWED")
		eq(runCli(fc, df { fn }, { "--file", "nowhere.verify.luau" }, "cli-file"), 2)
		has(join(fl), "no spec file named nowhere.verify.luau")
		eq(runCli(fc, df { fn }, { "--name", "garage" }, "cli-file"), 1)
		has(join(fl), "gate: FAILED")
		for _, a in { { "--bogus" }, { "--tier" }, { "--name", "" } } do
			eq(runCli(fc, df { fn }, a, "cli-file"), 2)
		end
		has(join(fl), "usage:")
		local fail = df { fn }
		table.insert(fail.producers, sh("broken", "exit 3"))
		assert(runCli(fc, df { fn }, { "--rerun" }, "cli-none") == 1)
		assert(runCli(fc, df { fn }, { "--explain", "alpha" }, "cli-none") == 1)
		eq(runCli(fc, fail, {}, "cli-file"), 1)
	end)
end)

return nil
