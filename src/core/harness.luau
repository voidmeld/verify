--!strict
local Model = require "./harness-types"
local executeCase = require "./case-execution"
local Capability = require "./capability"
local Attachment = require "./attachment"
local ReportModel = require "./report"
local Types = require "./types"
local Operations = require "./operations"
local Shape = require "./shape"

export type CaseResult = Model.CaseResult
export type Report = Model.Report
export type InvocationResult = Model.InvocationResult
export type Invoker = Model.Invoker
export type StepOptions = Model.StepOptions
export type Disposable<T = unknown> = Model.Disposable<T>
export type Resource<T = unknown> = Model.Resource<T>
export type Context = Model.Context
export type CaseRun = Model.CaseRun
export type CaseOptions = Model.CaseOptions
export type Selection = Model.Selection
export type RunOptions = Model.RunOptions
export type Harness = Model.Harness
export type SyntheticOptions = Model.SyntheticOptions
export type NamedCase = CaseOptions & { name: string }

local DESELECTED_PREFIX = "deselected: "
local ensure = Shape.ensure

local function newSuite(name: string, parent: Model.Suite?): Model.Suite
	return { name = name, parent = parent, children = {}, cases = {}, beforeEach = {}, afterEach = {} }
end
local function copyEnvironment(values: { [string]: string }?): { [string]: string }
	local out: { [string]: string } = {}
	if values ~= nil then
		for k, v in values do
			ensure(
				k ~= "" and type(v) == "string",
				"environment must contain non-empty string keys and string values",
				3
			)
			out[k] = v
		end
	end
	return out
end
local function humanId(path: { string }, name: string): string
	return if #path == 0 then name else table.concat(path, " > ") .. " > " .. name
end
local function origin(executor: string, environment: { [string]: string }, capabilities: { string }): Model.Origin
	return { executor = executor, environment = copyEnvironment(environment), capabilities = table.clone(capabilities) }
end
local function defaultInvoke(_: Types.InvocationPhase, run: () -> ()): InvocationResult
	local ok, res: unknown = pcall(run)
	return if ok then { outcome = "returned" } else { outcome = "failed", error = res }
