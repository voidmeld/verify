--!strict
local Model = require "./harness-types"
local Attachment = require "./attachment"
local Matchers = require "./matchers"
local Types = require "./types"
local Operations = require "./operations"
local Performance = require "./performance"
local Shape = require "./shape"

type Context = Model.Context
type InvocationResult = Model.InvocationResult

local RuntimeSkip, StepAbort, TimedOut, Cancelled, Unsupported = {}, {}, {}, {}, {}
local VALID_OUTCOME: { [string]: boolean } = { returned = true, failed = true, timed_out = true, cancelled = true }
local ensure = Shape.ensure

local function snapshotFields(src: { [string]: unknown }, dst: { [string]: unknown })
	for k, v in src do
		assert(type(k) == "string", "observations require string keys")
		dst[k] = Operations.snapshot(v)
	end
	table.freeze(dst)
end
local function failureFields(v: unknown): (unknown, unknown, unknown)
	local sig, reason, detail: unknown = nil, nil, nil
	if type(v) == "table" then
		for k, item in next, v do
			if k == "signal" then
				sig = item
			elseif k == "reason" then
				reason = item
			elseif k == "detail" then
				detail = item
			end
		end
	end
	return sig, reason, detail
end
local function statusFor(failures: { Model.Failure }, skipReason: string?, missing: { string }): Model.Status
	local cancelled = false
	for _, f in failures do
		if f.outcome == "timed_out" then
			return "timed_out"
		elseif f.outcome == "cancelled" then
			cancelled = true
		end
	end
	return if cancelled
		then "cancelled"
		elseif #failures > 0 then "failed"
		elseif #missing > 0 then "unsupported"
		elseif skipReason ~= nil then "skipped"
		else "passed"
end

