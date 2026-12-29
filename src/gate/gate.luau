--!strict

local Capability = require "../core/capability"
local Execution = require "../core/execution"
local ReportModel = require "../core/report"
local Shape = require "../core/shape"
local Types = require "../core/types"
local GateDefine = require "./gate-define"
local GateJob = require "./gate-job"
local GateSelect = require "./gate-select"
local GateTypes = require "./gate-types"
local GateVerdict = require "./gate-verdict"

type Producer = GateTypes.Producer
type ProducerRecord = GateTypes.ProducerRecord
type Gate = GateTypes.Gate
type Status = GateTypes.Status
type Report = Types.Report

local listed, toSet, must = GateSelect.listed, GateJob.toSet, GateJob.must

type Running = { id: string, handle: GateTypes.Task, startedAt: number }

local function makeRecord(
	p: Producer,
	st: Status,
	sel: boolean,
	detail: string?,
	micros: number,
	acc: boolean,
	cIds: { string },
	desel: { string }
): ProducerRecord
	return {
		id = p.id,
		kind = p.kind,
		tier = p.tier,
		why = p.why,
		status = st,
		selected = sel,
		pulledByDependency = false,
		timedOut = false,
		durationMicros = micros,
		detail = detail,
		reportAccounted = acc,
		caseIds = cIds,
		deselected = desel,
		reused = false,
	}
end

local function makeOutcome(started: boolean, exitcode: number, detail: string?, report: unknown?): GateTypes.JobOutcome
	return {
		started = started,
		exitcode = exitcode,
		timedOut = false,
		stdout = "",
		stderr = "",
		detail = detail,
		report = report,
	}
end