end
local function startsWithAny(value: string, prefixes: { string }): boolean
	for _, p in prefixes do
		if string.sub(value, 1, #p) == p then
			return true
		end
	end
	return false
end
local function compileSelection(sel: Selection?): (Model.CaseEntry, { string }) -> boolean
	if sel == nil then
		return function(): boolean
			return true
		end
	end
	local ids, tags = Capability.set(sel.ids), Capability.set(sel.tags)
	local caps, srcs = Capability.set(sel.capabilities), Capability.set(sel.sources)
	local hasIds, hasTags, hasCaps, hasSrcs = next(ids) ~= nil, next(tags) ~= nil, next(caps) ~= nil, next(srcs) ~= nil
	local prefixes, nameContains, pred = sel.suitePrefixes, sel.nameContains, sel.predicate
	local hasPrefixes = prefixes ~= nil and #prefixes > 0
	return function(e: Model.CaseEntry, path: { string }): boolean
		return (not hasIds or ids[e.id] == true)
			and (not hasPrefixes or (prefixes ~= nil and startsWithAny(table.concat(path, " > "), prefixes)))
			and (not hasSrcs or (e.source ~= nil and srcs[e.source] == true))
			and (nameContains == nil or string.find(e.name, nameContains, 1, true) ~= nil)
			and (not hasTags or Capability.intersects(e.tags, tags))
			and (not hasCaps or Capability.intersects(e.requires, caps))
			and (
				pred == nil
				or pred { id = e.id, source = e.source, path = path, name = e.name, tags = e.tags, requires = e.requires }
			)
	end
end

local function createHarness(options: {
	now: () -> number,
	source: string?,
	prefixIds: boolean?,
	attachments: Attachment.Limits?,
}): Harness
	ensure(
		type(options) == "table" and type(options.now) == "function",
		"createHarness requires a monotonic now function"
	)
	ensure(options.source ~= "", "harness source must not be empty")
	ensure(options.prefixIds ~= true or options.source ~= nil, "createHarness cannot prefix ids without a source")
	local now, source, configuredLimits = options.now, options.source, options.attachments
	local execution = { now = now, limits = Attachment.resolve(configuredLimits), bytes = 0 }
	local prefixIds = if options.prefixIds ~= nil then options.prefixIds else source ~= nil
	local root = newSuite("", nil)
	local current, running, caseIds: { [string]: boolean } = root, false, {}
	local harness: Harness

	local function hSuite(_: Harness, name: string, register: () -> ())
		ensure(not running, "cannot register a suite while a harness is running")
		local child = newSuite(Model.checkedName("suite", name), current)
		current.children[#current.children + 1] = child
		local prev = current
		current = child
		local ok, err: unknown = pcall(register)
		current = prev
		ensure(ok, ("suite %q registration failed: %s"):format(name, tostring(err)))
	end
	local function hCase(_: Harness, name: string, def: CaseRun | CaseOptions)
		ensure(not running, "cannot register a case while a harness is running")
		local run: CaseRun
		local reqs: { string }, tags: { string }, lims: { string } = {}, {}, {}
		local explicitId: string?, timeout: number?, cleanupTimeout: number? = nil, nil, nil
		if type(def) == "function" then
			run = def
		else
			ensure(type(def.run) == "function", ("case %q requires a run function"):format(name))
			run = def.run
			reqs = Capability.sorted(def.requires, "case requirements")
			tags = Capability.sorted(def.tags, "case tags")
			lims = Capability.sorted(def.limitations, "case limitations")
			explicitId, timeout, cleanupTimeout = def.id, def.timeoutSeconds, def.cleanupTimeoutSeconds
			assert(
				cleanupTimeout == nil or (cleanupTimeout > 0 and cleanupTimeout < math.huge),
				"cleanup timeout must be positive and finite"
			)
			assert(timeout == nil or (timeout > 0 and timeout < math.huge), "case timeout must be positive and finite")
		end
		ensure(explicitId ~= "", "case id must not be empty")
		local id = explicitId or humanId(Model.suitePath(Model.ancestors(current)), Model.checkedName("case", name))
		if prefixIds and source ~= nil and explicitId == nil then
			id = source .. "::" .. id
		end
		ensure(not caseIds[id], "duplicate case id: " .. id)
		caseIds[id] = true
		current.cases[#current.cases + 1] = {
			id = id,
			name = name,
			source = source,
			timeoutSeconds = timeout,
			cleanupTimeoutSeconds = cleanupTimeout,
			run = run,
			requires = reqs,
			tags = tags,
			limitations = lims,
		}
	end
	local function hSkip(_: Harness, name: string, reason: string, run: CaseRun?)
		ensure(reason ~= "", "skip reason must not be empty")
		harness:case(name, run or function() end)
		current.cases[#current.cases].skipReason = reason
	end
	local function hBefore(_: Harness, run: CaseRun)
		ensure(not running, "cannot register a hook while a harness is running")
		current.beforeEach[#current.beforeEach + 1] = run
	end
	local function hAfter(_: Harness, run: CaseRun)
		ensure(not running, "cannot register a hook while a harness is running")
		current.afterEach[#current.afterEach + 1] = run
	end
	local function hRun(_: Harness, opts: RunOptions): Report
		ensure(not running, "a harness cannot run recursively")
		ensure(opts.executor ~= "", "run executor must not be empty")
		local sel = opts.selection
		local shard = if sel ~= nil then sel.shard else nil
		local sIdx, sCnt = if shard ~= nil then shard.index else 0, if shard ~= nil then shard.count else 0
		if shard ~= nil then
			ensure(
				sCnt % 1 == 0 and sIdx % 1 == 0 and sCnt >= 1 and sIdx >= 1 and sIdx <= sCnt,
				"selection shard needs whole numbers with 1 <= index <= count"
			)
		end
		local acct = sel ~= nil and sel.account == true
		running, execution.bytes, execution.limits = true, 0, Attachment.resolve(opts.attachments or configuredLimits)
		local started = now()
		local caps = Capability.sorted(opts.capabilities, "capability")
		local env = copyEnvironment(opts.environment)
		local runOrig, avail, invoker =
			origin(opts.executor, env, caps), Capability.set(caps), opts.invoke or defaultInvoke
		local results: { CaseResult }, isSelected, pos = {}, compileSelection(sel), 0
		local function walk(suite: Model.Suite)
			local path = Model.suitePath(Model.ancestors(suite))
			for _, e in suite.cases do
				local m = isSelected(e, path)
				if m then
					pos += 1
				end
				if m and (shard == nil or (pos - 1) % sCnt == sIdx - 1) then
					results[#results + 1] = executeCase(suite, e, avail, runOrig, invoker, opts, execution)
				elseif acct then
					local sk = table.clone(e)
					sk.requires = {}
					sk.skipReason = DESELECTED_PREFIX
						.. if m
							then "the run's shard did not include this case"
							else "the run's selection did not include this case"
					results[#results + 1] = executeCase(suite, sk, avail, runOrig, invoker, opts, execution)
				end
			end
			for _, child in suite.children do
				walk(child)
			end
		end
		local ok, err: unknown = pcall(walk, root)
		running = false
		ensure(ok, "harness execution failed: " .. tostring(err))
		return ReportModel.build(opts.executor, env, caps, { runOrig }, results, Model.micros(now() - started))
	end
	harness = { suite = hSuite, case = hCase, skip = hSkip, beforeEach = hBefore, afterEach = hAfter, run = hRun }
	return harness
end

local function syntheticReport(opts: SyntheticOptions): Report
	ensure(
		opts.id ~= "" and opts.name ~= "" and opts.executor ~= "",
		"synthetic report requires non-empty id, name and executor"
	)
	local env, caps = copyEnvironment(opts.environment), Capability.sorted(opts.capabilities, "capability")
	local runOrig = origin(opts.executor, env, caps)
	local missing = Capability.sorted(opts.missingCapabilities, "missing capability")
	local failures: { Model.Failure } = {}
	if opts.status == "unsupported" then
		ensure(#missing > 0, "an unsupported synthetic report must name at least one missing capability")
	elseif opts.status == "skipped" then
		ensure(
			opts.skipReason ~= nil and opts.skipReason ~= "",
			"a skipped synthetic report must name a non-empty skip reason"
		)
	else
		local out: Types.FailureOutcome = if opts.status == "timed_out"
			then "timed_out"
			elseif opts.status == "cancelled" then "cancelled"
			else "failed"
		failures[1] =
			{ phase = opts.phase or "executor", outcome = out, message = opts.message or tostring(opts.status) }
	end
	return ReportModel.build(opts.executor, env, caps, { runOrig }, {
		{
			id = opts.id,
			source = opts.source,
			path = {},
			name = opts.name,
			status = opts.status,
			durationMicros = 0,
			failures = failures,
			steps = {},
			artifacts = {},
			limitations = Capability.sorted(opts.limitations, "limitation"),
			missingCapabilities = missing,
			skipReason = if opts.status == "skipped" then opts.skipReason else nil,
			origin = runOrig,
		},
	}, 0)
end

local function runCase(spec: NamedCase, host: Operations.Host): Report
	local h = createHarness { now = host.now }
	h:case(spec.name, spec)
	return h:run {
		executor = host.name,
		capabilities = host.capabilities,
		environment = host.environment,
		bind = function(): Operations.Host
			return host
		end,
	}
end

local function runCases(specs: { NamedCase }, opts: RunOptions, now: () -> number, ids: { string }?): Report
	assert(#specs > 0, "case collection is empty")
	assert(opts.selection == nil, "runCases owns selection; pass case ids explicitly")
	local known: { [string]: boolean }, selected: { [string]: boolean } = {}, {}
	for _, s in specs do
		local id = s.id
		assert(id ~= nil and id ~= "", "runCases requires explicit case ids")
		assert(not known[id], "duplicate case id: " .. id)
		known[id] = true
	end
	if ids ~= nil then
		assert(#ids > 0, "case selection is empty")
		for _, id in ids do
			assert(known[id], "unknown selected case: " .. id)
			assert(not selected[id], "duplicate selected case: " .. id)
			selected[id] = true
		end
	end
	local h = createHarness { now = now }
	for _, s in specs do
		if ids == nil or selected[assert(s.id)] then
			h:case(s.name, s)
		end
	end
	local settings, env = table.clone(opts), table.clone(opts.environment or {})
	env["caseSelection"], env["availableCases"] = if ids == nil then "all" else "explicit", tostring(#specs)
	settings.environment = env
	return h:run(settings)
end

return {
	DESELECTED_PREFIX = DESELECTED_PREFIX,
	createHarness = createHarness,
	runCase = runCase,
	runCases = runCases,
	syntheticReport = syntheticReport,
}
