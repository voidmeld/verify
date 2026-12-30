--!strict

local fs = require "@std/fs"
local CF = require "./lib/cloud-fixture"
local Core = require "../src/core"
local Gate = require "../src/gate"
local Lute = require "../src/lute"
local Test = require "./harness"
local temporary = require "./temporary"
local Checks = Lute.cloudChecks
local expect, it, throws = Test.expect, Test.it, require("./brief").throws
local sample, journeyReport = CF.sample, CF.journeyReport
local spec = "tests/cloud-registry.lute.verify.luau"

local function edited(context: Core.Context, name: string): (string, string, (string) -> ())
	local directory = temporary(context, name)
	local file, path = directory .. "/unit.verify.luau", directory .. "/journey.luau"
	fs.writeStringToFile(file, "return 1")
	fs.writeStringToFile(path, "return 2")
	return file, path, function(text: string)
		fs.writeStringToFile(file, text)
	end
end

it("audits matched, stale, unenrolled and orphaned entries and agrees with select", function(_, context)
	local file, path, edit = edited(context, "cloud-audit")
	local function proof(source: string)
		return { source = source, ids = string.rep("a", 64), seconds = 1, bytes = 1 }
	end
	local unit: Gate.ProducerDraft = { id = "unit", kind = "tests", locators = { file } }
	local fresh: Gate.ProducerDraft = { id = "fresh", kind = "tests", locators = { spec } }
	local row: Lute.CloudJourney = { path = path, spec = file, cases = { "one" } }
	local registry: Lute.CloudRegistry = {
		[file] = proof(Checks.source(file, nil)),
		[path] = proof(Checks.source(file, path)),
		["z.luau"] = proof "z",
		["b.luau"] = proof "b",
	}
	local function audited(producers: { Gate.ProducerDraft }, journeys: { Lute.CloudJourney }): Lute.CloudAudit
		local result = Checks.audit(registry, producers, journeys)
		expect(result.matched):toEqual(Checks.select(registry, producers, journeys))
		return result
	end
	local first = audited({ unit, fresh }, { row })
	expect({ first.matched[1].id, first.matched[2].journey }):toEqual { "unit", path }
	expect(first.stale):toEqual {}
	expect(first.unenrolled):toEqual { { id = "fresh", paths = { spec }, source = Checks.source(spec, nil) } }
	expect(first.orphaned):toEqual { "b.luau", "z.luau" }

	fs.writeStringToFile(path, "return 3")
	local journeyOnly = audited({ unit }, { row })
	expect(#journeyOnly.matched):toBe(1)
	expect(journeyOnly.stale):toEqual {
		{
			id = Lute.sha256(path),
			paths = { file },
			journey = path,
			cases = { "one" },
			previous = registry[path],
			source = Checks.source(file, path),
		},
	}
	edit "return 4"
	local both = audited({ unit }, { row })
	expect(both.matched):toEqual {}
	expect({ both.stale[1].id, both.stale[2].journey }):toEqual { "unit", path }

	unit.requires = { "native-input" }
	row.fixture = {}
	expect(audited({ unit }, { row }).orphaned):toEqual(audited({}, {}).orphaned)
	expect(#audited({ unit }, { row }).orphaned):toBe(4)
	fs.remove(path)
	expect(audited({}, {}).stale):toEqual {}
	expect(registry["z.luau"]):toEqual(proof "z")
end)

it("upserts a stale entry under full parity, keeps it on refusal and prunes orphans", function(_, context)
	local file, path, edit = edited(context, "cloud-upsert")
	local function trial(run: string, seconds: number, red: boolean?): Lute.CloudObservation
		local fixture = Checks.trial("case", file, path, nil, seconds, 1)
		local report = sample("1/one", run, red)
		report.environment.case = tostring(seconds)
		return Checks.observe({ groups = { fixture }, commit = "rev" }, report).case
	end
	local registry: Lute.CloudRegistry = {}
	local green, old = sample "one", trial("a", 1)
	Checks.upsert(registry, file, path, green, old, trial("b", 1), "rev")
	local before = registry[path]
	registry["z.luau"], registry["b.luau"] = table.clone(before), table.clone(before)
	edit "return 5"
	local a, b = trial("c", 3), trial("d", 2)
	throws("invalid or duplicate", Checks.register, registry, file, path, green, a, b, "rev")
	local function refuses(message: string, baseline: Core.Report, second: Lute.CloudObservation, commit: string)
		throws(message, Checks.upsert, registry, file, path, baseline, a, second, commit)
		expect(registry[path] == before):toBe(true)
	end
	refuses("expected passing local comparison", sample("one", nil, true), b, "rev")
	refuses("cloud parity failed", green, trial("d", 2, true), "rev")
	refuses("cloud parity failed", sample "other", b, "rev")
	refuses("two distinct cloud runs", green, a, "rev")
	refuses("wrong local candidate", green, b, "old")
	refuses("wrong cloud fixture", green, old, "rev")
	b.report.environment.commit = "old"
	refuses("two distinct cloud runs", green, b, "rev")

	local extended = journeyReport { "one", "two" }
	local function grown(run: string, seconds: number): Lute.CloudObservation
		local observation = trial(run, seconds)
		observation.report = journeyReport({ "one", "two" }, run)
		return observation
	end
	local c, d = grown("e", 3), grown("f", 2)
	Checks.upsert(registry, file, path, extended, c, d, "rev")
	expect(registry[path]):toEqual {
		source = Checks.source(file, path),
		ids = Checks.signature(extended, false),
		seconds = 3,
		bytes = math.max(#Lute.encode(c.report), #Lute.encode(d.report)),
	}
	expect(registry[path].ids ~= before.ids and registry[path].source ~= before.source):toBe(true)
	expect(Checks.prune(registry, { [path] = true, ["b.luau"] = false })):toEqual { "b.luau", "z.luau" }
	expect(Checks.prune(registry, { [path] = true })):toEqual {}
	expect(Checks.read(Checks.serialize(registry))):toEqual(registry)
end)

return nil
