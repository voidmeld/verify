--!strict

local Schema = require "./schema"

export type RunStatus = "completed" | "failed" | "timed_out" | "unsupported" | "blocked" | "provision_failed"
export type CaseOutcome = { id: string, status: string, detail: string? }
export type CheckResult = {
	id: string,
	check: string,
	device: string?,
	kind: string,
	required: boolean,
	status: string,
	passed: boolean,
	seconds: number?,
	detail: string?,
	cases: { CaseOutcome },
	scores: { [string]: number },
}
export type Capture = { device: string, label: string, path: string, sha256: string, size: number }
export type Audit = { device: string?, score: number, path: string, rules: { [string]: number } }
export type Activity = {
	turns: number,
	messages: number,
	subagentMessages: number,
	costUsd: number?,
	apiSeconds: number?,
	startupSeconds: number?,
	toolSeconds: number?,
	turnLatencies: { number },
	turnIntervals: { number },
	toolCalls: number,
	toolErrors: number,
	permissionDenials: number,
}
export type Metrics = Activity & {
	inputTokens: number,
	cacheCreationTokens: number,
	cacheReadTokens: number,
	outputTokens: number,
	totalTokens: number,
	wallSeconds: number,
	agentSeconds: number?,
}
export type Session = {
	model: string?,
	session: string?,
	version: string?,
	finish: string?,
	usageSource: string,
	tools: { string },
	mcpServers: { { name: string, status: string } },
	result: string?,
	malformed: number,
}
export type RunResult = {
	schemaVersion: number,
	id: string,
	digest: string,
	suite: string,
	task: string,
	tier: string,
	arm: string,
	agent: string,
	adapter: string,
	model: string?,
	seed: number,
	order: number,
	parent: string?,
	status: RunStatus,
	detail: string?,
	passed: boolean,
	checksPassed: boolean,
	exceeded: { string },
	metrics: Metrics,
	session: Session,
	checks: { CheckResult },
	scores: { [string]: number },
	audits: { Audit },
	captures: { Capture },
	timeToPassSeconds: number?,
	startedAt: number,
	finishedAt: number,
	directory: string,
}
export type IndexEntry = {
	id: string,
	path: string,
	task: string,
	arm: string,
	agent: string,
	seed: number,
	status: RunStatus,
	passed: boolean,
	reused: boolean,
}
export type Index = { schemaVersion: number, suite: string, runs: { IndexEntry } }

local SCHEMA_VERSION = 1
local STATUSES: { [string]: RunStatus } = {
	completed = "completed",
	failed = "failed",
	timed_out = "timed_out",
	unsupported = "unsupported",
	blocked = "blocked",
	provision_failed = "provision_failed",
}
local S = Schema
local str, optStr, num, optNum, flag = S.text, S.optionalText, S.number, S.optionalNumber, S.flag

local function numbers(v: unknown, label: string): { number }
	local out: { number } = {}
	for i, item in S.list(v, label) do
		out[i] = num(item, ("%s[%d]"):format(label, i), 0)
	end
	return out
