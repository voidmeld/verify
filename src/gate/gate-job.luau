--!strict

local Benchmark = require "../benchmark"
local Harness = require "../core/harness"
local ReportModel = require "../core/report"
local Shape = require "../core/shape"
local Types = require "../core/types"
local GateTypes = require "./gate-types"

type Producer = GateTypes.Producer
type Report = Types.Report
type Status = GateTypes.Status

export type Context = {
	runId: string,
	executor: string,
	environment: { [string]: string },
	capabilities: { string },
	now: () -> number,
	deferrals: { [string]: string },
	logBytes: number,
}

export type Built = {
	report: Report,
	status: Status,
	detail: string?,
	accounted: boolean,
	caseIds: { string },
	deselected: { string },
	deferral: string?,
}

local function locator(p: Producer): string
	return `{p.kind}:{p.id}`
end

local function tail(text: string, bytes: number): string
	return if #text <= bytes then text else "..." .. string.sub(text, #text - bytes + 1)
end

local function bounded(text: string, limit: number): (string, boolean)
	return if #text <= limit then text else tail(text, limit), #text > limit
end

local function toSet(list: { string }?): { [string]: boolean }
	local set: { [string]: boolean } = {}
	if list ~= nil then
		for _, item in list do
			set[item] = true
		end
	end
	return set
end

local function must(ok: boolean, msg: string, level: number?)
	if not ok then
		error(msg, level or 4)
	end
end

local function missingFrom(wanted: { string }, present: { [string]: boolean }): { string }
	local out: { string } = {}
	for _, id in wanted do
		if not present[id] then
			table.insert(out, id)
		end
	end
	return out
end

local function syntheticBuilt(
	p: Producer,
	ctx: Context,
	repStatus: "failed" | "skipped" | "unsupported" | "timed_out" | "cancelled",
	recStatus: Status,
	detail: string,
	msg: string?,
	skipReason: string?
): Built
	return {
		report = Harness.syntheticReport {
			executor = ctx.executor,
			environment = ctx.environment,
			capabilities = ctx.capabilities,
			id = p.id,
			source = locator(p),
			name = p.id,
			status = repStatus,
			phase = if repStatus == "skipped" or repStatus == "unsupported" then nil else "executor",
			message = msg,
			skipReason = skipReason,
		},
		status = recStatus,
		detail = detail,
		accounted = false,
		caseIds = { p.id },
		deselected = {},
	}
end

