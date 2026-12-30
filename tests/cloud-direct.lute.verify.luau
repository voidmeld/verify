--!strict

local CF = require "./lib/cloud-fixture"
local Core = require "../src/core"
local Direct = require "../src/lute/cloud-direct"
local Gate = require "../src/gate"
local Lute = require "../src/lute"
local Test = require "./harness"
local Checks = Lute.cloudChecks
local expect, it, throws = Test.expect, Test.it, require("./brief").throws
local spec, example = "tests/cloud-direct.lute.verify.luau", "tests/fixtures/cloud-example.luau"
local limits: Lute.CloudLimits = { seconds = 10, bytes = 100000, fixtures = 4 }

local function options(): Lute.CloudBuild
	return { src = "src", aliases = {}, surfaces = { ["tests/harness/init.luau"] = "Test" }, model = function() end }
end

local function report(ids: { string }, source: string?, red: string?): Core.Report
	local made = CF.journeyReport(ids, "run", nil, red, source)
	made.environment.unit = "1.2345"
	return made
end

it("classifies portable and host-only specs from their literal imports", function()
	local found = Checks.portable(options(), { spec, example, "docs/api.md", "tests/absent.luau", "../outside.luau" })
	expect(found.portable):toEqual { example }
	expect(found.hostOnly[spec]):toContain "requires host import @"
	expect(found.hostOnly["docs/api.md"]):toBe "expected a Luau spec"
	expect(found.hostOnly["tests/absent.luau"] ~= nil):toBe(true)
	expect(found.hostOnly["../outside.luau"]):toContain "unsafe cloud path ../outside.luau"
	expect(Checks.portable(options(), {})):toEqual { portable = {}, hostOnly = {} }
	local unsafe = options()
	unsafe.src = "/src"
	throws("unsafe cloud path", Checks.portable, unsafe, { example })
end)

it("scans shared modules once and isolates host-only closures, including cycles and extra modules", function()
	local a, b, c, d = "src/core/path.luau", "src/core/shape.luau", "src/core/wait.luau", "src/core/session.luau"
	local shared, host, extra = "src/bdd.luau", "src/lute/hash.luau", "src/core/plan.luau"
	local edges: { [string]: { string } } = {
		[a] = { shared },
		[b] = { shared, host },
		[c] = { host, shared },
		[d] = { d, shared },
		[shared] = { extra, "@std/json" },
		[extra] = { shared },
		[host] = { b, "@std/process" },
	}
	local scans: { [string]: number }, build = {}, options()
	build.imports = function(path: string): { string }
		scans[path] = (scans[path] or 0) + 1
		return edges[path] or {}
	end
	build.resolve = function(_, target: string): string?
		return if edges[target] then target else nil
	end
	local found = Checks.portable(build, { d, b, a, c })
	local _, reason = pcall(Checks.resolve, build, host, "@std/process")
	expect(reason):toContain(host .. " requires host import @std/process")
	expect(found):toEqual { portable = { d, a }, hostOnly = { [b] = reason, [c] = reason } }
	for path in edges do
		expect(scans[path]):toBe(1)
	end
	build.extra = function(path: string): { string }
		return if path == a then { "Service", host } else {}
	end
	expect(Checks.portable(build, { a, d })):toEqual { portable = { d }, hostOnly = { [a] = reason } }
end)

