--!strict
local Capability = require "./capability"
local Harness = require "./harness"
local ReportModel = require "./report"
local Types = require "./types"
local Operations = require "./operations"
local Shape = require "./shape"

type Report = Types.Report
type Selection = Harness.Selection

export type Surface = { [string]: unknown }
export type SurfaceFactory<S = Surface> = (harness: Harness.Harness) -> S
export type DefaultOptions = {
	executor: string,
	bind: ((Harness.Context) -> Operations.Host)?,
	cancelled: (() -> boolean)?,
	environment: { [string]: string },
	capabilities: { string }?,
	now: (() -> number)?,
	prefixCaseIds: boolean?,
	selection: Selection?,
}
export type ProvidedOptions<S> = DefaultOptions & { surface: SurfaceFactory<S> }
export type Session<S = Harness.Harness> = {
	open: (self: Session<S>, source: string) -> (),
	close: (self: Session<S>) -> (),
	current: (self: Session<S>) -> S,
	active: (self: Session<S>) -> S,
	harness: (self: Session<S>) -> Harness.Harness,
	adoptReport: (self: Session<S>, source: string, report: Report) -> (),
	sourceReport: (
		self: Session<S>,
		id: string,
		source: string,
		status: "failed" | "skipped",
		detail: string
	) -> Report,
	setSelection: (self: Session<S>, selection: Selection?) -> (),
	run: (self: Session<S>) -> Report,
	reset: (self: Session<S>) -> (),
}
type Registered<S> = { source: string, harness: Harness.Harness, surface: S, report: nil }
type Entry<S> = Registered<S> | { source: string, harness: nil, surface: nil, report: Report }

local ensure = Shape.ensure
local function zeroClock(): number
	return 0
end
local function stamp(rep: Report, src: string): Report
	for _, r in rep.results do
		if r.source == nil then
			r.source = src
		end
	end
	return rep
end

local function createSurface<S>(opts: ProvidedOptions<S>): Session<S>
	ensure(type(opts) == "table" and opts.executor ~= "", "a session needs a non-empty executor")
	local exec, env = opts.executor, opts.environment
	local caps = Capability.sorted(opts.capabilities, "session capabilities")
	local now, build, prefix = opts.now or zeroClock, opts.surface, opts.prefixCaseIds == true
	local stack: { Registered<S> }, pending: { Entry<S> } = {}, {}
	local running: Entry<S>?, runInProgress, sel: Selection? = nil, false, opts.selection

	local function reg(): Registered<S>
		return stack[#stack] or error("a verification source registered outside an open session source", 3)
	end
	local function runQueued(queued: { Entry<S> }): Report
		local reports: { Report } = {}
		local settings: Harness.RunOptions = {
			executor = exec,
			capabilities = caps,
			environment = env,
			selection = sel,
			bind = opts.bind,
			cancelled = opts.cancelled,
		}
		for i, e in queued do
			if e.report ~= nil then
				reports[i] = stamp(e.report, e.source)
				continue
			end
			running = e
			local h = assert(e.harness)
			local ok, prod = pcall(h.run, h, settings)
			running = nil
			if not ok then
				error(prod, 0)
			end
			reports[i] = stamp(prod, e.source)
		end
		return ReportModel.merge(reports, exec, env)
	end

	return {
		current = function(_: Session<S>): S
			return reg().surface
		end,
		active = function(_: Session<S>): S
			if running ~= nil then
				local s = running.surface
				assert(s ~= nil)
				return s
			end
			return reg().surface
		end,
		harness = function(_: Session<S>): Harness.Harness
			return reg().harness
		end,
		open = function(_: Session<S>, src: string)
			ensure(src ~= "", "a session source must not be empty")
			local h = Harness.createHarness { now = now, source = src, prefixIds = prefix }
			stack[#stack + 1] = { source = src, harness = h, surface = build(h), report = nil }
		end,
		close = function(_: Session<S>)
			local e = table.remove(stack)
			ensure(e ~= nil, "close with no open session source")
			assert(e ~= nil)
			pending[#pending + 1] = e
		end,
		sourceReport = function(
			_: Session<S>,
			id: string,
			src: string,
			status: "failed" | "skipped",
			detail: string
		): Report
			return Harness.syntheticReport {
				executor = exec,
				environment = env,
				capabilities = caps,
				id = id,
				source = src,
				name = src,
				status = status,
				phase = if status == "failed" then "load" else nil,
				message = if status == "failed" then detail else nil,
				skipReason = if status == "skipped" then detail else nil,
			}
		end,
		adoptReport = function(_: Session<S>, src: string, rep: Report)
			pending[#pending + 1] = { source = src, harness = nil, surface = nil, report = rep }
		end,
		setSelection = function(_: Session<S>, v: Selection?)
			sel = v
		end,
		run = function(_: Session<S>): Report
			ensure(not runInProgress, "a session run is already in progress")
			runInProgress = true
			local ok, prod = pcall(runQueued, table.clone(pending))
			running, runInProgress = nil, false
			if not ok then
				error(prod, 0)
			end
			return prod
		end,
		reset = function(_: Session<S>)
			ensure(not runInProgress, "a session cannot be reset while its run is in progress")
			table.clear(stack)
			table.clear(pending)
			running = nil
		end,
	}
end

local function create(opts: DefaultOptions): Session<Harness.Harness>
	return createSurface {
		executor = opts.executor,
		bind = opts.bind,
		cancelled = opts.cancelled,
		environment = opts.environment,
		capabilities = opts.capabilities,
		now = opts.now,
		prefixCaseIds = opts.prefixCaseIds,
		selection = opts.selection,
		surface = function(h: Harness.Harness): Harness.Harness
			return h
		end,
	}
end

return { create = create, createSurface = createSurface }
