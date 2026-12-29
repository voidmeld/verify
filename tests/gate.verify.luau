--!strict

local Test = require "./harness"
local Brief = require "./brief"
local F = require "./lib/gate-fixture"
local Verify = require "../src/core"
local Gate = require "../src/gate"
local describe, it, constant, throws = Test.describe, Test.it, Brief.constant, Brief.throws
local c, def, go, rec, st, dt = F.cmd, F.def, F.go, F.rec, F.st, F.dt
local ex, rpt, env, fk, on, ef, ans = F.ex, F.rpt, F.env, F.fk, F.on, F.ef, F.ans
local src, tg, bad, goBad, eq, has = F.src, F.tg, F.bad, F.goBad, F.eq, F.has

describe("gate definition", function()
	for _, boundary in { "report duration", "plan deadline", "gate deadline" } do
		it("rejects nonfinite " .. boundary, function()
			local Plan = require "../src/core/plan"
			for _, v in { math.nan, math.huge, -math.huge } do
				if boundary == "report duration" then
					local r = rpt {}
					r.durationMicros = v
					throws("durationMicros", Verify.decode, r)
				elseif boundary == "plan deadline" then
					local p: Verify.PlanDraft =
						{ id = "p", units = { { id = "a", locator = "a" } }, policy = { deadlineSeconds = v } }
					throws("deadlineSeconds", Plan.validate, p)
				else
					bad({ c "a" }, "deadlineSeconds", { deadlineSeconds = v })
				end
			end
		end)
	end
	it("rejects duplicate ids, unknown or cyclic dependencies and malformed producers", function()
		bad({ c "a", c "a" }, "duplicate producer id")
		bad({ c("a", { after = { "ghost" } }) }, "unknown producer")
		bad({ c("a", { after = { "b" } }), c("b", { after = { "a" } }) }, "cycle")
		bad({ { id = "t", kind = "tests", worker = "w", locators = {} } }, "lists no test module")
		bad({ { id = "n", kind = "native", argv = { "x" } } }, "must name the host capability")
		bad({ { id = "c", kind = "command" } }, "needs a command")
		bad({ c "bad id" }, "must start with a letter")
		bad({ c "a" }, "unknown producer", { deferrals = { ghost = "later" } })
		bad({ c "a" }, "needs a reason", { deferrals = { a = " " } })
		bad({ { id = "t", kind = "tests", worker = "w", locators = { "l" }, cwd = "dir" } }, "takes only worker")
		bad({ c("a", { argv = { "x" }, env = { [""] = "v" } }) }, "env must map")
	end)
	it("accepts env, cwd, repeated argv, hands them to executor and binds digest", function()
		local g = def { c("a", { argv = { "x", "y", "y" }, env = { K = "v" }, cwd = "dir" }) }
		local p, f = g.producers[1], fk()
		eq({ p.env, p.cwd, p.argv }, { { K = "v" }, "dir", { "x", "y", "y" } })
		go(g, f)
		assert(f.jobs[1].cwd == "dir" and f.jobs[1].env.K == "v")
		local g1, g2, g3 = def { c "a" }, def { c "a" }, def { c("a", { argv = { "other" } }) }
		assert(g1.digest == g2.digest and g1.digest ~= g3.digest)
	end)
end)

describe("ordering and concurrency", function()
	it("starts a producer only after what it runs after has passed", function()
		local g = def({ c("c", { after = { "b" } }), c("b", { after = { "a" } }), c "a" }, { concurrency = 3 })
		local f = fk()
		local o = go(g, f)
		eq({ f.started, f.peak, o.acceptance.verdict }, { { "a", "b", "c" }, 1, "release" })
	end)
	it("never exceeds the concurrency bound and uses it when allowed", function()
		local ps: { Gate.ProducerDraft } = {}
		for i = 1, 6 do
			table.insert(ps, c("p" .. i))
		end
		for _, b in { 2, 4 } do
			local f = fk()
			go(def(ps, { concurrency = b }), f)
			eq(f.peak, b)
		end
		local s = fk()
		go(def(ps), s)
		eq({ s.peak, s.started }, { 1, { "p1", "p2", "p3", "p4", "p5", "p6" } })
	end)
	it("runs an exclusive producer alone", function()
		local g = def({ c "a", c("solo", { exclusive = true }), c "b", c "c" }, { concurrency = 4 })
		local f = fk { solo = { seconds = 1 } }
		go(g, f)
		assert(not f.overlapped.solo and f.started[1] == "a" and table.find(f.started, "solo") ~= nil)
	end)
	it("blocks dependents of failures and stops dispatching under fail-fast", function()
		local d = go(def { c "a", c("b", { after = { "a" } }), c "c" }, ef("a", 1, "", "boom"))
		assert(st(d, "a") == "failed" and st(d, "b") == "blocked" and rec(d, "b").blockedBy == "a")
		assert(st(d, "c") == "passed" and d.acceptance.verdict == "failed")
		local ff = ef("a", 2)
		local o = go(def({ c "a", c "b", c "c" }, { failFast = true }), ff)
		eq({ ff.started, st(o, "b"), st(o, "c"), o.acceptance.verdict }, { { "a" }, "not_run", "not_run", "failed" })
	end)
end)