it("round-trips timings without source digests and refuses malformed records", function()
	local timings: Lute.CloudTimings =
		{ ["b.luau"] = { seconds = 1.2341, bytes = 20 }, ["a b.luau"] = { seconds = 0, bytes = 1 } }
	local text = Checks.serializeTimings(timings)
	expect(text):toBe "a b.luau\t0.000\t1\nb.luau\t1.235\t20\n"
	timings["b.luau"].seconds = 1.235
	expect(Checks.readTimings(text)):toEqual(timings)
	expect(Checks.serializeTimings {}):toBe ""
	expect(Checks.readTimings ""):toEqual {}
	for _, line in
		{ "a", "a\t1", "a\t-1\t1", "a\tnan\t1", "a\t1.2.3\t1", "a\t1\t1.5", "\t1\t1", "a\t1\t1\tx", "a\t1\t1\r" }
	do
		throws("invalid cloud timing record", Checks.readTimings, line)
	end
	throws("invalid cloud timing record", Checks.readTimings, "a\t1\t1\na\t2\t2\n")
	throws("invalid cloud measurement", Checks.readTimings, "a\t1\t0")
	throws("invalid cloud measurement", Checks.readTimings, "a\t" .. string.rep("9", 400) .. "\t1")
	throws("invalid cloud timing path", Checks.serializeTimings, { ["a\tb"] = { seconds = 1, bytes = 1 } })
end)

it("builds whole-spec groups and refuses invalid measurements", function()
	local proof = { source = "", ids = "", seconds = 0, bytes = 1 }
	expect(Checks.direct("unit", spec, 0, 1)):toEqual { id = "unit", paths = { spec }, proof = proof }
	throws("expected a cloud group", Checks.direct, "", spec, 1, 1)
	throws("expected a cloud group", Checks.direct, "unit", "", 1, 1)
	for _, pair in
		{ { -1, 1 }, { math.nan, 1 }, { math.huge, 1 }, { 1, 0 }, { 1, 1.5 }, { 1, math.huge }, { 1, math.nan } }
	do
		throws("invalid cloud measurement", Checks.direct, "unit", spec, pair[1], pair[2])
		local timing = { seconds = pair[1], bytes = pair[2] }
		throws("invalid cloud measurement", Checks.selectDirect, {}, {}, timing, nil)
		throws("invalid cloud measurement", Checks.serializeTimings, { a = timing })
	end
end)

it("selects every eligible whole spec with cached or default measurements", function()
	local function draft(id: string, path: string): Gate.ProducerDraft
		return { id = id, kind = "tests", locators = { path } }
	end
	local native, silent, cases, many = draft("n", "n"), draft("s", "s"), draft("c", "c"), draft("m", "m")
	native.requires, silent.silent, cases.cases, many.locators = { "native-input" }, { "s" }, { "one" }, { "m", "o" }
	local command: Gate.ProducerDraft = { id = "command", kind = "command", argv = { "true" } }
	local producers = { draft("one", spec), native, silent, cases, many, command, draft("two", example) }
	local timings: Lute.CloudTimings = { [example] = { seconds = 2, bytes = 30 } }
	local defaults: Lute.CloudTiming = { seconds = 5, bytes = 7 }
	local one, two = Checks.direct("one", spec, 5, 7), Checks.direct("two", example, 2, 30)
	expect(Checks.selectDirect(producers, timings, defaults)):toEqual { one, two }
	expect(Checks.selectDirect(producers, timings, defaults, function(path: string): boolean
		return path == example
	end)):toEqual { two }
end)

