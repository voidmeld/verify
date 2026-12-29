--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"
local ReportModel = require "../src/core/report"
local fs = require "@std/fs"
local Core = require "../src/core"
local Evidence = require "../src/evidence"
local Store = require "../src/lute/evidence-store"
local Wire = require "../src/lute/wire"
local Kit = require "./lib/evidence-fixture"
local build, accepts, rejects = Kit.build, Kit.accepts, Kit.rejects
local checkpoint, requirement, SEALED_AT = Kit.checkpoint, Kit.requirement, Kit.SEALED_AT

local function copyArtifact(artifact: Core.Artifact)
	return {
		name = artifact.name,
		reference = artifact.reference,
		mediaType = artifact.mediaType,
		sha256 = artifact.sha256,
		size = artifact.size,
		provenance = artifact.provenance,
		content = artifact.content,
	}
end

local function detach(report: Core.Report)
	local captured = checkpoint(report, "client-1")
	local artifact = copyArtifact(captured.artifacts[1])
	captured.artifacts[1] = artifact
	return artifact
end

describe("evidence provenance acceptance", function()
	it("accepts complete fresh evidence bound to the build, run and reviewed artifacts", function(_, caseContext)
		local fixture = build(caseContext)
		expect(#fixture.sealed):toEqual(0)
		local result = Evidence.validate(fixture.report, fixture.policy)
		expect(Evidence.explain(result)):toContain "evidence valid"
		expect(result.ok):toEqual(true)
		expect(result.verified):toEqual(2)
		local artifact = checkpoint(fixture.report, "client-1").artifacts[1]
		expect(artifact.sha256):toEqual(Store.sha256 "png-one\000bytes")
		expect(artifact.size):toEqual(#"png-one\000bytes")
		local provenance = artifact.provenance
		assert(provenance)
		expect(provenance.host):toEqual "fixture"
		expect(provenance.checkpoint):toEqual "view"
	end)

	it("provenance and review bindings survive report transport", function(_, caseContext)
		local fixture = build(caseContext)
		local decoded = Wire.decode(Wire.encode(fixture.report))
		expect(Evidence.validate(decoded, fixture.policy).ok):toEqual(true)
		expect(ReportModel.canonical(decoded)):toEqual(ReportModel.canonical(fixture.report))
	end)

	it("the local directory sink stores by content and re-validates from disk", function(_, caseContext)
		local root = temporary(caseContext, "verify-provenance-sink")
		local fixture = build(caseContext, { sink = Store.localDirectory(root .. "/store") })
		accepts(fixture)
		local reference = checkpoint(fixture.report, "client-1").artifacts[1].reference
		fs.removeDirectory(fixture.root, { recursive = true })
		fs.createDirectory(fixture.root)
		accepts(fixture)
		expect((string.find(reference, root .. "/store/", 1, true))):toEqual(1)
	end)
end)

describe("evidence provenance rejection", function()
	it("rejects a different build digest, commit, tree or a dirty build", function(_, caseContext)
		local fixture = build(caseContext)
		local function mismatches(digest: string, commit: string, tree: string)
			fixture.policy.build = { digest = digest, commit = commit, tree = tree, requireClean = true }
			rejects(fixture, "build_mismatch")
		end
		mismatches("build-2", "c0ffee", "7ee")
		mismatches("build-1", "other", "7ee")
		mismatches("build-1", "c0ffee", "other")
		local dirty =
			build(caseContext, { build = { commit = "c0ffee", tree = "7ee", clean = false, digest = "build-1" } })
		rejects(dirty, "build_dirty")
		dirty.policy.build = { digest = "build-1", commit = "c0ffee", tree = "7ee", requireClean = false }
		accepts(dirty)
	end)

	it("rejects stale, future and boundary-aged captures against the injected clock", function(_, caseContext)
		rejects(build(caseContext, { checkedAt = SEALED_AT + 61 }), "stale")
		rejects(build(caseContext, { checkedAt = SEALED_AT - 6 }), "future_capture")
		accepts(build(caseContext, { checkedAt = SEALED_AT + 60 }))
		accepts(build(caseContext, { checkedAt = SEALED_AT - 5 }))
	end)

	it("rejects a run that is not the declared run and an unaccepted host or capability", function(_, caseContext)
		local fixture = build(caseContext)
		fixture.policy.runId = "run-2"
		rejects(fixture, "wrong_run")
		fixture.policy.runId = "run-1"
		fixture.policy.hosts = { "elsewhere" }
		rejects(fixture, "wrong_host")
		fixture.policy.hosts = { "fixture" }
		fixture.policy.capabilities = { "capture", "touch-input" }
		rejects(fixture, "missing_capability")
		fixture.policy.capabilities = { "capture", "judgment" }
		accepts(fixture)
	end)

	it("rejects missing actors, checkpoints and cases", function(_, caseContext)
		local fixture = build(caseContext)
		requirement(fixture).actors = { "client-1", "client-3" }
		rejects(fixture, "missing_observation")
		requirement(fixture).actors = { "client-1" }
		requirement(fixture).checkpoints = { "menu" }
		rejects(fixture, "missing_observation")
		requirement(fixture).checkpoints = { "view" }
		requirement(fixture).caseId = "absent"
		rejects(fixture, "missing_case")
	end)

	it("rejects an observation from another device class", function(_, caseContext)
		local fixture = build(caseContext)
		requirement(fixture).devices = { "tablet" }
		rejects(fixture, "wrong_device")
		requirement(fixture).devices = { "phone", "tablet" }
		rejects(fixture, "wrong_device")
	end)

	it("never infers physical device proof from metadata", function(_, caseContext)
		local fixture = build(caseContext, { device = "physical" })
		rejects(fixture, "unattested_device")
		local refuse: Evidence.Attestation = constant(false)
		fixture.policy.attest = { physical = refuse }
		rejects(fixture, "unattested_device")
		local broken: Evidence.Attestation = function(): boolean
			error "attestation backend down"
		end
		fixture.policy.attest = { physical = broken }
		rejects(fixture, "unattested_device")
		fixture.policy.attest = {
			physical = function(artifact: Core.Artifact, provenance: Core.ArtifactProvenance): boolean
				return provenance.device == "physical" and artifact.sha256 ~= nil
			end,
		}
		accepts(fixture)
	end)

	it("rejects evidence filed under a different actor or checkpoint", function(_, caseContext)
		local fixture = build(caseContext)
		local first, second = checkpoint(fixture.report, "client-1"), checkpoint(fixture.report, "client-2")
		first.artifacts, second.artifacts = second.artifacts, first.artifacts
		rejects(fixture, "wrong_identity")
	end)

	it("rejects a case that did not pass", function(_, caseContext)
		local fixture = build(caseContext)
		fixture.report.results[1].status = "failed"
		rejects(fixture, "case_not_passed")
	end)

	it("rejects duplicate and conflicting observations", function(_, caseContext)
		local fixture = build(caseContext)
		local first = checkpoint(fixture.report, "client-1")
		table.insert(first.artifacts, table.clone(first.artifacts[1]))
		rejects(fixture, "duplicate_observation")
		local conflicting = build(caseContext)
		local other = checkpoint(conflicting.report, "client-1")
		local twin = copyArtifact(checkpoint(conflicting.report, "client-2").artifacts[1])
		twin.provenance = other.artifacts[1].provenance
		table.insert(other.artifacts, twin)
		rejects(conflicting, "conflicting_observation")
		local repeated = build(caseContext)
		table.insert(repeated.report.results, table.clone(repeated.report.results[1]))
		rejects(repeated, "conflicting_case")
	end)

	it("rejects artifacts without identity or with an invalid recorded identity", function(_, caseContext)
		local fixture = build(caseContext)
		local artifact = detach(fixture.report)
		artifact.sha256, artifact.size, artifact.provenance = nil, nil, nil
		rejects(fixture, "missing_identity")
		local forged = build(caseContext)
		detach(forged.report).sha256 = Store.sha256 "forged"
		rejects(forged, "changed")
		expect(function()
			local report = build(caseContext).report
			detach(report).sha256 = "ABC"
			Core.decode(report)
		end):toThrow "lowercase hex sha-256"
		expect(function()
			local report = build(caseContext).report
			local target = detach(report)
			target.sha256, target.size = nil, nil
			Core.decode(report)
		end):toThrow "requires a content identity"
	end)

	it("expands required coverage into one capture cell per actor, checkpoint and device", function()
		local cells = Evidence.expand {
			{
				caseId = "case-a",
				actors = { "one", "two" },
				checkpoints = { "start", "end" },
				devices = { "phone", "wide" },
				mediaType = "image/png",
			},
			{ caseId = "case-b", actors = { "one" }, checkpoints = { "start" }, devices = { "phone" } },
		}
		expect(#cells):toBe(9)
		expect(cells[1]):toEqual {
			caseId = "case-a",
			actor = "one",
			checkpoint = "start",
			device = "phone",
			mediaType = "image/png",
		}
		expect({ cells[4].checkpoint, cells[4].device }):toEqual { "end", "wide" }
		expect(cells[9].caseId):toBe "case-b"
		throws("required coverage", Evidence.expand, {})
		local unstaffed: Evidence.Requirement =
			{ caseId = "case-a", actors = {}, checkpoints = { "x" }, devices = { "y" } }
		throws("requirement actors", Evidence.expand, { unstaffed })
	end)

	it("rejects policy that could not establish a verdict", function(_, caseContext)
		local fixture = build(caseContext)
		fixture.policy.required = {}
		throws("required coverage", Evidence.validate, fixture.report, fixture.policy)
		fixture.policy.required = { { caseId = "flow", actors = {}, checkpoints = { "view" }, devices = { "phone" } } }
		throws("requirement actors", Evidence.validate, fixture.report, fixture.policy)
		local clock = build(caseContext)
		clock.policy.now = constant(math.huge)
		throws("injected clock", Evidence.validate, clock.report, clock.policy)
		local ages = build(caseContext)
		ages.policy.maxAgeSeconds = 0
		throws("maxAgeSeconds", Evidence.validate, ages.report, ages.policy)
	end)
end)

return nil
