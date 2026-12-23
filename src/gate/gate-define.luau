--!strict

local Benchmark = require "../benchmark"
local Capability = require "../core/capability"
local Plan = require "../core/plan"
local Shape = require "../core/shape"
local Types = require "../core/types"
local GateJob = require "./gate-job"
local GateTypes = require "./gate-types"

type Producer = GateTypes.Producer
type Gate = GateTypes.Gate

local SCHEMA_VERSION = 1
local DEFAULT_COMMAND_DEADLINE = 300
local DEFAULT_LOG_BYTES = 65536
local ID_PATTERN = "^[%w][%w%-_%.]*$"
local KINDS: { [string]: boolean } = { tests = true, command = true, build = true, native = true, benchmark = true }
local EXIT_CLASSES: { [string]: boolean } = { passed = true, failed = true, deferred = true, unsupported = true }

local function must(ok: boolean, msg: string, level: number?)
	if not ok then
		error(msg, level or 4)
	end
end

local function hasAny(...: unknown): boolean
	for i = 1, select("#", ...) do
		if select(i, ...) ~= nil then
			return true
		end
	end
	return false
end

local function ordered(vals: { string }?, lbl: string): { string }
	local out: { string } = {}
	if vals == nil then
		return out
	end
	local seen: { [string]: boolean } = {}
	for _, v in vals do
		must(type(v) == "string" and v ~= "", lbl .. " must contain only non-empty strings")
		must(not seen[v], ("%s names %q more than once"):format(lbl, v))
		seen[v] = true
		table.insert(out, v)
	end
	return out
end

local function arguments(vals: { string }?, lbl: string): { string }
	local out: { string } = {}
	if vals == nil then
		return out
	end
	for _, v in vals do
		must(type(v) == "string", lbl .. " must contain only strings")
		table.insert(out, v)
	end
	return out
end

