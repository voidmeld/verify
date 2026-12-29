--!strict

local Core = require "../core"
local Provenance = require "../core/provenance"
local Checks = require "../scenario/checks"
local RunRecord = require "../scenario/run-record"
local Scope = require "./scenario-scope"
local Session = require "./scenario-session"
local Attach = require "./studio-attach"
local Checkpoints = require "./studio-checkpoints"
local Play = require "./studio-play"
local Receipt = require "./studio-receipt"
local Viewport = require "./studio-viewport"

export type Item = {
	runId: string,
	scenarioId: string,
	actor: string?,
	case: Receipt.Values?,
	requiredImages: { read [number]: string }?,
	requireClips: boolean?,
	checks: Checks.Declared?,
	prepare: (directory: string) -> Checkpoints.Options,
	start: string,
	reset: string,
	judge: (Checkpoints.Outcome, string) -> Receipt.Judgment,
}
export type Options = {
	attach: Attach.Options,
	reconnect: ((string) -> Attach.Options)?,
	place: Session.Place,
	lock: Session.Lock?,
	root: string,
	viewport: Viewport.Viewport?,
	arm: string?,
	reset: string?,
	install: (Attach.Session) -> Core.EvidenceBuild,
	scenarios: { read [number]: Item },
}
export type Entry = { runId: string, scenarioId: string, ok: boolean, receipt: Receipt.Receipt?, detail: string? }
export type Result = { ok: boolean, entries: { Entry } }
type Pending = {
	identity: Receipt.Identity,
	item: Item,
	elapsed: number,
	stage: Receipt.Stage,
	settings: Checkpoints.Options?,
	outcome: Checkpoints.Outcome?,
	problem: string?,
}
type Group = {
	previous: string?,
	session: Attach.Session?,
	stop: ((Play.Result) -> ())?,
	build: Core.EvidenceBuild?,
	pending: { Pending },
}

local function boot(options: Options, group: Group, pending: Pending): Attach.Session
	pending.stage = "attach"
	local attach = if group.previous and options.reconnect then options.reconnect(group.previous) else options.attach
	assert(attach.mode ~= "play", "batch recovery requires Edit")
	local session = Session.connect(attach)
	group.session = session
	Session.verifyPlace(session, options.place)
	pending.stage = "prepare"
	group.build = Provenance.copyBuild(options.install(session), "scenario build")
	Session.checkLock(options.lock)
	local play = Play.new(session, options)
	group.stop = play.stop
	local state: Play.Result = { status = "faulted", warnings = {}, stopped = false, reset = false }
	assert(play.start(state), state.detail or "Play failed")
	for _, context in { "Server", "Client" } do
		local ready = session.ready(context, 30)
		assert(ready.ok, ready.detail or context .. " unavailable")
	end
	return session
end

local function drive(options: Options, group: Group, p: Pending): boolean
	Session.checkLock(options.lock)
	local session = group.session or boot(options, group, p)
	p.stage = "prepare"
	local item, dir = p.item, p.identity.directory
	local settings = table.clone(item.prepare(dir))
	assert(not settings.arm and not settings.reset and not settings.viewport, "batch owns Edit and viewport")
	settings.directory = dir .. "/frames"
	settings.viewport = options.viewport
	p.settings = settings
	p.stage = "drive"
	Session.checkLock(options.lock)
	local context = settings.context or "Client"
	assert(context == "Client" or context == "Server", "batch requires a Play context")
	local finish = Scope.open(session, item.runId, options.viewport)
	local ran, problem = pcall(function()
		assert(
			Scope.command(session, context, item.start) == "started|" .. item.runId,
			"scenario start not acknowledged"
		)
		p.outcome = Checkpoints.inPlay(session, settings)
	end)
	local reset, reason = pcall(function()
		assert(Scope.command(session, context, item.reset) == "reset|" .. item.runId, "scenario reset not acknowledged")
	end)
	local console = finish()
	assert(ran, tostring(problem))
	local outcome = assert(p.outcome)
	outcome.console = console
	outcome.reset = reset
	assert(reset, tostring(reason))
	Session.checkLock(options.lock)
	if outcome.status ~= "done" or #outcome.warnings > 0 then
		return false
	end
	for _, obs in outcome.observations do
		if obs.status ~= "read" then
			return false
		end
	end
	return true
