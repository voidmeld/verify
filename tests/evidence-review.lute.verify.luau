--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"
local fs = require "@std/fs"
local Core = require "../src/core"
local Evidence = require "../src/evidence"
local Store = require "../src/lute/evidence-store"
local Kit = require "./lib/evidence-fixture"
local build, produce, codes, checkpoint = Kit.build, Kit.produce, Kit.codes, Kit.checkpoint
local accepts, rejects, requirement, evidenceOf = Kit.accepts, Kit.rejects, Kit.requirement, Kit.evidenceOf
local BUILD, SEALED_AT, CHECKED_AT = Kit.BUILD, Kit.SEALED_AT, Kit.CHECKED_AT
type Overrides = {
	from: Core.EvidenceSubject?,
	directory: string?,
	maxAgeSeconds: number?,
	requireClean: boolean?,
	at: number?,
}

describe("evidence tamper and availability", function()
	it("rejects an artifact changed on disk by content, size or removal", function(_, caseContext)
		local root = temporary(caseContext, "verify-provenance-sink")
		local fixture = build(caseContext, { sink = Store.localDirectory(root .. "/store") })
		local reference = checkpoint(fixture.report, "client-1").artifacts[1].reference
		local original = fs.readFileToString(reference)
		fs.writeStringToFile(reference, string.rep("x", #original))
		rejects(fixture, "changed")
		fs.writeStringToFile(reference, original .. "!")
		rejects(fixture, "changed")
		fs.writeStringToFile(reference, original)
		accepts(fixture)
		fs.remove(reference)
		rejects(fixture, "unavailable")
	end)

	it("rejects a tampered or unavailable custom sink and never turns an outage green", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		local fixture = build(caseContext, { sink = memory })
		local reference = checkpoint(fixture.report, "client-2").artifacts[1].reference
		memory.blobs[reference] = "png-two\000bytez"
		rejects(fixture, "changed")
		memory.blobs[reference] = "png-two\000bytes"
		memory.available = false
		local result = Evidence.validate(fixture.report, fixture.policy)
		expect(result.ok):toEqual(false)
		expect(codes(result)):toEqual { "unavailable" }
		fixture.policy.store = {
			stat = function(): (Core.EvidenceStat?, string?)
				error "network down"
			end,
			get = function(): (string?, string?)
				error "network down"
			end,
		}
		rejects(fixture, "unavailable")
		fixture.policy.store = memory
		memory.available = true
		fixture.policy.hash = function(): string
			error "hash backend down"
		end
		rejects(fixture, "hash_failed")
	end)

	it("an unavailable sink at capture time seals nothing and cannot validate", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		memory.available = false
		local fixture = build(caseContext, { sink = memory })
		expect(#fixture.sealed):toEqual(4)
		expect(fixture.sealed[1].code):toEqual "sink_unavailable"
		memory.available = true
		rejects(fixture, "missing_identity")
	end)

	it("sealing reports unreadable references, a bad clock and a bad hash without sealing", function(_, caseContext)
		local root = temporary(caseContext, "verify-provenance-sink")
		local report = produce { ["client-1"] = root .. "/missing.png", ["client-2"] = "https://example.invalid/x.png" }
		local sink = Core.memorySink(Store.sha256)
		local sealed = Store.seal(report, { runId = "run-1", build = BUILD, device = "phone", sink = sink })
		expect(#sealed.issues):toEqual(4)
		expect(sealed.issues[1].code):toEqual "unreadable"
		expect(checkpoint(sealed.report, "client-1").artifacts[1].sha256):toEqual(nil)
		local files = { ["client-1"] = root .. "/one.png", ["client-2"] = root .. "/one.png" }
		fs.writeStringToFile(root .. "/one.png", "content")
		local clock = Store.seal(produce(files), {
			runId = "run-1",
			build = BUILD,
			device = "phone",
			sink = sink,
			now = constant(math.nan),
		})
		expect(clock.issues[1].code):toEqual "clock_invalid"
		local hashed = Evidence.seal(produce(files), {
			runId = "run-1",
			build = BUILD,
			device = "phone",
			sink = sink,
			now = function(): number
				return os.time()
			end,
			read = Store.readFile,
			hash = constant "not-a-digest",
		})
		expect(hashed.issues[1].code):toEqual "hash_failed"
	end)
end)

describe("review binding", function()
	it("a motion requirement rejects reviewed stills and requires a bound video", function(_, caseContext)
		local fixture = build(caseContext)
		requirement(fixture).mediaType = "video/mp4"
		rejects(fixture, "missing_observation")

		local video = build(caseContext, { mediaType = "video/mp4" })
		requirement(video).mediaType = "video/mp4"
		accepts(video)
		evidenceOf(video.report).reviews[1].judged = {}
		rejects(video, "review_unbound")
	end)

	it("a required review that was never recorded is rejected", function(_, caseContext)
		rejects(build(caseContext, { bind = false }), "missing_review")
	end)

	it("a review bound to another artifact is rejected", function(_, caseContext)
		local fixture = build(caseContext)
		local evidence = evidenceOf(fixture.report)
		evidence.reviews[1].judged = { Store.sha256 "something else" }
		rejects(fixture, "review_wrong_artifact")
		evidence.reviews[1].judged = { Store.sha256 "png-two\000bytes" }
		rejects(fixture, "review_wrong_artifact")
	end)

	it("a review naming no artifact is unbound and fails", function(_, caseContext)
		local fixture = build(caseContext)
		local evidence = evidenceOf(fixture.report)
		evidence.reviews[1].judged = {}
		rejects(fixture, "review_unbound")
		throws("judged", Evidence.bindReview, fixture.report, {
			caseId = fixture.report.results[1].id,
			actor = "client-1",
			checkpoint = "view",
			kind = "visual",
			judged = {},
		})
	end)

	it("changing a judged artifact after review invalidates the review and the evidence", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		local fixture = build(caseContext, { sink = memory })
		accepts(fixture)
		memory.blobs[checkpoint(fixture.report, "client-1").artifacts[1].reference] = "repainted"
		local result = Evidence.validate(fixture.report, fixture.policy)
		expect(result.ok):toEqual(false)
		expect(codes(result)):toContain "changed"
	end)

	it("a review of the wrong kind, rejected status or absent artifact kind fails", function(_, caseContext)
		local fixture = build(caseContext)
		local evidence = evidenceOf(fixture.report)
		local function review(kind: Core.ReviewKind)
			for _, recorded in evidence.reviews do
				recorded.kind = kind
			end
		end
		local audio: { Core.ReviewKind } = { "audio" }
		requirement(fixture).reviews = audio
		rejects(fixture, "missing_review")
		review "audio"
		rejects(fixture, "missing_observation")
		local visual: { Core.ReviewKind } = { "visual" }
		requirement(fixture).reviews = visual
		review "visual"
		local first = evidence.reviews[1]
		first.judgment = { status = "failed", reviewer = first.judgment.reviewer, detail = first.judgment.detail }
		rejects(fixture, "review_not_passed")
	end)

	it("metadata alone is not a review", function(_, caseContext)
		local fixture = build(caseContext, { bind = false })
		local evidence = evidenceOf(fixture.report)
		expect(#evidence.reviews):toEqual(2)
		expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(false)
		requirement(fixture).reviews = nil
		accepts(fixture)
	end)
end)

describe("local directory sink", function()
	it("refuses mismatched identities, outside references and divergent content", function(_, caseContext)
		local root = temporary(caseContext, "verify-provenance-sink")
		local sink = Store.localDirectory(root .. "/store")
		local digest = Store.sha256 "bytes"
		local meta: Core.EvidenceMeta = { name = "shot.png", mediaType = "image/png", sha256 = digest, size = 5 }
		local reference = sink.put({ kind = "bytes", bytes = "bytes" }, meta)
		assert(reference)
		expect((sink.put({ kind = "bytes", bytes = "bytes" }, meta))):toEqual(reference)
		local refused, reason = sink.put({ kind = "bytes", bytes = "other" }, meta)
		expect(refused):toEqual(nil)
		expect(reason):toContain "declared identity"
		expect((sink.get(root .. "/store/../outside"))):toEqual(nil)
		expect((sink.stat "/etc/hosts")):toEqual(nil)
		expect((assert(sink.stat(reference))).size):toEqual(5)
		fs.writeStringToFile(root .. "/source.png", "bytes")
		expect((sink.put({ kind = "path", path = root .. "/source.png" }, meta))):toEqual(reference)
		fs.writeStringToFile(reference, "xxxxx")
		local divergent, why = sink.put({ kind = "bytes", bytes = "bytes" }, meta)
		expect(divergent):toEqual(nil)
		expect(why):toContain "different artifact"
	end)
end)

describe("sealing and validating straight from an outcome", function()
	local SUBJECT: Core.EvidenceSubject = { runId = "run-9", build = BUILD }

	local function sealed(caseContext: Core.Context, subject: Core.EvidenceSubject): (Core.Report, string)
		local root = temporary(caseContext, "verify-provenance-outcome")
		fs.writeStringToFile(root .. "/one.png", "png-one\000bytes")
		fs.writeStringToFile(root .. "/two.png", "png-two\000bytes")
		local original = produce { ["client-1"] = root .. "/one.png", ["client-2"] = root .. "/two.png" }
		local result = Store.seal(original, {
			from = subject,
			device = "phone",
			directory = root .. "/store",
			now = constant(SEALED_AT),
		})
		expect(#result.issues):toEqual(0)
		return result.report, root .. "/store"
	end

	local function required(report: Core.Report): { Evidence.Requirement }
		return {
			{
				caseId = report.results[1].id,
				actors = { "client-1", "client-2" },
				checkpoints = { "view" },
				devices = { "phone" },
				mediaType = "image/png",
			},
		}
	end

	local function validate(report: Core.Report, store: string, overrides: Overrides?): Evidence.Result
		local options: Overrides = overrides or {}
		return Store.validate(report, {
			from = options.from or SUBJECT,
			directory = options.directory or store,
			required = required(report),
			maxAgeSeconds = options.maxAgeSeconds,
			requireClean = options.requireClean,
			now = constant(options.at or CHECKED_AT),
		})
	end

	it("binds run, build, case and artifact from the outcome and validates with defaults", function(_, caseContext)
		local report, store = sealed(caseContext, SUBJECT)
		local provenance = assert(evidenceOf(report).checkpoints[1].artifacts[1].provenance)
		expect(provenance.runId):toEqual "run-9"
		expect(provenance.build.digest):toEqual "build-1"
		expect(provenance.caseId):toEqual(report.results[1].id)
		local result = validate(report, store)
		expect(result.ok):toEqual(true)
		expect(result.verified):toEqual(2)
	end)

	it("refuses another build, a dirty build, stale evidence and a missing store by default", function(_, caseContext)
		local report, store = sealed(caseContext, SUBJECT)
		local function subject(digest: string, clean: boolean): Core.EvidenceSubject
			return { runId = "run-9", build = { commit = "c0ffee", tree = "7ee", clean = clean, digest = digest } }
		end
		expect(codes(validate(report, store, { from = subject("build-2", true) }))):toContain "build_mismatch"
		local otherRun: Core.EvidenceSubject = { runId = "run-10", build = BUILD }
		expect(codes(validate(report, store, { from = otherRun }))):toContain "wrong_run"
		expect(codes(validate(report, store, { at = SEALED_AT + 7200 }))):toContain "stale"
		expect(validate(report, store, { at = SEALED_AT + 7200, maxAgeSeconds = 86400 }).ok):toEqual(true)
		expect(codes(validate(report, store, { directory = store .. "-elsewhere" }))):toContain "unavailable"
		local dirty = subject("build-1", false)
		local dirtyReport, dirtyStore = sealed(caseContext, dirty)
		expect(codes(validate(dirtyReport, dirtyStore, { from = dirty }))):toContain "build_dirty"
		expect(validate(dirtyReport, dirtyStore, { from = dirty, requireClean = false }).ok):toEqual(true)
	end)
	it("needs a build from somewhere and never defaults an empty requirement", function(_, caseContext)
		local report, store = sealed(caseContext, SUBJECT)
		expect(function()
			Store.validate(report, { from = { runId = "run-9" }, directory = store, required = required(report) })
		end):toThrow "expected build"
		expect(function()
			Store.seal(report, { from = { runId = "run-9" }, device = "phone", directory = store })
		end):toThrow "needs the build"
		expect(function()
			Store.validate(report, { from = SUBJECT, directory = store, required = {} })
		end):toThrow "required coverage"
	end)
end)

return nil