describe("deadlines", function()
	it("clamps a command to the remaining whole-run time and times out what cannot start", function()
		local g = def({ c("a", { deadlineSeconds = 100 }), c "b", c "c" }, { deadlineSeconds = 5 })
		local f = fk { a = { seconds = 6 }, b = { seconds = 1 } }
		local o = go(g, f)
		assert(f.deadlines.a <= 5 and o.acceptance.verdict == "failed")
		eq({ f.started, st(o, "b"), st(o, "c") }, { { "a" }, "timed_out", "timed_out" })
		has(dt(o, "c"), "run deadline")
	end)
	it("reports an enforced command timeout as timed out with its log", function()
		local f = on("slow", function()
			return ex(-1, "partial output", "", true, "logs/slow.log")
		end)
		local o = go(def { c("slow", { deadlineSeconds = 2 }) }, f)
		local r = rec(o, "slow")
		assert(r.status == "timed_out" and r.timedOut and o.execution.report.timedOut == 1)
		assert(not o.acceptance.releasable and r.log ~= nil and r.log.reference == "logs/slow.log")
		has(r.detail, "partial output")
	end)
end)

describe("exit codes and run-bound reports", function()
	it("handles nonzero exits, lenient exit classes and start failures", function()
		local o = go(def { c "build" }, ef("build", 3, "out", "err text"))
		local b = rec(o, "build")
		assert(b.status == "failed" and b.exitcode == 3 and o.acceptance.verdict == "failed")
		assert(b.log ~= nil and b.log.stderr == "err text")
		has(b.detail, "exited 3")
		local l = go(def { c("lenient", { exit = F.LENIENT }) }, ef("lenient", 2))
		assert(st(l, "lenient") == "passed" and l.acceptance.verdict == "release")
		local gh = go(def { c "ghost" }, fk { ghost = { raises = "no such tool" } })
		assert(st(gh, "ghost") == "failed")
		has(dt(gh, "ghost"), "could not start")
	end)
	it("adopts a valid current-run report and accounts its cases", function()
		local f = on("probe", function(j)
			local r = rpt { { name = "one", pass = true }, { name = "two", pass = true } }
			return ex(0, "", "", false, nil, env(j, r))
		end)
		local o = go(def { c("probe", { report = { cases = { "one", "two" } } }) }, f)
		local r = rec(o, "probe")
		assert(r.status == "passed" and r.reportAccounted and o.execution.report.total == 3)
		assert(o.acceptance.verdict == "release")
		local ids = table.clone(r.caseIds)
		table.sort(ids)
		eq(ids, { "probe", "probe:one", "probe:two" })
	end)
	it("fails missing, stale, malformed, incomplete and exit-disagreeing reports", function()
		local pass = F.passRpt "one"
		local function chk(r: unknown?, rid: string?, cs: { string }?, code: number?, why: string)
			local f = on("probe", function(j)
				local p = if r == nil then nil else { runId = rid or j.runId, report = r }
				return ex(code or 0, "", "", false, nil, p)
			end)
			local o = go(def { c("probe", { report = { cases = cs } }) }, f)
			local pr = rec(o, "probe")
			assert(pr.status == "failed" and o.acceptance.verdict == "failed" and not o.acceptance.releasable)
			has(pr.detail, why)
			if code == 1 then
				assert(pr.reportAccounted and o.execution.report.total == 2)
			end
		end
		chk(nil, nil, nil, nil, "without the expected report")
		chk(pass, "an-earlier-run", nil, nil, "not the current run")
		chk("x", nil, nil, nil, "invalid")
		chk(pass, nil, { "one", "missing" }, nil, "absent from the report")
		chk(rpt { { name = "one", pass = false } }, nil, nil, nil, "did not pass")
		chk(pass, nil, nil, 1, "exited 1")
	end)
end)

