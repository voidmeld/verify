--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"
local Benchmark = require "../../src/benchmark"
local Verify = require "../../src/core"
local Gate = require "../../src/gate"
local Lute = require "../../src/lute"
local Files = require "../../src/lute/files"
local GateRuntime = require "../../src/lute/gate"
local LuteRuntime = require "../../src/lute/runtime"
local Brief = require "../brief"
local Test = require "../harness"
local virtualTime = require "../virtual-time"

export type Behavior = { seconds: number?, outcome: ((Gate.Job) -> Gate.JobOutcome)?, raises: string? }
export type Fake = {
	executor: Gate.Executor,
	started: { string },
	deadlines: { [string]: number },
	peak: number,
	jobs: { Gate.Job },
	overlapped: { [string]: boolean },
}
export type Extra = {
	after: { string }?,
	tier: string?,
	deadlineSeconds: number?,
	exclusive: boolean?,
	argv: { string }?,
	exit: { [number]: Gate.ExitClass }?,
	report: Gate.ReportExpectation?,
	env: { [string]: string }?,
	cwd: string?,
	why: string?,
}
export type Go = {
	selection: Gate.Selection?,
	reuse: { [string]: Gate.Reuse }?,
	capabilities: { string }?,
	build: Verify.EvidenceBuild?,
}
export type Declared = {
	cases: { string }?,
	isolate: boolean?,
	workers: number?,
	command: { string }?,
	sourceDeadlineSeconds: number?,
	deadlineSeconds: number?,
	tier: string?,
	silent: { string }?,
	exclusive: boolean?,
}

local DEFER_75: { [number]: Gate.ExitClass } = { [75] = "deferred" }
local LENIENT: { [number]: Gate.ExitClass } = { [0] = "passed", [2] = "passed" }
local CMD: { [string]: string } = {
	["echo fine"] = "echo fine",
	["echo ok"] = "echo ok",
	["echo never"] = "echo never",
	["true"] = "exit 0",
	["false"] = "exit 1",
	["exit 3"] = "exit 3",
	["sleep 1"] = "ping -n 2 127.0.0.1 >nul",
	["sleep 600"] = "ping -n 601 127.0.0.1 >nul",
	["sleep 600; echo late"] = "ping -n 601 127.0.0.1 >nul&echo late",
	["echo to-out; echo to-err >&2; exit 4"] = "echo to-out&(echo to-err)1>&2&exit 4",
	['printf "not json" > "$1"'] = "exit 2",
	['test "$GATE_PROBE" = yes'] = "if %GATE_PROBE%==yes (exit 0) else (exit 1)",
	['test "$GATE_PROBE" = yes && test -n "$HOME" && test "$(basename "$(pwd)")" = cwd'] = "if %GATE_PROBE%==yes (if defined SystemRoot (cd | findstr /e cwd) else (exit 1)) else (exit 1)",
}

local M = { WIN = system.win32, NL = if system.win32 then "\r\n" else "\n", DEFER_75 = DEFER_75, LENIENT = LENIENT }
function M.eq(a: unknown, b: unknown)
	Test.expect(a):toEqual(b)
end
function M.has(a: unknown, b: string)
	Test.expect(a):toContain(b)
end
function M.ex(c: number, out: string?, err: string?, to: boolean?, log: string?, rpt: unknown?): Gate.JobOutcome
	return {
		started = true,
		exitcode = c,
		timedOut = to == true,
		stdout = out or "",
		stderr = err or "",
		logReference = log,
		report = rpt,
	}
end
function M.rpt(cases: { { name: string, pass: boolean } }, src: string?): Verify.Report
	local clk = 0
	local h = Verify.createHarness {
		now = function()
			clk += 0.001
			return clk
		end,
		source = src,
		prefixIds = false,
	}
	for _, e in cases do
		h:case(e.name, function(ctx)
			ctx:expect(e.pass):toBe(true)
		end)
	end
	return h:run { executor = "child" }
end
function M.passRpt(name: string, src: string?): Verify.Report
	return M.rpt({ { name = name, pass = true } }, src)
end
function M.src(names: { string }, sel: Verify.Selection?, src: string?): Verify.Report
	local clk = 0
	local h = Verify.createHarness {
		now = function()
			clk += 0.001
			return clk
		end,
		prefixIds = false,
	}
	for _, n in names do
		h:case(n, { id = n, run = function() end })
	end
	local r = h:run { executor = "child", selection = sel }
	for _, res in r.results do
		res.source = src or "a.verify.luau"
	end
	return r
end
function M.modRpt(srcs: { string }): Verify.Report
	local cs: { { name: string, pass: boolean } } = {}
	for _, s in srcs do
		table.insert(cs, { name = s, pass = true })
	end
	local r = M.rpt(cs)
	for i, s in srcs do
		r.results[i].source = s
	end
	return r