local function schedule(
	gate: Gate,
	byId: { [string]: Producer },
	exec: GateTypes.Executor,
	opts: GateTypes.RunOptions,
	ctx: GateJob.Context,
	units: { Types.PlanUnit },
	records: { [string]: ProducerRecord }
): { Report }
	local pol, pollSec = gate.policy, opts.pollSeconds or 0.01
	local order: { string }, waiting: { [string]: boolean }, inBatch: { [string]: boolean } = {}, {}, {}
	for _, u in units do
		table.insert(order, u.id)
		waiting[u.id], inBatch[u.id] = true, true
	end
	local waitN, startedAt, stopKind: string?, stopReason = #order, exec.now(), nil, ""
	local reports: { [string]: Report }, finished: { [string]: Status }, running: { Running } = {}, {}, {}

	local function record(
		p: Producer,
		built: GateJob.Built,
		began: number,
		out: GateTypes.JobOutcome?,
		reuse: GateTypes.Reuse?
	)
		reports[p.id], finished[p.id] = built.report, built.status
		local rec = makeRecord(
			p,
			built.status,
			true,
			built.detail,
			Shape.micros(exec.now() - began),
			built.accounted,
			built.caseIds,
			built.deselected
		)
		if out ~= nil then
			rec.exitcode, rec.timedOut = if out.started then out.exitcode else nil, out.timedOut
			if out.stdout ~= "" or out.stderr ~= "" or out.logReference ~= nil then
				local so, cutO = GateJob.bounded(out.stdout, ctx.logBytes)
				local se, cutE = GateJob.bounded(out.stderr, ctx.logBytes)
				rec.log = {
					stdout = so,
					stderr = se,
					bytes = #out.stdout + #out.stderr,
					truncated = cutO or cutE,
					reference = out.logReference,
				}
			end
		end
		rec.reused = reuse ~= nil and built.status ~= "failed"
		rec.reuseReference = if reuse ~= nil then reuse.reference else nil
		rec.deferral = built.deferral
		records[p.id] = rec
		if opts.observe ~= nil then
			pcall(opts.observe, rec)
		end
		if
			pol.failFast
			and stopKind == nil
			and built.status ~= "passed"
			and built.status ~= "deferred"
			and built.status ~= "blocked"
		then
			stopKind, stopReason = "fail-fast", "fail-fast stopped the run after " .. p.id
		end
	end

	local function readiness(p: Producer): ("ready" | "waiting" | "blocked", string?, string?)
		local pending = false
		for _, dep in p.after do
			if not inBatch[dep] then
				return "blocked", dep, "not run"
			end
			local st = finished[dep]
			if st == nil then
				pending = true
			elseif st ~= "passed" then
				return "blocked", dep, st
			end
		end
		return if pending then "waiting" else "ready", nil, nil
	end

	local function launch(p: Producer, rem: number?)
		local began = exec.now()
		local reuse = if opts.reuse ~= nil then opts.reuse[p.id] else nil
		if reuse ~= nil then
			local refused = if table.find(pol.reuse, p.id) == nil
				then "evidence reuse is not permitted by the gate policy"
				elseif
					opts.build ~= nil and (reuse.build == nil or reuse.build.digest ~= opts.build.digest)
				then "the reused receipt is not bound to the build under test"
				else nil
			if refused ~= nil then
				record(p, GateJob.refusedReuse(p, ctx, refused), began, nil, nil)
				return
			end
			record(p, GateJob.conclude(p, ctx, makeOutcome(true, 0, nil, reuse.report), reuse), began, nil, reuse)
			return
		end
		if p.kind == "benchmark" then
			record(p, GateJob.benchmark(p, ctx, rem), began, nil, nil)
			return
		end
		local sel = opts.selection
		local tiers, cases =
			listed(if sel ~= nil then sel.tiers else nil), listed(if sel ~= nil then sel.cases else nil)
		local args = table.clone(p.args)
		if #tiers > 0 then
			table.insert(args, "--tier=" .. table.concat(tiers, ","))
		end
		for _, c in cases do
			table.insert(args, "--case=" .. c)
		end
		if p.kind == "tests" and sel ~= nil then
			if sel.nameContains ~= nil then
				table.insert(args, "--name=" .. sel.nameContains)
			end
			for _, src in listed(sel.sources) do
				table.insert(args, "--source=" .. src)
			end
		end
		local job: GateTypes.Job = {
			id = p.id,
			kind = p.kind,
			argv = p.argv,
			env = p.env,
			cwd = p.cwd,
			worker = p.worker,
			command = p.command,
			locators = p.locators,
			args = args,
			isolate = p.isolate,
			workers = p.workers,
			sourceDeadlineSeconds = p.sourceDeadlineSeconds,
			tiers = tiers,
			cases = cases,
			runId = opts.runId,
			expectsReport = p.kind == "tests" or p.report ~= nil,
			deadlineSeconds = if rem ~= nil then math.min(p.deadlineSeconds, rem) else p.deadlineSeconds,
		}
		local ok, handle = pcall(exec.start, job)
		if not ok then
			local out = makeOutcome(false, -1, tostring(handle), nil)
			record(p, GateJob.conclude(p, ctx, out, nil), began, out, nil)
			return
		end
		table.insert(running, { id = p.id, handle = handle, startedAt = began })
	end

	while true do
		local i = 1
		while i <= #running do
			local e = running[i]
			local polled, out = pcall(e.handle.poll)
			local res: GateTypes.JobOutcome? = if polled
				then out
				else makeOutcome(true, -1, "the executor raised while polling: " .. tostring(out), nil)
			if res ~= nil then
				table.remove(running, i)
				record(byId[e.id], GateJob.conclude(byId[e.id], ctx, res, nil), e.startedAt, res, nil)
			else
				i += 1
			end
		end
		local lim = pol.deadlineSeconds
		if stopKind == nil and lim ~= nil and exec.now() - startedAt >= lim then
			stopKind, stopReason = "deadline", `the run deadline of {lim} second(s) elapsed`
		end
		local progress, excl = false, false
		for _, e in running do
			if byId[e.id].exclusive then
				excl = true
				break
			end
		end
		if stopKind == nil and not excl then
			for _, id in order do
				if not waiting[id] then
					continue
				end
				local p = byId[id]
				local st, by, bySt = readiness(p)
				if st == "blocked" then
					assert(by ~= nil and bySt ~= nil)
					waiting[id], waitN = nil, waitN - 1
					record(p, GateJob.blocked(p, ctx, by, bySt), exec.now(), nil, nil)
					records[id].blockedBy, progress = by, true
				elseif st == "ready" then
					if #running >= pol.concurrency or (p.exclusive and #running > 0) then
						break
					end
					waiting[id], waitN = nil, waitN - 1
					launch(p, if lim ~= nil then lim - (exec.now() - startedAt) else nil)
					progress = true
					if p.exclusive or stopKind ~= nil then
						break
					end
				end
			end
		end
		if #running == 0 and (waitN == 0 or stopKind ~= nil or not progress) then
			break
		end
		if #running > 0 and not progress then
			exec.wait(pollSec)
		end
	end

	for _, id in order do
		if waiting[id] then
			waiting[id] = nil
			local st: "timed_out" | "skipped" = if stopKind == "deadline" then "timed_out" else "skipped"
			local reason = if stopKind ~= nil
				then "not dispatched: " .. stopReason
				else "no producer could be scheduled; its dependencies never completed"
			record(byId[id], GateJob.notRun(byId[id], ctx, st, reason), exec.now(), nil, nil)
		end
	end

	local collected: { Report } = {}
	for _, id in order do
		table.insert(collected, reports[id])
	end
	return collected
end

local function placeholder(
	p: Producer,
	sel: boolean,
	decl: { string },
	gate: Gate,
	exec: Types.ExecutionReport,
	reason: string?
): ProducerRecord
	local st: Status, detail: string? = "not_selected", reason
	if sel then
		local neg = Capability.negotiate(decl, Capability.union(gate.policy.requires, p.requires))
		if not neg.satisfied then
			st, detail = "unsupported", Capability.explain(neg)
		else
			st = "not_run"
			detail = (if exec.batches[1] ~= nil then exec.batches[1].reason else nil)
				or "the run ended before this producer was dispatched"
		end
	end
	return makeRecord(p, st, sel, detail, 0, false, {}, {})