local function isDeselected(r: Types.CaseResult): boolean
	return r.status == "skipped"
		and r.skipReason ~= nil
		and string.sub(r.skipReason, 1, #Harness.DESELECTED_PREFIX) == Harness.DESELECTED_PREFIX
end

local function statusOf(report: Report, p: Producer): (Status, string?)
	local own: Types.CaseResult? = nil
	local notPassed, adopted, sample: { string } = 0, 0, {}
	for _, r in report.results do
		if r.id == p.id then
			own = own or r
		elseif not isDeselected(r) then
			adopted += 1
			if r.status ~= "passed" then
				notPassed += 1
				if #sample < 3 then
					local f = r.failures[1]
					table.insert(
						sample,
						`{r.id} [{r.source or p.id}] {r.status}{if f ~= nil then ": " .. f.message else ""}`
					)
				end
			end
		end
	end
	if own == nil then
		return "failed", "the producer case is missing from its report"
	end
	if own.status ~= "passed" then
		local detail = if #own.failures > 0
			then own.failures[1].message
			elseif own.skipReason ~= nil then own.skipReason
			elseif #own.missingCapabilities > 0 then "missing " .. table.concat(own.missingCapabilities, ", ")
			else nil
		local st: Status = if own.status == "timed_out"
			then "timed_out"
			elseif own.status == "unsupported" then "unsupported"
			elseif
				own.status == "skipped"
				and own.skipReason ~= nil
				and string.sub(own.skipReason, 1, 9) == "deferred:"
			then "deferred"
			else "failed"
		return st, detail
	end
	if notPassed > 0 then
		return "failed",
			`{notPassed} of {adopted} reported case(s) did not pass: {table.concat(sample, "; ")}{if notPassed
					> #sample
				then "; ..."
				else ""}`
	end
	return "passed", nil
end

local function receive(doc: unknown, ctx: Context, bare: boolean): (Report?, string?)
	local val: unknown = doc
	if not bare then
		if type(doc) ~= "table" then
			return nil, "the report file is not a run-bound envelope"
		end
		local f = Shape.stringFields(doc)
		if f.runId ~= ctx.runId then
			return nil, `the report belongs to run {f.runId}, not the current run {ctx.runId}`
		end
		val = f.report
	end
	local ok, rep = pcall(ReportModel.decode, val)
	if not ok then
		return nil, "the report is invalid: " .. tostring(rep)
	end
	return rep, nil
end

local function census(declared: { string }, report: Report, p: Producer): string?
	local wanted, present: { [string]: boolean }, extra: { string } = toSet(declared), {}, {}
	for _, r in report.results do
		if present[r.id] then
			table.insert(extra, r.id .. " (duplicate)")
		end
		present[r.id] = true
		if not wanted[r.id] then
			table.insert(extra, r.id)
		end
	end
	local missing = missingFrom(declared, present)
	if #missing == 0 and #extra == 0 then
		return nil
	end
	local parts: { string } = {}
	if #missing > 0 then
		table.insert(parts, "missing case(s): " .. table.concat(missing, ", "))
	end
	if #extra > 0 then
		table.insert(parts, "unexpected case(s): " .. table.concat(extra, ", "))
	end
	return `case census of {p.id} does not match: {table.concat(parts, "; ")}`
end

local function accounting(p: Producer, report: Report): string?
	if p.kind == "tests" then
		local sources = toSet(p.silent)
		for _, r in report.results do
			if r.source ~= nil then
				sources[r.source] = true
			end
		end
		local silent = missingFrom(p.locators, sources)
		if #silent > 0 then
			return "module(s) reported no case: " .. table.concat(silent, ", ")
		end
		if report.total == 0 then
			return "the report accounts for no case"
		end
		return if p.cases ~= nil then census(p.cases, report, p) else nil
	end
	local exp = p.report
	local minCases = if exp ~= nil and exp.minimum ~= nil then exp.minimum else 1
	if report.total < minCases then
		return `the report has {report.total} case(s); at least {minCases} required`
	end
	if exp ~= nil and exp.cases ~= nil then
		if exp.exact == true then
			return census(exp.cases, report, p)
		end
		local present: { [string]: boolean } = {}
		for _, r in report.results do
			present[r.id] = true
		end
		local absent = missingFrom(exp.cases, present)
		if #absent > 0 then
			return "expected case(s) absent from the report: " .. table.concat(absent, ", ")
		end
	end
	return nil
end

local function harnessReport(p: Producer, ctx: Context, lims: { string }?, body: Harness.CaseRun): Report
	local h = Harness.createHarness { now = ctx.now, source = locator(p), prefixIds = false }
	h:case(p.id, { id = p.id, limitations = lims, run = body })
	return h:run { executor = ctx.executor, environment = ctx.environment, capabilities = ctx.capabilities }
end

local function finish(
	p: Producer,
	ctx: Context,
	base: Report,
	adopted: Report?,
	accounted: boolean,
	def: string?
): Built
	local report = if adopted ~= nil then ReportModel.merge({ base, adopted }, ctx.executor, ctx.environment) else base
	local status, detail = statusOf(report, p)
	local caseIds: { string }, deselected: { string } = {}, {}
	for _, r in report.results do
		table.insert(caseIds, r.id)
		if r.id ~= p.id and isDeselected(r) then
			table.insert(deselected, r.id)
		end
	end
	return {
		report = report,
		status = status,
		detail = detail,
		accounted = accounted,
		caseIds = caseIds,
		deselected = deselected,
		deferral = if status == "deferred" then def else nil,
	}
end

local function benchmark(p: Producer, ctx: Context, deadline: number?): Built
	local function clamp(s: Benchmark.Spec): Benchmark.Spec
		local c = table.clone(s)
		c.clock = s.clock or ctx.now
		if deadline ~= nil then
			c.deadlineSeconds = if s.deadlineSeconds ~= nil then math.min(s.deadlineSeconds, deadline) else deadline
		end
		return c
	end
	local opts: Harness.CaseOptions
	if p.collection ~= nil then
		local src, members: { Benchmark.Spec } = p.collection, {}
		for _, m in src.benchmarks do
			table.insert(members, clamp(m))
		end
		opts = Benchmark.collection {
			name = src.name,
			yardstick = src.yardstick,
			benchmarks = members,
			clock = src.clock or ctx.now,
		}
	else
		opts = Benchmark.case(clamp(assert(p.benchmark)))
	end
	return finish(p, ctx, harnessReport(p, ctx, nil, opts.run), nil, true, nil)
end

local function conclude(p: Producer, ctx: Context, out: GateTypes.JobOutcome, reuse: GateTypes.Reuse?): Built
	local output = if out.stderr ~= "" then out.stderr else out.stdout
	if out.timedOut and reuse == nil then
		local lp = if out.logReference ~= nil then "; log " .. out.logReference else ""
		local msg =
			`exceeded its enforced deadline{lp}{if output ~= "" then "; last output: " .. tail(output, 400) else ""}`
		return syntheticBuilt(p, ctx, "timed_out", "timed_out", msg, msg, nil)
	end
	local cls: GateTypes.ExitClass = if reuse ~= nil
		then "passed"
		elseif not out.started then "failed"
		else p.exit[out.exitcode] or (if out.exitcode ~= 0 then "failed" else "passed")
	local def, failure: string?, skipReason: string?, missing: string? = ctx.deferrals[p.id], nil, nil, nil
	if reuse == nil and not out.started then
		failure = "could not start: " .. tostring(out.detail)
	elseif cls == "failed" then
		local det = if out.detail ~= nil then ` ({out.detail})` else ""
		failure = `exited {out.exitcode}{det}{if output ~= "" then ": " .. tail(output, 400) else ""}`
	elseif cls == "deferred" then
		if def ~= nil then
			skipReason = "deferred: " .. def
		else
			failure = `exit {out.exitcode} declares a deferral, but the gate policy permits none for {p.id}`
		end
	elseif cls == "unsupported" then
		missing = "host:" .. p.id
	end
	local adopted: Report?, accounted = nil, false
	local lims: { string }? = if reuse ~= nil
		then { `evidence reused from {reuse.reference}, validated by {reuse.validatedBy}; not produced by this run` }
		else nil
	if
		skipReason == nil
		and missing == nil
		and (p.kind == "tests" or p.report ~= nil)
		and out.started
		and not out.timedOut
	then
		if out.report == nil then
			failure = `exit {out.exitcode} without the expected report: {out.detail or "none was written"}`
		else
			local rep, prob = receive(out.report, ctx, p.kind == "tests" or reuse ~= nil)
			local miss = if rep ~= nil then accounting(p, rep) else prob
			if miss ~= nil or rep == nil then
				failure = miss
			else
				accounted = true
				if p.kind ~= "tests" then
					local pre = p.id .. ":"
					for _, r in rep.results do
						r.id = pre .. r.id
					end
				end
				adopted = rep
			end
		end
	end
	local base = harnessReport(p, ctx, lims, function(hc: Harness.Context)
		if out.logReference ~= nil then
			hc:artifact("log", out.logReference, "text/plain")
		end
		if failure ~= nil then
			error(failure, 0)
		end
		if skipReason ~= nil then
			hc:skip(skipReason)
		end
		if missing ~= nil then
			hc:unsupported(missing)
		end
	end)
	return finish(p, ctx, base, adopted, accounted, def)
end

local function blocked(p: Producer, ctx: Context, by: string, st: string): Built
	local reason = `blocked by {by} ({st})`
	return syntheticBuilt(p, ctx, "skipped", "blocked", reason, nil, reason)
end

local function notRun(p: Producer, ctx: Context, st: "timed_out" | "cancelled" | "skipped", reason: string): Built
	local recSt: Status = if st == "timed_out" then "timed_out" else "not_run"
	return syntheticBuilt(
		p,
		ctx,
		st,
		recSt,
		reason,
		if st == "skipped" then nil else reason,
		if st == "skipped" then reason else nil
	)
end

local function refusedReuse(p: Producer, ctx: Context, reason: string): Built
	return syntheticBuilt(p, ctx, "failed", "failed", reason, `{reason} for {p.id}`, nil)
end

return {
	toSet = toSet,
	must = must,
	locator = locator,
	bounded = bounded,
	conclude = conclude,
	benchmark = benchmark,
	blocked = blocked,
	notRun = notRun,
	refusedReuse = refusedReuse,
}