it("accepts, delivers and times sound whole-spec reports, including failed cases", function()
	local group = Checks.direct("unit", spec, 1, 1)
	local batch = Checks.plan({ group }, "rev", limits).batches[1]
	local ids = { spec .. "::one", spec .. "::two" }
	local returned = report({ "1/" .. ids[1], "1/" .. ids[2] }, spec, "1/" .. ids[2])
	local part = Checks.partitionReports(batch, returned).valid.unit
	expect({ part.results[1].id, part.results[2].id }):toEqual(ids)
	expect({ part.passed, part.failed }):toEqual { 1, 1 }
	local worker = CF.worker("unit:" .. spec, spec)
	expect(Checks.deliver(worker, group, part, "rev").failed):toBe(1)
	throws("wrong cloud worker report", Checks.deliver, worker, group, part, "old")
	local timings: Lute.CloudTimings = { [example] = { seconds = 3, bytes = 3 } }
	expect(Checks.recordTimings(timings, batch, returned)):toBe(1)
	expect(timings[spec]):toEqual { seconds = 1.2345, bytes = #Lute.encode(part) }
	expect(timings[example]):toEqual { seconds = 3, bytes = 3 }
	for _, duration in { "nan", "-1", "inf" } do
		returned.environment.unit = duration
		expect(Checks.recordTimings(timings, batch, returned)):toBe(0)
	end
	returned.environment.commit = "old"
	throws("wrong cloud candidate", Checks.recordTimings, timings, batch, returned)
	expect(timings[spec].seconds):toBe(1.2345)
end)

it("refuses foreign, unprefixed, duplicate, empty and narrowed cloud-direct reports", function()
	local group = Checks.direct("unit", spec, 1, 1)
	local id = spec .. "::one"
	local batch: Lute.CloudBatch = { commit = "rev", groups = { group } }
	local function refuses(reason: string, ids: { string }, source: string?)
		local wire = table.clone(ids)
		for index, value in ids do
			wire[index] = "1/" .. value
		end
		local cloud, timings: Lute.CloudTimings = report(wire, source), {}
		expect(Checks.partitionReports(batch, cloud).invalid.unit):toContain(reason)
		throws(reason, Checks.reports, batch, cloud, nil)
		expect(Checks.recordTimings(timings, batch, cloud)):toBe(0)
		expect(timings):toEqual {}
		local worker = CF.worker("unit:" .. spec, spec)
		expect(pcall(Checks.deliver, worker, group, report(ids, source), "rev")):toBe(false)
	end
	refuses("foreign cloud case", { id }, example)
	refuses("foreign cloud case", { id }, nil)
	refuses("foreign cloud case", { id, "registration" }, spec)
	refuses("foreign cloud case", { example .. "::one" }, spec)
	refuses("missing or duplicate cloud group", {}, spec)
	local twice = report({ id }, spec)
	twice.results[2] = twice.results[1]
	expect(Direct.mismatch(group, twice)):toBe(`duplicate cloud case {id} for unit`)
	throws("duplicate result id", Checks.deliver, CF.worker("unit:" .. spec, spec), group, twice, "rev")
	throws("wrong cloud worker report", Checks.deliver, CF.worker("unit:" .. spec, spec), group, CF.sample(id), "rev")
	group.cases = { id }
	refuses("requires a whole spec", { id }, spec)
	group.journey = example
	refuses("requires a whole spec", { id }, spec)
	group.cases = nil
	refuses("requires a whole spec", { id }, spec)
end)

it("keeps the exact case digest for parity groups and times only their whole specs", function()
	local id = spec .. "::one"
	local whole, journey = CF.group("unit", 1, 1), CF.group("journey", 1, 1)
	whole.paths, journey.paths, journey.journey = { spec }, { spec }, example
	whole.proof.ids = Checks.signature(report({ id }, spec), false)
	journey.proof.ids = Checks.signature(report { "one" }, false)
	local batch: Lute.CloudBatch = { commit = "rev", groups = { whole } }
	local good, drifted = report({ "1/" .. id }, spec), report({ "1/" .. spec .. "::two" }, spec)
	local timings: Lute.CloudTimings = {}
	expect(Checks.partitionReports(batch, drifted).invalid.unit):toBe "unexpected cloud cases for unit"
	expect(Checks.recordTimings(timings, batch, drifted)):toBe(0)
	expect(Checks.recordTimings(timings, batch, good)):toBe(1)
	expect(Checks.partitionReports(batch, good, { unit = { journey } }).valid.journey.results[1].id):toBe "one"
	batch.groups, timings = { journey }, {}
	local alone = report { "1/one" }
	alone.environment.journey = "1"
	expect(Checks.partitionReports(batch, alone).valid.journey.passed):toBe(1)
	expect(Checks.recordTimings(timings, batch, alone)):toBe(0)
	expect(timings):toEqual {}
end)

return nil