end
function M.env(j: Gate.Job, r: Verify.Report): unknown
	return { runId = j.runId, report = r }
end
function M.fk(behaviors: { [string]: Behavior }?): Fake
	local map: { [string]: Behavior }, clk, act = behaviors or {}, 0, 0
	local f: Fake = {
		started = {},
		deadlines = {},
		peak = 0,
		jobs = {},
		overlapped = {},
		executor = {
			now = function()
				return clk
			end,
			wait = function(s: number)
				clk += s
			end,
			start = function(_: Gate.Job): Gate.Task
				error "init"
			end,
		},
	}
	f.executor.start = function(j: Gate.Job): Gate.Task
		table.insert(f.started, j.id)
		table.insert(f.jobs, j)
		f.deadlines[j.id] = j.deadlineSeconds
		local b: Behavior = map[j.id] or {}
		if b.raises ~= nil then
			error(b.raises, 0)
		end
		act += 1
		if act > 1 then
			f.overlapped[j.id] = true
		end
		f.peak = math.max(f.peak, act)
		local fin = clk + (b.seconds or 0.05)
		return {
			poll = function(): Gate.JobOutcome?
				if clk < fin then
					return nil
				end
				act -= 1
				return if b.outcome ~= nil then b.outcome(j) else M.ex(0)
			end,
		}
	end
	return f
end
function M.on(id: string, fn: (Gate.Job) -> Gate.JobOutcome): Fake
	return M.fk { [id] = { outcome = fn } }
end
function M.ef(id: string, code: number, out: string?, err: string?): Fake
	return M.on(id, function()
		return M.ex(code, out, err)
	end)
end
function M.ans(r: Verify.Report, onJob: ((Gate.Job) -> ())?, id: string?): Fake
	return M.on(id or "specs", function(j)
		if onJob ~= nil then
			onJob(j)
		end
		return M.ex(0, "", "", false, nil, r)
	end)
end
function M.cmd(id: string, extra: Extra?): Gate.ProducerDraft
	local m: Extra = extra or {}
	return {
		id = id,
		kind = "command",
		argv = m.argv or { "tool", id },
		after = m.after,
		tier = m.tier,
		deadlineSeconds = m.deadlineSeconds,
		exclusive = m.exclusive,
		exit = m.exit,
		report = m.report,
		env = m.env,
		cwd = m.cwd,
		why = m.why,
	}
end
function M.sh(id: string, script: string, extra: Extra?): Gate.ProducerDraft
	local m: Extra = if extra ~= nil then table.clone(extra) else {}
	m.argv = if M.WIN then { "cmd", "/c", assert(CMD[script], script) } else { "/bin/sh", "-c", script, "sh" }
	return M.cmd(id, m)
end
function M.specs(worker: string, locators: { string }, extra: Declared?): Gate.ProducerDraft
	local m: Declared = extra or {}
	return {
		id = "specs",
		kind = "tests",
		worker = worker,
		locators = locators,
		deadlineSeconds = m.deadlineSeconds,
		isolate = m.isolate,
		workers = m.workers,
		sourceDeadlineSeconds = m.sourceDeadlineSeconds,
		tier = m.tier,
		cases = m.cases,
		command = m.command,
		silent = m.silent,
		exclusive = m.exclusive,
	}
end
function M.def(ps: { Gate.ProducerDraft }, pol: Gate.PolicyDraft?, id: string?): Gate.Definition
	return Gate.define { id = id or "g", producers = ps, policy = pol }
end
function M.go(g: Gate.Definition, f: Fake?, opts: Go?): Gate.Outcome
	local m: Go = opts or {}
	return Gate.run(g, (f or M.fk()).executor, {
		runId = "run-1",
		capabilities = m.capabilities or { "process" },
		pollSeconds = 0.1,
		selection = m.selection,
		reuse = m.reuse,
		build = m.build,
	})
end
function M.rec(o: Gate.Outcome, id: string): Gate.Record
	for _, r in o.producers do
		if r.id == id then
			return r
		end
	end
	error("no record for " .. id)
end
function M.st(o: Gate.Outcome, id: string): string
	return M.rec(o, id).status
end
function M.dt(o: Gate.Outcome, id: string): string?
	return M.rec(o, id).detail
end
function M.tg(extra: Declared?): Gate.Definition
	local m: Declared = if extra ~= nil then table.clone(extra) else {}
	m.tier = "fast"
	return M.def {
		M.specs("worker.luau", { "a.verify.luau" }, m),
		M.cmd("slow-check", { tier = "slow" }),
		M.cmd "untiered",
	}
end
function M.bMem(name: string, ln: { now: number }, step: number, budget: number, warmup: number?): Benchmark.Spec
	return {
		name = name,
		unit = "milliseconds",
		warmup = warmup or 0,
		samples = 3,
		workload = function()
			ln.now += step / 1000
		end,
		budget = { p95 = budget },
		environment = { observed = "lab" },
		clock = function()
			return ln.now
		end,
	}
