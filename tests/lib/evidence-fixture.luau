--!strict

local Test = require "../harness"

local expect = Test.expect
local Brief = require "../brief"
local temporary = require "../temporary"
local fs = require "@std/fs"
local Core = require "../../src/core"
local Types = require "../../src/core/types"
local Evidence = require "../../src/evidence"
local Store = require "../../src/lute/evidence-store"

local BUILD: Core.EvidenceBuild = { commit = "c0ffee", tree = "7ee", clean = true, digest = "build-1" }
local SEALED_AT = 1000
local CHECKED_AT = 1010

export type Fixture = {
	root: string,
	report: Core.Report,
	sink: Core.EvidenceSink,
	policy: Evidence.Policy,
	sealed: { Evidence.SealIssue },
}

export type Setup = {
	mediaType: string?,
	build: Core.EvidenceBuild?,
	device: string?,
	sink: Core.EvidenceSink?,
	bind: boolean?,
	sealedAt: number?,
	checkedAt: number?,
}

local function host(
	capabilities: { string },
	capture: (actor: string, name: string) -> { Core.Artifact }
): Core.CaseHost
	return {
		name = "fixture",
		capabilities = capabilities,
		environment = {},
		now = os.clock,
		invoke = Brief.constant(nil),
		capture = capture,
	}
end

local function produce(files: { [string]: string }, mediaType: string?): Core.Report
	local harness = Core.createHarness { now = os.clock }
	harness:case("flow", function(context)
		context:checkpoint("client-1", "view")
		context:judge("client-1", "view", "readable")
		context:checkpoint("client-2", "view")
		context:judge("client-2", "view", "readable")
	end)
	return harness:run {
		executor = "fixture",
		capabilities = { "capture", "judgment" },
		bind = function(): Core.CaseHost
			local bound = host({ "capture", "judgment" }, function(actor: string): { Core.Artifact }
				return { { name = "view", reference = files[actor], mediaType = mediaType or "image/png" } }
			end)
			bound.judge = function(): Types.Judgment
				return { status = "passed", reviewer = "reviewer-1", detail = "looks right" }
			end
			return bound
		end,
	}
end

local function build(caseContext: Core.Context, setup: Setup?): Fixture
	local options: Setup = setup or {}
	local root = temporary(caseContext, "verify-provenance-tests")
	local extension = if options.mediaType == "video/mp4" then "mp4" else "png"
	local files: { [string]: string } = {}
	local judged: { [string]: string } = {}
	for index, name in { "one", "two" } do
		local actor = "client-" .. index
		files[actor] = root .. "/" .. name .. "." .. extension
		judged[actor] = extension .. "-" .. name .. "\000bytes"
		fs.writeStringToFile(files[actor], judged[actor])
	end
	local original = produce(files, options.mediaType)
	local sink = options.sink or Core.memorySink(Store.sha256)
	local sealed = Store.seal(original, {
		runId = "run-1",
		build = options.build or BUILD,
		device = options.device or "phone",
		sink = sink,
		now = Brief.constant(options.sealedAt or SEALED_AT),
	})
	local report = sealed.report
	if options.bind ~= false then
		for actor, bytes in judged do
			report = Evidence.bindReview(report, {
				caseId = report.results[1].id,
				actor = actor,
				checkpoint = "view",
				kind = "visual",
				judged = { Store.sha256(bytes) },
			})
		end
	end
	local visual: { Core.ReviewKind } = { "visual" }
	return {
		root = root,
		report = report,
		sink = sink,
		sealed = sealed.issues,
		policy = {
			runId = "run-1",
			build = { digest = "build-1", commit = "c0ffee", tree = "7ee", requireClean = true },
			now = Brief.constant(options.checkedAt or CHECKED_AT),
			maxAgeSeconds = 60,
			maxSkewSeconds = 5,
			required = {
				{
					caseId = report.results[1].id,
					actors = { "client-1", "client-2" },
					checkpoints = { "view" },
					devices = { options.device or "phone" },
					mediaType = "image/png",
					reviews = visual,
				},
			},
			store = sink,
			hash = Store.sha256,
		},
	}
end

local function codes(result: Evidence.Result): { string }
	local found: { string } = {}
	for _, issue in result.issues do
		if not table.find(found, issue.code) then
			table.insert(found, issue.code)
		end
	end
	table.sort(found)
	return found
end

local function rejects(fixture: Fixture, code: string)
	local result = Evidence.validate(fixture.report, fixture.policy)
	expect(result.ok):toEqual(false)
	expect(codes(result)):toContain(code)
end

local function accepts(fixture: Fixture)
	expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(true)
end

local function requirement(fixture: Fixture): Evidence.Requirement
	return fixture.policy.required[1]
end

local function evidenceOf(report: Core.Report): Types.Evidence
	return assert(report.results[1].evidence)
end

local function checkpoint(report: Core.Report, actor: string): Core.Checkpoint
	for _, candidate in evidenceOf(report).checkpoints do
		if candidate.actor == actor then
			return candidate
		end
	end
	error "no checkpoint"
end

return {
	BUILD = BUILD,
	SEALED_AT = SEALED_AT,
	CHECKED_AT = CHECKED_AT,
	accepts = accepts,
	build = build,
	checkpoint = checkpoint,
	codes = codes,
	evidenceOf = evidenceOf,
	host = host,
	produce = produce,
	rejects = rejects,
	requirement = requirement,
}