local function normalizeProducer(d: GateTypes.ProducerDraft, defaultDeadline: number): Producer
	local id = d.id
	must(
		type(id) == "string" and string.match(id, ID_PATTERN) ~= nil,
		("producer id %q must start with a letter or digit and use only letters, digits, '-', '_' and '.'"):format(
			tostring(id)
		)
	)
	local lbl, kind = ("producer %q"):format(id), d.kind
	must(KINDS[kind] == true, lbl .. " has an unknown kind")
	must(
		kind == "tests" or not hasAny(d.isolate, d.workers, d.sourceDeadlineSeconds, d.args, d.cases, d.command),
		lbl .. " takes isolate, workers, sourceDeadlineSeconds, args, cases and command only as a tests producer"
	)
	local workers, cases: { string }?, cmd: { string }? = 1, nil, nil
	local argv: { string }, locators: { string }, silent: { string }, exit: { [number]: GateTypes.ExitClass } =
		{}, {}, {}, {}
	if kind == "tests" then
		must(type(d.worker) == "string" and d.worker ~= "", lbl .. " needs a worker module")
		locators = ordered(d.locators, lbl .. ".locators")
		must(#locators > 0, lbl .. " lists no test module")
		silent = ordered(d.silent, lbl .. ".silent")
		if d.workers ~= nil then
			workers = Shape.positiveInteger(d.workers, 1, lbl .. ".workers")
		end
		must(d.sourceDeadlineSeconds == nil or d.isolate == true, lbl .. ".sourceDeadlineSeconds needs isolate = true")
		if d.command ~= nil then
			cmd = arguments(d.command, lbl .. ".command")
			must(#cmd > 0, lbl .. ".command must name the program that starts the worker")
		end
		if d.cases ~= nil then
			cases = ordered(d.cases, lbl .. ".cases")
			must(#cases > 0, lbl .. ".cases must declare at least one case")
		end
		for _, loc in silent do
			must(table.find(locators, loc) ~= nil, `{lbl}.silent names {loc}, which is not one of its locators`)
		end
		must(
			not hasAny(d.argv, d.exit, d.report, d.benchmark, d.collection, d.env, d.cwd),
			lbl .. " is a tests producer and takes only worker and locators"
		)
	elseif kind == "benchmark" then
		must(
			(d.benchmark == nil) ~= (d.collection == nil),
			lbl .. " needs one benchmark specification or one benchmark collection"
		)
		if d.benchmark ~= nil then
			Benchmark.check(d.benchmark)
		elseif d.collection ~= nil then
			Benchmark.checkCollection(d.collection)
		end
		must(
			not hasAny(d.argv, d.exit, d.report, d.worker, d.locators, d.silent, d.env, d.cwd),
			lbl .. " is a benchmark producer and takes only a benchmark specification or collection"
		)
	else
		argv = arguments(d.argv, lbl .. ".argv")
		must(#argv > 0, lbl .. " needs a command")
		must(
			not hasAny(d.worker, d.locators, d.silent, d.benchmark, d.collection),
			lbl .. " is a command producer and takes argv, env, cwd, exit and report"
		)
		if d.env ~= nil then
			for k, v in d.env do
				must(
					type(k) == "string" and k ~= "" and type(v) == "string",
					lbl .. ".env must map non-empty names to strings"
				)
			end
		end
		must(d.cwd == nil or d.cwd ~= "", lbl .. ".cwd must not be empty")
		if d.exit ~= nil then
			for code, cls in d.exit do
				must(type(code) == "number" and code % 1 == 0, lbl .. ".exit must be keyed by whole exit codes")
				must(EXIT_CLASSES[cls] == true, `{lbl}.exit[{code}] must be passed, failed, deferred or unsupported`)
				exit[code] = cls
			end
		end
	end
	local exp = d.report
	if exp ~= nil then
		if exp.minimum ~= nil then
			Shape.positiveInteger(exp.minimum, 1, lbl .. ".report.minimum")
		end
		if exp.cases ~= nil then
			ordered(exp.cases, lbl .. ".report.cases")
		end
		must(exp.exact ~= true or exp.cases ~= nil, lbl .. ".report.exact needs report.cases")
	end
	local reqs = Capability.sorted(d.requires, lbl .. ".requires")
	must(kind ~= "native" or #reqs > 0, lbl .. " is native and must name the host capability it requires")
	must(
		d.why == nil or (type(d.why) == "string" and string.find(d.why, "%S") ~= nil),
		lbl .. ".why must be a non-empty explanation"
	)
	must(d.tier == nil or d.tier ~= "", lbl .. ".tier must not be empty")
	local env: { [string]: string } = d.env or {}
	return {
		id = id,
		kind = kind,
		after = ordered(d.after, lbl .. ".after"),
		tier = d.tier,
		why = d.why,
		tags = Capability.sorted(d.tags, lbl .. ".tags"),
		requires = reqs,
		deadlineSeconds = Shape.positiveFinite(d.deadlineSeconds, lbl .. ".deadlineSeconds") or defaultDeadline,
		exclusive = if d.exclusive ~= nil then d.exclusive else kind == "benchmark",
		argv = argv,
		exit = exit,
		env = table.clone(env),
		cwd = d.cwd,
		report = exp,
		worker = d.worker,
		command = cmd,
		locators = locators,
		silent = silent,
		isolate = d.isolate == true,
		workers = workers,
		sourceDeadlineSeconds = Shape.positiveFinite(d.sourceDeadlineSeconds, lbl .. ".sourceDeadlineSeconds"),
		args = arguments(d.args, lbl .. ".args"),
		cases = cases,
		benchmark = d.benchmark,
		collection = d.collection,
	}
end

local function checkGraph(producers: { Producer }): { [string]: Producer }
	local byId: { [string]: Producer } = {}
	for _, p in producers do
		must(byId[p.id] == nil, "duplicate producer id: " .. p.id)
		byId[p.id] = p
	end
	for _, p in producers do
		for _, dep in p.after do
			must(dep ~= p.id, ("producer %q cannot run after itself"):format(p.id))
			must(byId[dep] ~= nil, ("producer %q runs after unknown producer %q"):format(p.id, dep))
		end
	end
	local visiting: { [string]: boolean }, done: { [string]: boolean }, path: { string } = {}, {}, {}
	local function visit(p: Producer)
		if done[p.id] then
			return
		end
		must(not visiting[p.id], `producer dependencies form a cycle: {table.concat(path, " -> ")} -> {p.id}`, 5)
		visiting[p.id] = true
		table.insert(path, p.id)
		for _, dep in p.after do
			visit(byId[dep])
		end
		table.remove(path)
		visiting[p.id], done[p.id] = nil, true
	end
	for _, p in producers do
		visit(p)
	end
	return byId
end

local function sortedPairs(map: { [string]: string }, sep: string): string
	local out: { string } = {}
	for k, v in map do
		table.insert(out, `{k}={v}`)
	end
	table.sort(out)
	return table.concat(out, sep)
end

local function specDigest(s: Benchmark.Spec): string
	local b: Benchmark.Budget = s.budget or {}
	return `{s.name}|{s.unit}|{s.warmup}|{s.samples}|{b.p50}{b.p95}{b.p99}{b.maximum}|{s.environment.observed}`
end

local function digestOf(id: string, producers: { Producer }, pol: GateTypes.Policy): string
	local pieces: { string } = {
		`v{SCHEMA_VERSION}`,
		id,
		`concurrency={pol.concurrency}`,
		`deadline={pol.deadlineSeconds}`,
		`commandDeadline={pol.commandDeadlineSeconds}`,
		`failFast={pol.failFast}`,
		"reuse=" .. table.concat(pol.reuse, ","),
		"requires=" .. table.concat(pol.requires, ","),
		"deferrals=" .. sortedPairs(pol.deferrals, ";"),
	}
	for _, p in producers do
		local codes: { string } = {}
		for code, cls in p.exit do
			table.insert(codes, `{code}={cls}`)
		end
		table.sort(codes)
		local r, bench = p.report, ""
		if p.benchmark ~= nil then
			bench = specDigest(p.benchmark)
		elseif p.collection ~= nil then
			local col, members: { string } = p.collection, {}
			for _, m in col.benchmarks do
				table.insert(members, specDigest(m))
			end
			local ca = if (col.calibrationAttempts or 1) > 1
				then `:calibrationAttempts={col.calibrationAttempts}`
				else ""
			bench = `{col.name}:{table.concat(members, ",")}{ca}`
		end
		table.insert(
			pieces,
			table.concat({
				p.id,
				p.kind,
				table.concat(p.after, ","),
				tostring(p.tier),
				table.concat(p.tags, ","),
				table.concat(p.requires, ","),
				tostring(p.deadlineSeconds),
				tostring(p.exclusive),
				table.concat(p.argv, "\0"),
				`{sortedPairs(p.env, "\0")}@{p.cwd}`,
				table.concat(codes, ","),
				if r ~= nil then `{r.minimum}|{table.concat(r.cases or {}, ",")}|{r.exact == true}` else "",
				`{p.isolate}|{p.workers}|{p.sourceDeadlineSeconds}|{table.concat(p.args, "\0")}|{table.concat(
					p.cases or {},
					","
				)}`,
				tostring(p.worker),
				table.concat(p.command or {}, "\0"),
				table.concat(p.locators, ","),
				table.concat(p.silent, ","),
				bench,
			}, "|")
		)
	end
	return Shape.fingerprint(table.concat(pieces, "\n"))
end

local function define(draft: GateTypes.GateDraft): Gate
	must(type(draft) == "table" and type(draft.id) == "string" and draft.id ~= "", "a gate needs a non-empty id", 3)
	local src: GateTypes.PolicyDraft = draft.policy or {}
	local cmdDeadline = Shape.positiveFinite(src.commandDeadlineSeconds, "gate policy commandDeadlineSeconds")
		or DEFAULT_COMMAND_DEADLINE
	local producers: { Producer } = {}
	for i, entry in draft.producers do
		must(type(i) == "number" and i == #producers + 1, "gate producers must be a dense array", 3)
		table.insert(producers, normalizeProducer(entry, cmdDeadline))
	end
	local byId = checkGraph(producers)
	local deferrals: { [string]: string } = {}
	if src.deferrals ~= nil then
		for id, reason in src.deferrals do
			must(byId[id] ~= nil, ("gate policy defers unknown producer %q"):format(id), 3)
			must(
				type(reason) == "string" and string.find(reason, "%S") ~= nil,
				("gate policy deferral for %q needs a reason"):format(id),
				3
			)
			deferrals[id] = reason
		end
	end
	local reuse = Capability.sorted(src.reuse, "gate policy reuse")
	for _, id in reuse do
		must(byId[id] ~= nil, ("gate policy allows reuse of unknown producer %q"):format(id), 3)
	end
	local pol: GateTypes.Policy = {
		concurrency = Shape.positiveInteger(src.concurrency, 1, "gate policy concurrency"),
		deadlineSeconds = Shape.positiveFinite(src.deadlineSeconds, "gate policy deadlineSeconds"),
		commandDeadlineSeconds = cmdDeadline,
		failFast = src.failFast == true,
		deferrals = deferrals,
		reuse = reuse,
		requires = Capability.sorted(src.requires, "gate policy requires"),
	}
	local units: { Types.PlanUnitDraft } = {}
	for _, p in producers do
		local tags = table.clone(p.tags)
		table.insert(tags, "kind:" .. p.kind)
		if p.tier ~= nil then
			table.insert(tags, "tier:" .. p.tier)
		end
		table.insert(units, {
			id = p.id,
			locator = GateJob.locator(p),
			tags = tags,
			requires = p.requires,
			deadlineSeconds = p.deadlineSeconds,
		})
	end
	local planDraft: Types.PlanDraft = {
		id = draft.id,
		requires = pol.requires,
		policy = { maxParallelBatches = 1, batchCount = 1, runDeadlineSeconds = pol.deadlineSeconds },
		units = units,
	}
	local plan = Plan.validate(planDraft)
	return {
		schemaVersion = SCHEMA_VERSION,
		id = draft.id,
		digest = digestOf(draft.id, producers, pol),
		producers = producers,
		policy = pol,
		plan = plan,
	}
end

return { SCHEMA_VERSION = SCHEMA_VERSION, DEFAULT_LOG_BYTES = DEFAULT_LOG_BYTES, define = define }