end
function M.bCol(ln: { now: number }, slowStep: number, slowBudget: number?): Benchmark.Collection
	return {
		name = "group",
		yardstick = {
			run = function()
				ln.now += 0.001
			end,
			samples = 2,
			maxSpread = 1,
			maxDrift = 1,
		},
		benchmarks = { M.bMem("quick", ln, 1, 5), M.bMem("lazy", ln, slowStep, slowBudget or 5) },
	}
end
function M.bm(id: string, spec: Benchmark.Spec?, col: Benchmark.Collection?, after: { string }?): Gate.ProducerDraft
	return { id = id, kind = "benchmark", benchmark = spec, collection = col, after = after }
end
function M.bad(ps: { Gate.ProducerDraft }, needle: string, pol: Gate.PolicyDraft?)
	Brief.throws(needle, Gate.define, { id = "g", producers = ps, policy = pol })
end
function M.goBad(g: Gate.Definition, opts: Go, needle: string, f: Fake?)
	Brief.throws(needle, M.go, g, f, opts)
end
function M.cp(src: string): { string }
	return if M.WIN
		then { tostring(process.execPath()), "run", "tests/programs/copy.luau", src, "{report}" }
		else { "/bin/cp", src, "{report}" }
end
function M.luteHost(root: string)
	local function rawFx(name: string, source: string): string
		Files.ensureDirectory(root .. "/modules")
		local path = `{root}/modules/{name}.verify.luau`
		fs.writeStringToFile(path, source)
		return path
	end
	local function fx(name: string, body: string): string
		return rawFx(name, "return function(h) " .. body .. " end")
	end
	local function goodFx(name: string): string
		return fx(name, 'h:case("fine", function(c) c:expect(1):toBe(1) end)')
	end
	local function lSpecs(locs: { string }, extra: Declared?): Gate.ProducerDraft
		local m: Declared = if extra ~= nil then table.clone(extra) else {}
		m.deadlineSeconds = m.deadlineSeconds or 600
		return M.specs("examples/worker.luau", locs, m)
	end
	local function runG(g: Gate.Definition, id: string, sel: Gate.Selection?, dir: string?): Gate.Outcome
		return Lute.gate.run(g, { directory = dir or root, runId = id, selection = sel })
	end
	local function runIn(id: string, ps: { Gate.ProducerDraft }, pol: Gate.PolicyDraft?, rid: string?): Gate.Outcome
		return runG(M.def(ps, pol, id), rid or id)
	end
	local function virtRt(run: ({ string }, LuteRuntime.RunOptions?) -> LuteRuntime.ProcessResult): LuteRuntime.Runtime
		local rt = table.clone(LuteRuntime)
		rt.bounded, rt.time, rt.process = { mechanism = "job" }, virtualTime(), table.clone(LuteRuntime.process)
		rt.process.run = run
		return rt
	end
	local function runRt(
		rt: LuteRuntime.Runtime,
		id: string,
		ps: { Gate.ProducerDraft },
		pol: Gate.PolicyDraft?,
		lim: number?
	): Gate.Outcome
		return GateRuntime.create(rt).run(M.def(ps, pol, id), { directory = root, runId = id, processLimit = lim })
	end
	local function cutting(hung: string): (LuteRuntime.Runtime, { [string]: string })
		local rt = table.clone(LuteRuntime)
		rt.process = table.clone(rt.process)
		local run, lims: { [string]: string } = rt.process.run, {}
		rt.process.run = function(argv: { string }, opts: LuteRuntime.RunOptions?): LuteRuntime.ProcessResult
			local w = assert(table.find(argv, "examples/worker.luau"))
			local loc = Lute.decodeBatch(fs.readFileToString(argv[w + 1])).units[1].locator
			local mk = table.find(argv, "verify-bounded") or assert(table.find(argv, "watch"))
			lims[loc] = argv[mk + 1]
			local cmd = table.clone(argv)
			if loc == hung then
				cmd[mk + 1] = "1"
			end
			return run(cmd, opts)
		end
		return rt, lims
	end
	local function talk(): ({ string }, GateRuntime.Gate)
		local ls: { string }, rt = {}, table.clone(LuteRuntime)
		rt.stdio = {
			print = function(l: string)
				table.insert(ls, l)
			end,
		}
		return ls, GateRuntime.create(rt)
	end
	local function cli(c: GateRuntime.Gate, d: Gate.Draft, args: { string }, dir: string): number
		return c.cli(d, args, { options = { directory = root .. "/" .. dir } })
	end
	return {
		rawFx = rawFx,
		fx = fx,
		goodFx = goodFx,
		specs = lSpecs,
		runG = runG,
		runIn = runIn,
		virtRt = virtRt,
		runRt = runRt,
		cutting = cutting,
		talk = talk,
		cli = cli,
	}
end

return M
