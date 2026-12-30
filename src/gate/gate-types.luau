--!strict

local Benchmark = require "../benchmark"
local Provenance = require "../core/provenance"
local Types = require "../core/types"

export type Kind = "tests" | "command" | "build" | "native" | "benchmark"
export type ExitClass = "passed" | "failed" | "deferred" | "unsupported"
export type ReportExpectation = { cases: { string }?, minimum: number?, exact: boolean? }
export type GateDraft = { id: string, producers: { ProducerDraft }, policy: PolicyDraft? }
export type Reuse = { report: unknown, reference: string, validatedBy: string, build: Provenance.Build? }
export type Task = { poll: () -> JobOutcome? }
export type Executor = { now: () -> number, wait: (seconds: number) -> (), start: (job: Job) -> Task }
export type Verdict = "release" | "deferred" | "selected" | "failed"
export type Log = { stdout: string, stderr: string, bytes: number, truncated: boolean, reference: string? }

export type Status =
	"passed"
	| "failed"
	| "timed_out"
	| "unsupported"
	| "deferred"
	| "blocked"
	| "not_run"
	| "not_selected"

type ProducerIdentity = {
	id: string,
	kind: Kind,
	tier: string?,
	why: string?,
	cwd: string?,
	report: ReportExpectation?,
	worker: string?,
	command: { string }?,
	sourceDeadlineSeconds: number?,
	cases: { string }?,
	benchmark: Benchmark.Spec?,
	collection: Benchmark.Collection?,
}

export type ProducerDraft = ProducerIdentity & {
	after: { string }?,
	tags: { string }?,
	requires: { string }?,
	deadlineSeconds: number?,
	exclusive: boolean?,
	argv: { string }?,
	exit: { [number]: ExitClass }?,
	env: { [string]: string }?,
	locators: { string }?,
	silent: { string }?,
	isolate: boolean?,
	workers: number?,
	args: { string }?,
}

type Work = {
	argv: { string },
	env: { [string]: string },
	locators: { string },
	args: { string },
	isolate: boolean,
	workers: number,
	deadlineSeconds: number,
}

export type Producer = ProducerIdentity & Work & {
	after: { string },
	tags: { string },
	requires: { string },
	exclusive: boolean,
	exit: { [number]: ExitClass },
	silent: { string },
}

export type PolicyDraft = {
	concurrency: number?,
	deadlineSeconds: number?,
	commandDeadlineSeconds: number?,
	failFast: boolean?,
	deferrals: { [string]: string }?,
	reuse: { string }?,
	requires: { string }?,
}

export type Policy = {
	concurrency: number,
	deadlineSeconds: number?,
	commandDeadlineSeconds: number,
	failFast: boolean,
	deferrals: { [string]: string },
	reuse: { string },
	requires: { string },
}

export type Gate = {
	schemaVersion: number,
	id: string,
	digest: string,
	producers: { Producer },
	policy: Policy,
	plan: Types.Plan,
}

export type Selection = {
	ids: { string }?,
	tiers: { string }?,
	tags: { string }?,
	cases: { string }?,
	nameContains: string?,
	sources: { string }?,
}

export type Job = Work & {
	id: string,
	kind: "tests" | "command" | "build" | "native",
	cwd: string?,
	worker: string?,
	command: { string }?,
	sourceDeadlineSeconds: number?,
	tiers: { string },
	cases: { string },
	runId: string,
	expectsReport: boolean,
}

export type JobOutcome = {
	started: boolean,
	exitcode: number,
	timedOut: boolean,
	stdout: string,
	stderr: string,
	report: unknown?,
	detail: string?,
	logReference: string?,
}

export type RunSettings = {
	build: Provenance.Build?,
	selection: Selection?,
	reuse: { [string]: Reuse }?,
	capabilities: { string }?,
	environment: { [string]: string }?,
	name: string?,
	logBytes: number?,
	pollSeconds: number?,
	observe: ((record: ProducerRecord) -> ())?,
	fixtures: { { name: string, acquire: () -> (), release: (() -> ())? } }?,
}
export type RunOptions = RunSettings & { runId: string }

export type ProducerRecord = {
	id: string,
	kind: Kind,
	tier: string?,
	why: string?,
	status: Status,
	selected: boolean,
	pulledByDependency: boolean,
	exitcode: number?,
	timedOut: boolean,
	durationMicros: number,
	detail: string?,
	log: Log?,
	reportAccounted: boolean,
	caseIds: { string },
	deselected: { string },
	reused: boolean,
	reuseReference: string?,
	deferral: string?,
	blockedBy: string?,
}

type Coverage = { complete: boolean, notSelected: { string }, skippedByTier: { string }, deselected: { string } }

export type Acceptance = Coverage & {
	verdict: Verdict,
	releasable: boolean,
	reasons: { string },
	passed: { string },
	failed: { string },
	deferred: { string },
	reused: { string },
}

export type Scope = Coverage & {
	label: string,
	ids: { string },
	tiers: { string },
	tags: { string },
	cases: { string },
	nameContains: string?,
	sources: { string },
	selected: { string },
}

export type Outcome = {
	schemaVersion: number,
	gate: string,
	digest: string,
	runId: string,
	build: Provenance.Build?,
	scope: Scope,
	execution: Types.ExecutionReport,
	producers: { ProducerRecord },
	acceptance: Acceptance,
}

return nil