describe("test modules", function()
	local function gateOf(silent: { string }?): Gate.Definition
		return def { F.specs("worker.luau", { "a.verify.luau", "b.verify.luau" }, { silent = silent }) }
	end
	local function mf(srcs: { string }): F.Fake
		return ans(F.modRpt(srcs))
	end
	it("passes covered modules, fails silent or missing reports and exposes module cases", function()
		local full = go(gateOf(), mf { "a.verify.luau", "b.verify.luau" })
		local tc = Gate.testCases(full)
		assert(st(full, "specs") == "passed" and rec(full, "specs").reportAccounted and tc.total == 2)
		assert(full.acceptance.verdict == "release" and full.execution.report.total == 3 and tc.passed == 2)
		local partial, empty = go(gateOf(), mf { "a.verify.luau" }), go(gateOf())
		assert(st(partial, "specs") == "failed" and st(empty, "specs") == "failed")
		has(dt(partial, "specs"), "b.verify.luau")
		has(dt(empty, "specs"), "without the expected report")
		local only = mf { "a.verify.luau" }
		local und = go(gateOf {}, only)
		assert(st(go(gateOf { "b.verify.luau" }, only), "specs") == "passed" and st(und, "specs") == "failed")
		has(dt(und, "specs"), "b.verify.luau")
		eq((pcall(gateOf, { "c.verify.luau" })), false)
	end)
end)

describe("hosts and deferral", function()
	local nat: { Gate.ProducerDraft } = {
		c "portable",
		{ id = "studio", kind = "native", argv = { "run-native" }, requires = { "native-studio" } },
	}
	it("requires host capabilities and defers only when policy permits", function()
		local miss = go(def(nat))
		assert(st(miss, "studio") == "unsupported" and miss.acceptance.verdict == "failed")
		assert(not miss.acceptance.releasable and miss.execution.report.unsupported == 1)
		local pres = go(def(nat), nil, { capabilities = { "native-studio" } })
		assert(st(pres, "studio") == "passed" and pres.acceptance.verdict == "release")
		local df = go(def(nat, { deferrals = { studio = "needs an interactive session" } }))
		local r = rec(df, "studio")
		assert(r.status == "deferred" and r.deferral == "needs an interactive session" and not df.acceptance.releasable)
		assert(df.acceptance.verdict == "deferred" and df.execution.report.unsupported == 1)
		eq(df.acceptance.deferred, { "studio" })
		local unp = go(def { c("probe", { exit = F.DEFER_75 }) }, ef("probe", 75))
		assert(st(unp, "probe") == "failed")
		has(dt(unp, "probe"), "permits none")
		local perm = def({ c("probe", { exit = F.DEFER_75 }) }, { deferrals = { probe = "tool unavailable here" } })
		local ed = go(perm, ef("probe", 75))
		assert(st(ed, "probe") == "deferred" and ed.acceptance.verdict == "deferred")
		eq(ed.execution.report.skipped, 1)
	end)
end)