end

local function seal(p: Pending, group: Group, state: Play.Result, cleanup: Attach.Cleanup): Receipt.Receipt
	local identity, item, outcome = p.identity, p.item, p.outcome
	if outcome and p.settings then
		outcome.stopped = state.stopped
		outcome.reset = outcome.reset and state.reset
		if p.problem or state.detail then
			outcome.status, outcome.detail = "faulted", p.problem or state.detail
		end
		p.stage = "receipt"
		local ok, receipt = pcall(Receipt.write, {
			directory = identity.directory,
			runId = identity.runId,
			scenarioId = identity.scenarioId,
			build = assert(group.build),
			studioId = assert(group.session).studio.id,
			settings = p.settings,
			cleanup = table.clone(cleanup),
			elapsedSeconds = p.elapsed,
			actor = item.actor or p.settings.context or "Client",
			device = identity.device,
			case = item.case,
			requiredImages = item.requiredImages,
			requireClips = item.requireClips,
			checks = item.checks,
			judge = item.judge,
		}, outcome)
		if ok then
			return receipt
		end
		p.problem = tostring(receipt)
	end
	return Receipt.stopped(identity, {
		stage = p.stage,
		detail = p.problem or "batch interrupted",
		elapsedSeconds = p.elapsed,
		outcome = outcome,
		cleanup = cleanup,
	})
end

local function close(group: Group, result: Result, options: Options): Group
	local state: Play.Result = { status = "done", warnings = {}, stopped = false, reset = false }
	if group.stop then
		group.stop(state)
	end
	local cleanup: Attach.Cleanup = { acknowledged = false, restored = false, mode = "edit" }
	if group.session then
		cleanup = group.session.close()
	end
	local held, problem = pcall(Session.checkLock, options.lock)
	if not held then
		state.detail = tostring(problem)
	end
	for _, p in group.pending do
		local entry: Entry = { runId = p.item.runId, scenarioId = p.item.scenarioId, ok = false }
		local saved, receipt = pcall(seal, p, group, state, cleanup)
		if saved then
			entry.receipt = receipt
			entry.ok = RunRecord.passed(receipt)
			entry.detail = receipt.detail or RunRecord.refusal(receipt)
		else
			entry.detail = tostring(receipt)
		end
		table.insert(result.entries, entry)
		result.ok = result.ok and entry.ok
	end
	return {
		pending = {},
		previous = if group.session then group.session.studio.id else group.previous or options.attach.studioId,
	}
end

local function run(options: Options): Result
	assert(options.root ~= "" and #options.scenarios > 0, "batch needs a root and scenarios")
	assert(options.attach.mode ~= "play", "batch starts in Edit")
	local ids: { [string]: boolean } = {}
	for _, item in options.scenarios do
		local key = string.lower(item.runId)
		assert(key:match "^[%w_%-][%w_.%-]*$" and not ids[key], "batch needs distinct plain run ids")
		ids[key] = true
		assert(
			item.scenarioId ~= "" and item.actor ~= "" and item.start:match "%S" and item.reset:match "%S",
			"batch requires scenario identity, start and reset"
		)
		if item.checks then
			Session.checkDeclared(item.checks, "scenario checks")
		end
	end
	local result: Result = { ok = true, entries = {} }
	local group: Group = { pending = {} }
	for index, item in options.scenarios do
		local identity: Receipt.Identity = {
			directory = options.root .. "/" .. item.runId,
			runId = item.runId,
			scenarioId = item.scenarioId,
			device = if options.viewport then options.viewport.name else nil,
			case = item.case,
			checks = item.checks,
		}
		local reserved, started = pcall(Session.reserve, options.root, identity)
		if not reserved then
			group = close(group, result, options)
			result.ok = false
			table.insert(
				result.entries,
				{ runId = item.runId, scenarioId = item.scenarioId, ok = false, detail = tostring(started) }
			)
			continue
		end
		local p: Pending = { identity = identity, item = item, elapsed = 0, stage = "lock" }
		table.insert(group.pending, p)
		local ok, reuse = pcall(drive, options, group, p)
		p.elapsed = os.clock() - started
		if not ok then
			p.problem = tostring(reuse)
		end
		if not ok or not reuse or index == #options.scenarios then
			group = close(group, result, options)
		end
	end
	return result
end
return { run = run }