local function executeCase(
	suite: Model.Suite,
	entry: Model.CaseEntry,
	available: { [string]: boolean },
	runOrigin: Model.Origin,
	invoker: Model.Invoker,
	runOptions: Model.RunOptions,
	settings: { now: () -> number, limits: Attachment.Resolved, bytes: number }
): Model.CaseResult
	local now, chain = settings.now, Model.ancestors(suite)
	local missing: { string } = {}
	for _, req in entry.requires do
		if not available[req] then
			missing[#missing + 1] = req
		end
	end
	local base: Model.CaseResult = {
		status = "passed",
		id = entry.id,
		source = entry.source,
		path = Model.suitePath(chain),
		name = entry.name,
		durationMicros = 0,
		failures = {},
		steps = {},
		artifacts = {},
		limitations = table.clone(entry.limitations),
		missingCapabilities = missing,
		skipReason = nil,
		origin = runOrigin,
	}
	if #missing > 0 then
		base.status = "unsupported"
		return base
	elseif entry.skipReason ~= nil then
		base.status, base.skipReason = "skipped", entry.skipReason
		return base
	end

	local failures, steps, artifacts = base.failures, base.steps, base.artifacts
	local cleanups: { () -> () }, runtimeSkipReason: string? = {}, nil
	local started = now()
	local deadline = if entry.timeoutSeconds then started + entry.timeoutSeconds else math.huge
	local host: Operations.Host? = nil
	local evidence: Types.Evidence = { observations = {}, checkpoints = {}, reviews = {}, measurements = {} }
	local cpByKey: { [string]: Types.Checkpoint }, attNames: { [string]: boolean } = {}, {}
	local releasing, attCount, cleanupDeadline = false, 0, math.huge

	local function activeLimit(): number
		return if releasing then cleanupDeadline else deadline
	end
	local function withinDeadline()
		if not releasing and runOptions.cancelled and runOptions.cancelled() then
			error({ signal = Cancelled }, 0)
		elseif now() >= activeLimit() then
			error({ signal = TimedOut }, 0)
		end
	end
	local function invoke(phase: Types.InvocationPhase, cb: () -> ()): InvocationResult
		if phase == "cleanup" or phase == "teardown" then
			cleanupDeadline = now() + (entry.cleanupTimeoutSeconds or 5)
		end
		local ok, res = pcall(invoker, phase, function()
			withinDeadline()
			cb()
			withinDeadline()
		end)
		if not ok then
			return { outcome = "failed", error = "executor invoker failed: " .. tostring(res) }
		elseif type(res) ~= "table" then
			return { outcome = "failed", error = "executor invoker returned a non-table result" }
		elseif not VALID_OUTCOME[res.outcome] then
			return { outcome = "failed", error = "executor invoker returned an unknown outcome" }
		end
		local thrown = res.error
		local sig, _, det = failureFields(thrown)
		if sig ~= StepAbort and now() >= activeLimit() then
			return { outcome = "timed_out", error = "case deadline exceeded: " .. tostring(thrown or "late completion") }
		elseif res.outcome == "failed" and type(thrown) == "table" then
			if sig == TimedOut then
				return { outcome = "timed_out", error = if type(det) == "string" then det else "case deadline exceeded" }
			elseif sig == Cancelled then
				return { outcome = "cancelled", error = "case cancelled" }
			end
		end
		return res
	end
	local function record(phase: Types.FailurePhase, inv: InvocationResult): boolean
		if inv.outcome == "returned" then
			return true
		end
		local thrown = inv.error
		if type(thrown) == "table" then
			local sig, reason = failureFields(thrown)
			if sig == RuntimeSkip then
				runtimeSkipReason = tostring(reason)
				return false
			elseif sig == Unsupported then
				missing[#missing + 1] = tostring(reason)
				return false
			elseif sig == StepAbort then
				return false
			end
		end
		local out: Types.FailureOutcome = if inv.outcome == "timed_out"
			then "timed_out"
			elseif inv.outcome == "cancelled" then "cancelled"
			else "failed"
		failures[#failures + 1] =
			{ phase = phase, outcome = out, message = tostring(thrown or ("executor reported " .. inv.outcome)) }
		return false
	end

	local function cExpect<T>(_: Context, v: T?): Model.Expectation<T>
		return Matchers.expect(v)
	end
	local function cDefer(_: Context, fn: () -> ())
		ensure(type(fn) == "function", "defer requires a cleanup function")
		cleanups[#cleanups + 1] = fn
	end
	local function cOwn<T>(_: Context, res: Model.Resource<T>)
		if type(res) == "function" then
			cleanups[#cleanups + 1] = res
			return
		end
		ensure(type(res) == "table", "own requires a function or a table carrying dispose or destroy")
		local h: T & Model.Disposable<T> = res
		local rel = h.dispose or h.destroy
		ensure(type(rel) == "function", "own requires a resource with a dispose or destroy method")
		assert(type(rel) == "function")
		cleanups[#cleanups + 1] = function()
			rel(h)
		end
	end
	local function cUnsupported(_: Context, req: string): never
		Model.checkedName("missing requirement", req)
		error({ signal = Unsupported, reason = req }, 0)
	end
	local function cSkip(_: Context, reason: string): never
		ensure(reason ~= "", "runtime skip reason must not be empty")
		error({ signal = RuntimeSkip, reason = reason }, 0)
	end
	local function cStep(_: Context, name: string, def: (() -> ()) | Model.StepOptions)
		Model.checkedName("step", name)
		local actor: string?, run: () -> () = nil, function() end
		if type(def) == "function" then
			run = def
		else
			ensure(type(def.run) == "function", ("step %q requires a run function"):format(name))
			ensure(def.actor ~= "", "step actor must not be empty")
			actor, run = def.actor, def.run
		end
		local t0, prog = now(), runOptions.progress
		if prog ~= nil then
			prog.publish(entry.id, actor or "case", name, "started", nil)
		end
		local inv = invoke("step", run)
		local st: "passed" | "failed" | "timed_out" | "cancelled" | "unsupported" = if failureFields(inv.error)
				== Unsupported
			then "unsupported"
			elseif inv.outcome == "returned" then "passed"
			elseif inv.outcome == "timed_out" then "timed_out"
			elseif inv.outcome == "cancelled" then "cancelled"
			else "failed"
		if prog ~= nil then
			prog.publish(entry.id, actor or "case", name, "finished", st)
		end
		steps[#steps + 1] = {
			name = name,
			actor = actor,
			status = st,
			durationMicros = Model.micros(now() - t0),
			message = if inv.outcome == "returned" then nil else tostring(inv.error),
		}
		if inv.outcome ~= "returned" and not record("step", inv) then
			error({ signal = StepAbort }, 0)
		end
	end
	local function cArtifact(_: Context, name: string, ref: string, media: string?)
		Model.checkedName("artifact", name)
		ensure(ref ~= "", "artifact reference must not be empty")
		ensure(media ~= "", "artifact media type must not be empty")
		artifacts[#artifacts + 1] = { name = name, reference = ref, mediaType = media }
	end
	local function cAttach(_: Context, name: string, media: string, text: string)
		local refusal = Attachment.check(
			name,
			media,
			text,
			settings.limits,
			{ count = attCount, total = settings.bytes, names = attNames }
		)
		ensure(refusal == nil, tostring(refusal))
		attNames[name], attCount, settings.bytes = true, attCount + 1, settings.bytes + #text
		artifacts[#artifacts + 1] =
			{ name = name, reference = "attachment:" .. name, mediaType = media, content = text }
	end
	local function cRemaining(_: Context): number
		return math.max(0, activeLimit() - now())
	end
	local context: Context
	local function actorStep(self: Context, actor: string, title: string, run: () -> ())
		self:step(title, { actor = actor, run = run })
	end
	local function cPerform<I, O>(self: Context, actor: string, op: Operations.Operation<I, O>, inp: I, dl: number?): O
		ensure(dl == nil or (dl > 0 and dl < math.huge), "operation deadline must be positive and finite")
		local out: { O } = {}
		actorStep(self, actor, op.kind .. " " .. op.name, function()
			ensure(actor ~= "", "operation needs an actor")
			local bound = assert(host, "case has no operation host")
			assert(table.find(bound.capabilities, op.kind .. ":" .. op.name), "operation unavailable")
			local payload, caseLim = Operations.snapshot(op.input(inp)), activeLimit()
			local callLim = if dl ~= nil then math.min(caseLim, now() + dl) else caseLim
			local function stuck(cause: string?): never
				error({
					signal = TimedOut,
					detail = ("operation deadline exceeded: %s %s %s%s"):format(
						actor,
						op.kind,
						op.name,
						if cause ~= nil then " (" .. cause .. ")" else ""
					),
				}, 0)
			end
			local ok, val = pcall(
				bound.invoke,
				{ kind = op.kind, actor = actor, name = op.name, payload = payload, deadline = callLim }
			)
			local over = dl ~= nil and callLim < caseLim and now() >= callLim
			if not ok then
				if over then
					stuck(tostring(val))
				end
				error(val, 0)
			elseif over then
				stuck(nil)
			end
			withinDeadline()
			out[1] = op.output(Operations.snapshot(val))
			evidence.observations[#evidence.observations + 1] = {
				step = #steps + 1,
				kind = op.kind,
				actor = actor,
				name = op.name,
				value = Operations.snapshot(out[1]),
				input = payload,
			}
		end)
		return out[1]
	end
	local function cAwait<I, O>(
		self: Context,
		actor: string,
		op: Operations.Operation<I, O>,
		inp: I,
		pred: (O) -> boolean,
		poll: number,
		dl: number?
	): O
		assert(op.kind == "query", "await only retries queries")
		ensure(dl == nil or (dl > 0 and dl < math.huge), "await deadline must be positive and finite")
		local lim = if dl ~= nil then now() + dl else math.huge
		assert(poll > 0 and poll < math.huge, "poll interval must be positive and finite")
		assert(deadline < math.huge, "await requires a case timeout")
		local vals: { O } = {}
		actorStep(self, actor, "await " .. op.name, function()
			while true do
				local rem = if lim < math.huge then lim - now() else nil
				if rem ~= nil and rem <= 0 then
					error({ signal = TimedOut, detail = ("await deadline exceeded: %s %s"):format(actor, op.name) }, 0)
				end
				local obs = self:perform(actor, op, inp, rem)
				if pred(obs) then
					vals[1] = obs
					return
				end
				local bound = host
				assert(bound ~= nil and bound.sleep ~= nil, "await requires a host clock and sleep")
				bound.sleep(
					math.min(poll, self:remainingSeconds(), if rem ~= nil then math.max(lim - now(), 0) else math.huge)
				)
				withinDeadline()
			end
		end)
		return vals[1]
	end
	local function cCheckpoint(self: Context, actor: string, name: string)
		actorStep(self, actor, "checkpoint " .. name, function()
			ensure(actor ~= "" and name ~= "", "checkpoint needs actor and name")
			local key = actor .. "\0" .. name
			assert(cpByKey[key] == nil, "duplicate checkpoint")
			local bound = host
			assert(
				bound ~= nil and bound.capture ~= nil and table.find(bound.capabilities, "capture"),
				"capture unavailable"
			)
			local caps = bound.capture(actor, name)
			withinDeadline()
			assert(#caps > 0, "capture returned no evidence")
			local copies: { Types.Artifact } = {}
			for _, a in caps do
				self:artifact(a.name, a.reference, a.mediaType)
				copies[#copies + 1] = table.freeze(table.clone(a))
			end
			local cp: Types.Checkpoint =
				{ step = #steps + 1, actor = actor, name = name, artifacts = table.freeze(copies) }
			cpByKey[key], evidence.checkpoints[#evidence.checkpoints + 1] = cp, cp
		end)
	end
	local function cJudge(self: Context, actor: string, cp: string, crit: string)
		actorStep(self, actor, "judge " .. crit, function()
			ensure(crit ~= "", "judgment needs a criterion")
			local cap = assert(cpByKey[actor .. "\0" .. cp], "judgment requires captured evidence")
			local bound = host
			assert(
				bound ~= nil and bound.judge ~= nil and table.find(bound.capabilities, "judgment"),
				"judgment unavailable"
			)
			local res = bound.judge { actor = actor, checkpoint = cp, criterion = crit, artifacts = cap.artifacts }
			withinDeadline()
			ensure(res.reviewer ~= "" and res.detail ~= "", "judgment needs reviewer and reasoning")
			ensure(
				res.status == "passed" or res.status == "failed" or res.status == "unreviewed",
				"invalid judgment status"
			)
			evidence.reviews[#evidence.reviews + 1] = {
				step = #steps + 1,
				actor = actor,
				checkpoint = cp,
				criterion = crit,
				judgment = table.freeze(table.clone(res)),
			}
			if res.status == "unreviewed" then
				self:unsupported("judgment:" .. crit)
			end
			self:expect(res.status):toBe "passed"
		end)
	end
	local function cMeasure(self: Context, actor: string, name: string, inp: Performance.Input, lim: Performance.Limits)
		actorStep(self, actor, "measure " .. name, function()
			ensure(actor ~= "" and name ~= "", "measurement needs actor and name")
			assert(getmetatable(inp) == nil and getmetatable(lim) == nil, "observations must be plain values")
			local cInp, cLim = table.clone(inp), table.clone(lim)
			snapshotFields(inp, cInp)
			snapshotFields(lim, cLim)
			local ev = Performance.evaluate(Performance.summarize(cInp), cLim)
			evidence.measurements[#evidence.measurements + 1] =
				{ step = #steps + 1, actor = actor, name = name, input = cInp, limits = cLim, evaluation = ev }
			if ev.status == "unsupported" then
				self:unsupported("measurement:" .. ev.reason)
			end
			self:expect(ev.status):toBe "passed"
		end)
	end

	context = {
		id = entry.id,
		expect = cExpect,
		defer = cDefer,
		own = cOwn,
		unsupported = cUnsupported,
		skip = cSkip,
		step = cStep,
		artifact = cArtifact,
		attach = cAttach,
		remainingSeconds = cRemaining,
		perform = cPerform,
		await = cAwait,
		checkpoint = cCheckpoint,
		judge = cJudge,
		measure = cMeasure,
	}
	local function runHook(phase: Types.InvocationPhase, hook: Model.CaseRun): boolean
		return record(
			phase,
			invoke(phase, function()
				hook(context)
			end)
		)
	end

	local setupPassed = true
	if runOptions.bind ~= nil then
		local bind = runOptions.bind
		setupPassed = record(
			"setup",
			invoke("setup", function()
				local bound = bind(context)
				host = bound
				if bound.close then
					context:defer(bound.close)
				end
			end)
		)
	end
	for _, s in chain do
		for _, hook in s.beforeEach do
			if setupPassed and runtimeSkipReason == nil then
				setupPassed = runHook("setup", hook)
			end
		end
	end
	if setupPassed and runtimeSkipReason == nil then
		runHook("case", entry.run)
	end
	releasing = true
	for i = #chain, 1, -1 do
		for _, hook in chain[i].afterEach do
			runHook("teardown", hook)
		end
	end
	for i = #cleanups, 1, -1 do
		record("cleanup", invoke("cleanup", cleanups[i]))
	end
	base.status, base.evidence = statusFor(failures, runtimeSkipReason, missing), evidence
	base.durationMicros, base.skipReason = Model.micros(now() - started), runtimeSkipReason
	return base
end

return executeCase