end

local function run(gate: Gate, exec: GateTypes.Executor, opts: GateTypes.RunOptions): GateTypes.Outcome
	must(type(opts) == "table" and type(opts.runId) == "string" and opts.runId ~= "", "a gate run needs a run id", 3)
	local execOk = type(exec) == "table"
		and type(exec.now) == "function"
		and type(exec.wait) == "function"
		and type(exec.start) == "function"
	must(execOk, "a gate run needs an executor with now, wait and start", 3)
	local byId: { [string]: Producer } = {}
	for _, p in gate.producers do
		byId[p.id] = p
	end
	if opts.reuse ~= nil then
		for id in opts.reuse do
			must(byId[id] ~= nil, "unknown producer " .. id, 3)
		end
	end
	local res = GateSelect.resolve(gate, byId, opts.selection)
	local ids, decl, name =
		res.ids, Capability.sorted(opts.capabilities, "gate capabilities"), opts.name or "verify-gate"
	local env: { [string]: string } = if opts.environment ~= nil then table.clone(opts.environment) else {}
	env["verify.gate"], env["verify.gateRun"] = gate.digest, opts.runId
	if opts.build ~= nil then
		env["verify.build.commit"], env["verify.build.tree"] = opts.build.commit, opts.build.tree
		env["verify.build.clean"], env["verify.build.digest"] = tostring(opts.build.clean), opts.build.digest
	end
	local ctx: GateJob.Context = {
		runId = opts.runId,
		executor = name,
		environment = env,
		capabilities = decl,
		now = exec.now,
		deferrals = gate.policy.deferrals,
		logBytes = opts.logBytes or GateDefine.DEFAULT_LOG_BYTES,
	}
	local recs: { [string]: ProducerRecord } = {}
	local execution = Execution.execute(gate.plan, {
		name = name,
		capabilities = decl,
		environment = env,
		now = exec.now,
		runBatch = function(batch: Types.PlanBatch): Types.BatchOutcome
			return {
				status = "returned",
				report = ReportModel.merge(schedule(gate, byId, exec, opts, ctx, batch.units, recs), name, env),
			}
		end,
	}, {
		selection = if ids ~= nil then { ids = ids } else nil,
		batchCount = 1,
		parallel = 1,
		fixtures = opts.fixtures,
	})
	local selSet, list: { ProducerRecord } = toSet(ids), {}
	for _, p in gate.producers do
		local sel = ids == nil or selSet[p.id] == true
		local r = recs[p.id] or placeholder(p, sel, decl, gate, execution, res.reasons[p.id])
		r.selected, r.pulledByDependency = sel, res.pulled[p.id] == true
		local def = gate.policy.deferrals[p.id]
		if r.status == "unsupported" and def ~= nil then
			r.status, r.deferral = "deferred", def
		end
		table.insert(list, r)
	end
	local req: GateTypes.Selection = opts.selection or {}
	local scope = GateVerdict.scopeOf(gate, execution, list, res, req)
	return {
		schemaVersion = GateDefine.SCHEMA_VERSION,
		gate = gate.id,
		digest = gate.digest,
		runId = opts.runId,
		build = opts.build,
		scope = scope,
		execution = execution,
		producers = list,
		acceptance = GateVerdict.accept(execution, list, scope, GateVerdict.missingCases(list, req)),
	}
end

local function rerun(outcome: GateTypes.Outcome): GateTypes.Selection?
	local ids: { string }, cases: { string }, narrow = {}, {}, true
	local byId: { [string]: Types.CaseResult } = {}
	for _, r in outcome.execution.report.results do
		byId[r.id] = r
	end
	for _, rec in outcome.producers do
		if rec.selected and rec.status ~= "passed" and rec.status ~= "deferred" then
			table.insert(ids, rec.id)
			local before = #cases
			if rec.kind == "tests" or rec.kind == "command" then
				local pre = if rec.kind == "command" then rec.id .. ":" else ""
				for _, cid in rec.caseIds do
					local r = byId[cid]
					if r ~= nil and cid ~= rec.id and r.status ~= "passed" and r.status ~= "skipped" then
						table.insert(cases, string.sub(cid, #pre + 1))
					end
				end
			end
			if #cases == before then
				narrow = false
			end
		end
	end
	return if #ids == 0 then nil else { ids = ids, cases = if narrow then cases else nil }
end

local function testCases(outcome: GateTypes.Outcome): Report
	local own: { string } = {}
	for _, r in outcome.producers do
		if r.kind == "tests" then
			table.insert(own, r.id)
		end
	end
	return ReportModel.without(outcome.execution.report, own)
end

return { testCases = testCases, run = run, rerun = rerun }