describe("selected and complete coverage", function()
	local g = def {
		c("lint", { tier = "fast" }),
		c("build", { tier = "slow" }),
		c("test", { tier = "slow", after = { "build" } }),
	}
	it("distinguishes complete, selected, dependency-pulled, failed and empty gates", function()
		local full = go(g)
		assert(full.acceptance.verdict == "release" and full.acceptance.complete and full.acceptance.releasable)
		eq(#full.producers, 3)
		local f = fk()
		local p = go(g, f, { selection = { ids = { "lint" } } })
		eq({ f.started, p.acceptance.notSelected }, { { "lint" }, { "build", "test" } })
		assert(p.acceptance.verdict == "selected" and not p.acceptance.releasable and not p.acceptance.complete)
		assert(st(p, "build") == "not_selected" and not p.execution.provenance.complete)
		local df = fk()
		local pul = go(g, df, { selection = { ids = { "test" } } })
		eq(df.started, { "build", "test" })
		assert(rec(pul, "build").pulledByDependency and not rec(pul, "test").pulledByDependency)
		local tier = go(g, nil, { selection = { tiers = { "slow" } } })
		eq({ tier.acceptance.passed, tier.acceptance.verdict }, { { "build", "test" }, "selected" })
		eq(go(g, nil, { selection = { ids = { "lint", "build", "test" } } }).acceptance.verdict, "release")
		eq(go(g, ef("lint", 1), { selection = { ids = { "lint" } } }).acceptance.verdict, "failed")
		local emp = go(def({}, nil, "empty"))
		eq(emp.acceptance.verdict, "failed")
		has(emp.acceptance.reasons[1], "no-cases")
	end)
	it("fails an unknown, empty or non-matching selection", function()
		goBad(g, { selection = { ids = { "ghost" } } }, "unknown producer")
		goBad(g, { selection = { tiers = { "nowhere" } } }, "unknown tier")
		goBad(g, { selection = {} }, "must name at least one")
		goBad(g, { selection = { ids = { "lint" }, tiers = { "slow" } } }, "matches no producer")
	end)
end)

describe("evidence reuse", function()
	local g = def({ c("probe", { report = {} }), c "other" }, { reuse = { "probe" } })
	it("satisfies allowed reuse, rejects disallowed/invalid/unknown reuse and binds to build", function()
		local pass, f = F.passRpt "one", fk()
		local o = go(
			g,
			f,
			{ reuse = { probe = { report = pass, reference = "receipts/probe.json", validatedBy = "caller" } } }
		)
		local r = rec(o, "probe")
		assert(r.reused and r.reuseReference == "receipts/probe.json" and o.acceptance.verdict == "release")
		eq({ f.started, o.acceptance.reused }, { { "other" }, { "probe" } })
		has(o.execution.report.results[1].limitations[1], "not produced by this run")
		local re = { probe = { report = pass, reference = "r", validatedBy = "c" } }
		local ref = go(def { c("probe", { report = {} }) }, nil, { reuse = re })
		assert(st(ref, "probe") == "failed" and not rec(ref, "probe").reused)
		local inv = go(g, nil, { reuse = { probe = { report = "garbage", reference = "r", validatedBy = "c" } } })
		assert(st(inv, "probe") == "failed" and inv.acceptance.verdict == "failed")
		goBad(g, { reuse = { ghost = { report = {}, reference = "r", validatedBy = "c" } } }, "unknown producer")
		local b1: Verify.EvidenceBuild = { commit = "c1", tree = "t1", clean = true, digest = "d1" }
		local b2: Verify.EvidenceBuild = { commit = "c2", tree = "t2", clean = true, digest = "d2" }
		local function offer(b: Verify.EvidenceBuild?): Gate.Outcome
			local u = { probe = { report = pass, reference = "r", validatedBy = "c", build = b } }
			return go(g, nil, { build = b1, reuse = u })
		end
		local bnd = offer(b1)
		assert(rec(bnd, "probe").reused and st(offer(b2), "probe") == "failed" and bnd.build ~= nil)
		assert(bnd.build.digest == "d1" and bnd.execution.report.environment["verify.build.commit"] == "c1")
		has(dt(offer(nil), "probe"), "not bound to the build")
	end)
end)

describe("scope, census and explanation", function()
	it("passes worker command, tiers, cases, name and source filters to workers", function()
		local jobs: { Gate.Job } = {}
		local function keep(j: Gate.Job)
			table.insert(jobs, j)
		end
		go(tg { command = { "lune", "run" } }, ans(src { "one" }, keep))
		go(tg(), ans(src { "one" }, keep), { selection = { tiers = { "fast" }, cases = { "one" } } })
		go(tg(), ans(src { "one" }, keep))
		local fSrc = src({ "one", "two" }, { nameContains = "on", account = true })
		local flt = go(tg(), ans(fSrc, keep), { selection = { nameContains = "on", sources = { "a.verify.luau" } } })
		eq({ jobs[1].command, jobs[2].tiers, jobs[3].args }, { { "lune", "run" }, { "fast" }, {} })
		eq(jobs[2].args, { "--tier=fast", "--case=one" })
		eq(jobs[4].args, { "--name=on", "--source=a.verify.luau" })
		assert(flt.acceptance.verdict == "selected" and not flt.scope.complete and flt.scope.nameContains == "on")
		eq({ flt.scope.selected, flt.acceptance.notSelected }, { { "specs" }, { "slow-check", "untiered" } })
		has(flt.scope.label, 'name "on"')
		has(dt(flt, "slow-check"), "only tests producers")
	end)
	it("lists tier skips, states selection and explains outcomes", function()
		local o = go(tg(), ans(src { "one" }), { selection = { tiers = { "fast" } } })
		assert(o.acceptance.verdict == "selected" and not o.scope.complete)
		eq({ o.scope.tiers, o.scope.selected }, { { "fast" }, { "specs" } })
		eq({ o.acceptance.skippedByTier, o.acceptance.notSelected }, { { "slow-check" }, { "slow-check", "untiered" } })
		local fmt = Gate.format(o)
		has(dt(o, "slow-check"), "tier slow is not among the selected tier fast")
		has(dt(o, "untiered"), "declares no tier")
		has(fmt, "skipped by tier (1): slow-check")
		has(fmt, "scope: selected tier fast")
		has(Gate.explain(o, "slow-check"), "tier slow is not among")
		has(Gate.explain(o, "specs"), "selected by this run: selected tier fast")
		has(Gate.explain(o, "one"), "adopted by producer specs (passed)")
		eq(Gate.explain(o, "nothing"), nil)
		local cmp = go(tg(), ans(src { "one" }))
		assert(cmp.scope.complete and cmp.scope.label == "complete" and #cmp.acceptance.skippedByTier == 0)
		local oth = go(tg(), ans(src { "one" }), { selection = { ids = { "untiered" } } })
		has(Gate.explain(oth, "specs"), "not selected")
	end)
	it("fails non-matching or malformed name/source filters", function()
		local z = src({ "one" }, { nameContains = "zzz", account = true })
		local e = go(tg(), ans(z), { selection = { nameContains = "zzz" } })
		assert(e.acceptance.verdict == "failed")
		has(e.acceptance.reasons[1], "were not found")
		has(e.acceptance.reasons[1], "zzz")
		local m = src({ "one" }, { sources = { "missing.verify.luau" }, account = true })
		local s = go(tg(), ans(m), { selection = { sources = { "missing.verify.luau" } } })
		assert(s.acceptance.verdict == "failed")
		has(s.acceptance.reasons[1], "source missing.verify.luau")
		goBad(tg(), { selection = { nameContains = "" } }, "nonempty string", ans(src { "one" }))
		goBad(def { c "build" }, { selection = { nameContains = "x" } }, "needs a tests producer")
	end)
	it("counts deselected cases as such and never as passes or failures", function()
		local n = src({ "one", "two" }, { ids = { "one" }, account = true })
		local o = go(tg(), ans(n), { selection = { ids = { "specs" } } })
		assert(st(o, "specs") == "passed" and o.acceptance.verdict == "selected" and not o.scope.complete)
		eq({ n.skipped, src({ "one", "two" }, { ids = { "one" } }).total }, { 1, 1 })
		eq({ rec(o, "specs").deselected, o.acceptance.deselected }, { { "two" }, { "two" } })
		local h = Verify.createHarness { now = constant(0), prefixIds = false }
		h:skip("later", "needs a device")
		local sk = h:run { executor = "child" }
		sk.results[1].source = "a.verify.luau"
		local rf = go(tg(), ans(sk), { selection = { ids = { "specs" } } })
		eq({ st(rf, "specs"), rec(rf, "specs").deselected }, { "failed", {} })
	end)
	it("enforces declared census on tests and command reports and validates case selections", function()
		eq(st(go(tg { cases = { "one", "two" } }, ans(src { "one", "two" })), "specs"), "passed")
		local function badC(decl: { string }, got: { string }, why: string)
			local r = rec(go(tg { cases = decl }, ans(src(got))), "specs")
			assert(r.status == "failed")
			has(r.detail, why)
		end
		badC({ "one", "two" }, { "one" }, "missing case(s): two")
		badC({ "one" }, { "one", "stray" }, "unexpected case(s): stray")
		badC({ "one", "two" }, { "one", "stray" }, "missing case(s): two; unexpected case(s): stray")
		local n = src({ "one", "two" }, { ids = { "one" }, account = true })
		eq(st(go(tg { cases = { "one", "two" } }, ans(n)), "specs"), "passed")
		local function cg(exact: boolean): Gate.Definition
			return def { c("probe", { report = { cases = { "one" }, exact = exact } }) }
		end
		local pf = on("probe", function(j)
			local r = rpt { { name = "one", pass = true }, { name = "two", pass = true } }
			return ex(0, "", "", false, nil, env(j, r))
		end)
		local strict = go(cg(true), pf)
		assert(st(go(cg(false), pf), "probe") == "passed" and st(strict, "probe") == "failed")
		has(dt(strict, "probe"), "unexpected case(s): two")
		local gh = go(tg(), ans(src { "one" }), { selection = { ids = { "specs" }, cases = { "ghost" } } })
		assert(gh.acceptance.verdict == "failed")
		has(gh.acceptance.reasons[1], "ghost")
		local fnd = go(tg(), ans(n), { selection = { ids = { "specs" }, cases = { "one" } } })
		local own = go(tg { cases = { "one" } }, ans(src { "one" }), { selection = { cases = { "one" } } })
		eq({ fnd.acceptance.verdict, own.scope.selected }, { "selected", { "specs" } })
		goBad(tg(), { selection = { cases = { "one" } } }, "which no producer declares", ans(src { "one" }))
	end)
	it("lists producers with why, proposes reruns and rejects incoherent declarations", function()
		local l = c("lint", { argv = { "lint" }, tier = "fast", why = "catches style drift" })
		local g = def { l, c("test", { after = { "lint" } }) }
		local lst, o = Gate.list(g), go(g)
		has(lst, "catches style drift")
		has(lst, "after lint")
		has(Gate.explain(o, "lint"), "why it exists: catches style drift")
		eq(rec(o, "lint").why, "catches style drift")
		local brk = rpt { { name = "good", pass = true }, { name = "bad", pass = false } }
		for _, res in brk.results do
			res.source = "a.verify.luau"
		end
		local ag, wh = Gate.rerun(go(tg(), ans(brk))), Gate.rerun(go(tg(), ef("specs", 3)))
		eq({ ag ~= nil and ag.ids, ag ~= nil and ag.cases }, { { "specs" }, { "bad" } })
		eq(Gate.rerun(go(tg(), ans(src { "one" }))), nil)
		eq(
			{ wh ~= nil and wh.cases, wh ~= nil and wh.ids, tg({ workers = 2 }).producers[1].workers },
			{ nil, { "specs" }, 2 }
		)
		bad({ c("a", { argv = { "x" }, why = " " }) }, "non-empty explanation")
		bad({ { id = "c", kind = "command", argv = { "x" }, isolate = true } }, "only as a tests producer")
		bad({ { id = "c", kind = "command", argv = { "x" }, command = { "lune", "run" } } }, "only as a tests producer")
		bad({ c("c", { report = { exact = true } }) }, "needs report.cases")
		throws("at least one case", function()
			tg { cases = {} }
		end)
		throws("must name the program", function()
			tg { command = {} }
		end)
	end)
end)

describe("benchmark and collection producers", function()
	it("runs single benchmarks and collections, enforces budgets and fingerprints members", function()
		local ln = { now = 0 }
		local s = go(def { c "build", F.bm("speed", F.bMem("tick", ln, 2, 5, 1), nil, { "build" }) })
		local sr = s.execution.report.results[2]
		assert(
			st(s, "speed") == "passed" and sr.id == "speed" and sr.evidence ~= nil and #sr.evidence.measurements == 1
		)
		local sl = go(def { F.bm("speed", F.bMem("slow", ln, 100, 5)) })
		assert(st(sl, "speed") == "failed" and sl.acceptance.verdict == "failed")
		local co = go(def { F.bm("speed", nil, F.bCol(ln, 2)) })
		local cr = co.execution.report.results[1]
		assert(st(co, "speed") == "passed" and cr.id == "speed" and co.acceptance.verdict == "release")
		assert(cr.evidence ~= nil and #cr.evidence.measurements == 2)
		local cf = go(def { F.bm("speed", nil, F.bCol(ln, 50)) })
		assert(st(cf, "speed") == "failed" and cf.acceptance.verdict == "failed")
		local d1, d2 = def { F.bm("speed", nil, F.bCol(ln, 2)) }, def { F.bm("speed", nil, F.bCol(ln, 2, 6)) }
		local d3 = def { F.bm("speed", nil, F.bCol(ln, 2)) }
		assert(d1.digest == d3.digest and d1.digest ~= d2.digest)
	end)
	it("refuses malformed benchmark and collection producers", function()
		local ln = { now = 0 }
		local col, emp = F.bCol(ln, 2), F.bCol(ln, 2)
		emp.benchmarks = {}
		local need = "one benchmark specification or one benchmark collection"
		bad({ F.bm("speed", F.bMem("x", ln, 1, 5), col) }, need)
		bad({ F.bm "speed" }, need)
		bad({ F.bm("speed", nil, emp) }, "at least one benchmark")
		bad({ { id = "cmd", kind = "command", argv = { "x" }, collection = col } }, "command producer")
	end)
end)

return nil
