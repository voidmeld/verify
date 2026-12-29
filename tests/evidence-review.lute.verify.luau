--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"
local fs = require "@std/fs"
local Core = require "../src/core"
local Evidence = require "../src/evidence"
local Store = require "../src/lute/evidence-store"
local Kit = require "./lib/evidence-fixture"
type Fixture = Kit.Fixture
type Setup = Kit.Setup
local build, produce, codes, rejects, checkpoint = Kit.build, Kit.produce, Kit.codes, Kit.rejects, Kit.checkpoint
local BUILD: Core.EvidenceBuild = { commit = "c0ffee", tree = "7ee", clean = true, digest = "build-1" }
local SEALED_AT = 1000
local CHECKED_AT = 1010

type Overrides = { from: Core.EvidenceSubject?, directory: string?, maxAgeSeconds: number?, at: number? }

local function requirement(fixture: Fixture): Evidence.Requirement
	return fixture.policy.required[1]
end

describe("evidence tamper and availability", function()
	it("rejects an artifact changed on disk by content, size or removal", function(_, caseContext)
		local root = temporary(caseContext, "verify-provenance-sink")
		local fixture = build(caseContext, { sink = Store.localDirectory(root .. "/store") })
		local reference = checkpoint(fixture.report, "client-1").artifacts[1].reference
		local original = fs.readFileToString(reference)
		fs.writeStringToFile(reference, string.rep("x", #original))
		rejects(caseContext, fixture, "changed")
		fs.writeStringToFile(reference, original .. "!")
		rejects(caseContext, fixture, "changed")
		fs.writeStringToFile(reference, original)
		expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(true)
		fs.remove(reference)
		rejects(caseContext, fixture, "unavailable")
	end)

	it("rejects a tampered or unavailable custom sink and never turns an outage green", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		local fixture = build(caseContext, { sink = memory })
		local reference = checkpoint(fixture.report, "client-2").artifacts[1].reference
		memory.blobs[reference] = "png-two\000bytez"
		rejects(caseContext, fixture, "changed")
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
		rejects(caseContext, fixture, "unavailable")
		fixture.policy.store = memory
		memory.available = true
		fixture.policy.hash = function(): string
			error "hash backend down"
		end
		rejects(caseContext, fixture, "hash_failed")
	end)

	it("an unavailable sink at capture time seals nothing and cannot validate", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		memory.available = false
		local fixture = build(caseContext, { sink = memory })
		expect(#fixture.sealed):toEqual(4)
		expect(fixture.sealed[1].code):toEqual "sink_unavailable"
		memory.available = true
		rejects(caseContext, fixture, "missing_identity")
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
			now = function()
				return math.nan
			end,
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
			hash = function(): string
				return "not-a-digest"
			end,
		})
		expect(hashed.issues[1].code):toEqual "hash_failed"
	end)
end)

describe("review binding", function()
	it("a motion requirement rejects reviewed stills and requires a bound video", function(_, caseContext)
		local fixture = build(caseContext)
		requirement(fixture).mediaType = "video/mp4"
		rejects(caseContext, fixture, "missing_observation")

		local video = build(caseContext, { mediaType = "video/mp4" })
		requirement(video).mediaType = "video/mp4"
		expect(Evidence.validate(video.report, video.policy).ok):toEqual(true)
		local evidence = video.report.results[1].evidence
		assert(evidence)
		evidence.reviews[1].judged = {}
		rejects(caseContext, video, "review_unbound")
	end)

	it("a required review that was never recorded is rejected", function(_, caseContext)
		rejects(caseContext, build(caseContext, { bind = false }), "missing_review")
	end)

	it("a review bound to another artifact is rejected", function(_, caseContext)
		local fixture = build(caseContext)
		local evidence = fixture.report.results[1].evidence
		assert(evidence)
		evidence.reviews[1].judged = { Store.sha256 "something else" }
		rejects(caseContext, fixture, "review_wrong_artifact")
		evidence.reviews[1].judged = { Store.sha256 "png-two\000bytes" }
		rejects(caseContext, fixture, "review_wrong_artifact")
	end)

	it("a review naming no artifact is unbound and fails", function(_, caseContext)
		local fixture = build(caseContext)
		local evidence = fixture.report.results[1].evidence
		assert(evidence)
		evidence.reviews[1].judged = {}
		rejects(caseContext, fixture, "review_unbound")
		expect(function()
			Evidence.bindReview(fixture.report, {
				caseId = fixture.report.results[1].id,
				actor = "client-1",
				checkpoint = "view",
				kind = "visual",
				judged = {},
			})
		end):toThrow "judged"
	end)

	it("changing a judged artifact after review invalidates the review and the evidence", function(_, caseContext)
		local memory = Core.memorySink(Store.sha256)
		local fixture = build(caseContext, { sink = memory })
		expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(true)
		memory.blobs[checkpoint(fixture.report, "client-1").artifacts[1].reference] = "repainted"
		local result = Evidence.validate(fixture.report, fixture.policy)
		expect(result.ok):toEqual(false)
		expect(codes(result)):toContain "changed"
	end)

	it("a review of the wrong kind, rejected status or absent artifact kind fails", function(_, caseContext)
		local fixture = build(caseContext)
		local audio: { Core.ReviewKind } = { "audio" }
		requirement(fixture).reviews = audio
		rejects(caseContext, fixture, "missing_review")
		local evidence = fixture.report.results[1].evidence
		assert(evidence)
		for _, review in evidence.reviews do
			review.kind = "audio"
		end
		rejects(caseContext, fixture, "missing_observation")
		local visual: { Core.ReviewKind } = { "visual" }
		requirement(fixture).reviews = visual
		for _, review in evidence.reviews do
			review.kind = "visual"
		end
		local review = evidence.reviews[1]
		review.judgment = { status = "failed", reviewer = review.judgment.reviewer, detail = review.judgment.detail }
		rejects(caseContext, fixture, "review_not_passed")
	end)

	it("metadata alone is not a review", function(_, caseContext)
		local fixture = build(caseContext, { bind = false })
		local evidence = fixture.report.results[1].evidence
		assert(evidence)
		expect(#evidence.reviews):toEqual(2)
		expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(false)
		requirement(fixture).reviews = nil
		expect(Evidence.validate(fixture.report, fixture.policy).ok):toEqual(true)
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
			now = function()
				return SEALED_AT
			end,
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

	it("binds run, build, case and artifact from the outcome and validates with defaults", function(_, caseContext)
		local report, store = sealed(caseContext, SUBJECT)
		local provenance = assert(report.results[1].evidence).checkpoints[1].artifacts[1].provenance
		expect(provenance ~= nil and provenance.runId):toEqual "run-9"
		expect(provenance ~= nil and provenance.build.digest):toEqual "build-1"
		expect(provenance ~= nil and provenance.caseId):toEqual(report.results[1].id)
		local result = Store.validate(report, {
			from = SUBJECT,
			directory = store,
			required = required(report),
			now = function()
				return CHECKED_AT
			end,
		})
		expect(result.ok):toEqual(true)
		expect(result.verified):toEqual(2)
	end)

	it("refuses another build, a dirty build, stale evidence and a missing store by default", function(_, caseContext)
		local report, store = sealed(caseContext, SUBJECT)
		local function validate(overrides: Overrides): Evidence.Result
			return Store.validate(report, {
				from = overrides.from or SUBJECT,
				directory = overrides.directory or store,
				required = required(report),
				maxAgeSeconds = overrides.maxAgeSeconds,
				now = function()
					return overrides.at or CHECKED_AT
				end,
			})
		end
		local other: Core.EvidenceSubject =
			{ runId = "run-9", build = { commit = "c0ffee", tree = "7ee", clean = true, digest = "build-2" } }
		expect(codes(validate { from = other })):toContain "build_mismatch"
		local otherRun: Core.EvidenceSubject = { runId = "run-10", build = BUILD }
		expect(codes(validate { from = otherRun })):toContain "wrong_run"
		expect(codes(validate { at = SEALED_AT + 7200 })):toContain "stale"
		expect(validate({ at = SEALED_AT + 7200, maxAgeSeconds = 86400 }).ok):toEqual(true)
		expect(codes(validate { directory = store .. "-elsewhere" })):toContain "unavailable"
		local dirtyReport, dirtyStore = sealed(
			caseContext,
			{ runId = "run-9", build = { commit = "c0ffee", tree = "7ee", clean = false, digest = "build-1" } }
		)
		local dirty: Core.EvidenceSubject =
			{ runId = "run-9", build = { commit = "c0ffee", tree = "7ee", clean = false, digest = "build-1" } }
		local function dirtyValidate(clean: boolean?): Evidence.Result
			return Store.validate(dirtyReport, {
				from = dirty,
				directory = dirtyStore,
				requireClean = clean,
				required = required(dirtyReport),
				now = function()
					return CHECKED_AT
				end,
			})
		end
		expect(codes(dirtyValidate())):toContain "build_dirty"
		expect(dirtyValidate(false).ok):toEqual(true)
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