end
local function decode(value: unknown): RunResult
	local raw = S.record(value, "result")
	S.expect(raw.schemaVersion == SCHEMA_VERSION, "result.schemaVersion", ("must be %d"):format(SCHEMA_VERSION))
	local m, s = S.record(raw.metrics, "result.metrics"), S.optRecord(raw.session, "result.session")
	local function mc(k: string): number
		return num(m[k], "result.metrics." .. k, 0)
	end
	local function mo(k: string): number?
		return optNum(m[k], "result.metrics." .. k, 0)
	end
	local function t(k: string): string
		return str(raw[k], "result." .. k)
	end
	return {
		schemaVersion = SCHEMA_VERSION,
		id = t "id",
		digest = t "digest",
		suite = t "suite",
		task = t "task",
		tier = t "tier",
		arm = t "arm",
		agent = t "agent",
		adapter = t "adapter",
		model = optStr(raw.model, "result.model"),
		seed = num(raw.seed, "result.seed", 0, true),
		order = num(raw.order, "result.order", 0, true),
		parent = optStr(raw.parent, "result.parent"),
		status = S.enum(raw.status, "result.status", STATUSES, "is not a run status"),
		detail = S.textOf(raw.detail),
		passed = flag(raw.passed, "result.passed", false),
		checksPassed = flag(raw.checksPassed, "result.checksPassed", false),
		exceeded = S.texts(raw.exceeded, "result.exceeded"),
		metrics = {
			turns = mc "turns",
			messages = mc "messages",
			subagentMessages = mc "subagentMessages",
			inputTokens = mc "inputTokens",
			cacheCreationTokens = mc "cacheCreationTokens",
			cacheReadTokens = mc "cacheReadTokens",
			outputTokens = mc "outputTokens",
			totalTokens = mc "totalTokens",
			costUsd = mo "costUsd",
			wallSeconds = mc "wallSeconds",
			agentSeconds = mo "agentSeconds",
			apiSeconds = mo "apiSeconds",
			toolSeconds = mo "toolSeconds",
			startupSeconds = mo "startupSeconds",
			turnLatencies = numbers(m.turnLatencies, "result.metrics.turnLatencies"),
			turnIntervals = numbers(m.turnIntervals, "result.metrics.turnIntervals"),
			toolCalls = mc "toolCalls",
			toolErrors = mc "toolErrors",
			permissionDenials = mc "permissionDenials",
		},
		session = {
			model = optStr(s.model, "result.session.model"),
			session = optStr(s.session, "result.session.session"),
			version = optStr(s.version, "result.session.version"),
			finish = optStr(s.finish, "result.session.finish"),
			usageSource = optStr(s.usageSource, "result.session.usageSource") or "none",
			tools = S.texts(s.tools, "result.session.tools"),
			mcpServers = S.each(
				s.mcpServers,
				"result.session.mcpServers",
				nil,
				function(e): { name: string, status: string }
					return { name = str(e.name, "result.session.mcpServers.name"), status = S.textOf(e.status) or "" }
				end
			),
			result = S.textOf(s.result),
			malformed = optNum(s.malformed, "result.session.malformed", 0) or 0,
		},
		checks = S.each(raw.checks, "result.checks", nil, function(e, w): CheckResult
			return {
				id = str(e.id, w .. ".id"),
				check = str(e.check, w .. ".check"),
				device = optStr(e.device, w .. ".device"),
				kind = str(e.kind, w .. ".kind"),
				required = flag(e.required, w .. ".required", true),
				status = str(e.status, w .. ".status"),
				passed = flag(e.passed, w .. ".passed", false),
				seconds = optNum(e.seconds, w .. ".seconds", 0),
				detail = S.textOf(e.detail),
				cases = S.each(e.cases, w .. ".cases", nil, function(c, cw): CaseOutcome
					return {
						id = str(c.id, cw .. ".id"),
						status = str(c.status, cw .. ".status"),
						detail = optStr(c.detail, cw .. ".detail"),
					}
				end),
				scores = S.scores(e.scores, w .. ".scores"),
			}
		end),
		scores = S.scores(raw.scores, "result.scores"),
		audits = S.each(raw.audits, "result.audits", nil, function(e, w): Audit
			return {
				device = optStr(e.device, w .. ".device"),
				score = num(e.score, w .. ".score", 0),
				path = str(e.path, w .. ".path"),
				rules = S.scores(e.rules, w .. ".rules"),
			}
		end),
		captures = S.each(raw.captures, "result.captures", nil, function(e, w): Capture
			return {
				device = str(e.device, w .. ".device"),
				label = str(e.label, w .. ".label"),
				path = str(e.path, w .. ".path"),
				sha256 = str(e.sha256, w .. ".sha256"),
				size = num(e.size, w .. ".size", 0, true),
			}
		end),
		timeToPassSeconds = optNum(raw.timeToPassSeconds, "result.timeToPassSeconds", 0),
		startedAt = num(raw.startedAt, "result.startedAt"),
		finishedAt = num(raw.finishedAt, "result.finishedAt"),
		directory = t "directory",
	}
end

return { SCHEMA_VERSION = SCHEMA_VERSION, decode = decode }
