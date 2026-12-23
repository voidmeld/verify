--!strict

local Test = require "./harness"
local Core = require "../src/core"
local Lute = require "../src/lute"
local Checks = Lute.cloudChecks
local expect, it = Test.expect, Test.it

local limits: Lute.CloudLimits = { seconds = 10, bytes = 600, fixtures = 2 }
local function group(id: string, seconds: number, bytes: number): Lute.CloudGroup
	return { id = id, paths = { id .. ".luau" }, proof = { source = "s", ids = "i", seconds = seconds, bytes = bytes } }
end

it("packs each unchanged fixture once under explicit host limits", function()
	local a, b, c, d = group("a", 7, 500), group("b", 4, 150), group("c", 3, 100), group("d", 2, 200)
	local batches = Checks.pack({ d, c, b, a }, "rev", limits)
	expect(#batches):toBe(2)
	expect(batches[1].groups[1].id):toBe "a"
	expect(batches[1].groups[2].id):toBe "c"
	expect(batches[2].groups[1].id):toBe "b"
	expect(batches[2].groups[2].id):toBe "d"
	expect(pcall(Checks.pack, { a, a }, "rev", limits)):toBe(false)
	expect(pcall(Checks.pack, { group("big", 1, 601) }, "rev", limits)):toBe(false)
	expect(pcall(Checks.pack, { group("slow", 11, 10) }, "rev", limits)):toBe(false)
end)

local fs = require "@std/fs"
local luau = require "@std/luau"
local process = require "@std/process"
local temporary = require "./temporary"
local Bdd = require "../src/bdd"
local Gate = require "../src/gate"

local spec = "tests/cloud-checks.lute.verify.luau"
local journey = "tests/manifest.luau"
local function sample(id: string, run: string?, red: boolean?, source: string?): Core.Report
	local h = Core.createHarness { now = os.clock, source = source, prefixIds = false }
	h:case(id, function()
		assert(not red, "failure")
	end)
	return h:run {
		executor = if run then "cloud" else "lute",
		environment = {
			commit = "rev",
			runner = "2",
			runId = run or "local",
		},
	}
end
local function observed(id: string, run: string, seconds: number): Lute.CloudObservation
	local fixture = Checks.trial("case", spec, journey, { id }, seconds, 1)
	local report = sample("1/" .. id, run)
	report.environment.case = tostring(seconds)
	return Checks.observe({ groups = { fixture }, commit = "rev" }, report).case
end

it("registers two matching independent cloud runs and rejects drift or narrower producers", function()
	local registry: Lute.CloudRegistry = {}
	local a, b = observed("one", "a", 1), observed("one", "b", 2)
	local baseline = sample("one", nil)
	expect(pcall(Checks.register, registry, spec, journey, baseline, a, a, "rev")):toBe(false)
	expect(pcall(Checks.register, registry, spec, journey, baseline, a, observed("other", "c", 1), "rev")):toBe(false)
	expect(pcall(Checks.register, registry, spec, journey, baseline, a, b, "old")):toBe(false)
	local stale = table.clone(b)
	stale.source = "old"
	expect(pcall(Checks.register, registry, spec, journey, baseline, a, stale, "rev")):toBe(false)
	expect(next(registry)):toBeNil()
	Checks.register(registry, spec, journey, baseline, a, b, "rev")
	local proof = Checks.read(Checks.serialize(registry))
	expect(proof[journey].seconds):toBe(2)
	expect(proof[journey].bytes):toBe(math.max(#Lute.encode(a.report), #Lute.encode(b.report)))
	local selectors: { Lute.CloudJourney } = { { path = journey, spec = spec, cases = { "one" } } }
	expect(#Checks.select(proof, {}, selectors)):toBe(1)
	proof[journey].source = Checks.source(spec, nil)
	expect(#Checks.select(proof, {}, selectors)):toBe(0)
	proof[spec] = proof[journey]
	local producer: Gate.ProducerDraft = { id = "unit", kind = "tests", locators = { spec } }
	expect(#Checks.select(proof, { producer }, {})):toBe(1)
	producer.requires = { "native-input" }
	expect(#Checks.select(proof, { producer }, {})):toBe(0)
	producer.requires = nil
	producer.cases = { "one" }
	expect(#Checks.select(proof, { producer }, {})):toBe(0)
	local text = Checks.serialize(registry)
	expect(pcall(Checks.read, text .. text)):toBe(false)
end)

it("recovers admitted selectors from green owners and preserves red cases at the worker boundary", function()
	local owner, selector = group("owner", 2, 10), group("selector", 1, 20)
	owner.paths = { spec }
	selector.paths = { spec }
	selector.journey = journey
	selector.cases = { "one" }
	local id = spec .. "::one"
	owner.proof.ids = Checks.signature(sample(id, "a", false, spec), false)
	selector.proof.ids = Checks.signature(sample("one", "a"), false)
	local plan = Checks.plan({ selector, owner }, "rev", limits)
	expect(#plan.paths):toBe(1)
	local batch = plan.batches[1]
	expect(#batch.groups):toBe(1)
	local returned = sample("1/" .. id, "a", false, spec)
	expect(pcall(Checks.reports, batch, returned, plan.covered)):toBe(false)
	returned.environment.owner = "0.2"
	local results = Checks.reports(batch, returned, plan.covered)
	expect(results.selector.results[1].id):toBe "one"
	expect(results.owner.results[1].id):toBe(id)
	expect(returned.results[1].id):toBe("1/" .. id)
	selector.proof.ids = "wrong"
	expect(Checks.reports(batch, returned, plan.covered).selector):toBeNil()
	local red = sample("1/" .. id, "a", true, spec)
	red.environment.owner = "0.5"
	local failed = Checks.reports(batch, red, plan.covered)
	expect(failed.selector):toBeNil()
	local worker: Core.PlanBatch = {
		id = "worker",
		index = 1,
		units = { { id = "owner:" .. spec, locator = spec, requires = {}, tags = {}, weight = 1 } },
	}
	expect(Checks.deliver(worker, owner, failed.owner, "rev").failed):toBe(1)
	worker.units[1].id = "other"
	expect(pcall(Checks.deliver, worker, owner, failed.owner, "rev")):toBe(false)
	for _, wrong in { "2/" .. id, "1/foreign", "bad" } do
		local invalid = sample(wrong, "a", false, spec)
		invalid.environment.owner = "1"
		expect(pcall(Checks.reports, batch, invalid, nil)):toBe(false)
	end
	returned.environment.commit = "old"
	expect(pcall(Checks.reports, batch, returned, nil)):toBe(false)
end)

it("keeps selected owners together when moving work to save a start window", function()
	local quota: Lute.CloudLimits =
		{ seconds = 10, bytes = 600, fixtures = 1, starts = 2, windowSeconds = 2, windows = 1 }
	local a, b, c, j = group("a", 6, 2), group("b", 6, 2), group("c", 6, 2), group("j", 1, 2)
	j.journey = "journey"
	j.paths = a.paths
	local groups = { a, b, c, j }
	expect(#Checks.balance(groups, { ["a.luau"] = 1 }, 1, quota, 1)):toBe(4)
	local rest = Checks.balance(groups, { ["a.luau"] = 1, ["b.luau"] = 1 }, 1, quota, 1)
	expect(#rest):toBe(3)
	expect(rest[1].id):toBe "a"
	expect(rest[2].id):toBe "c"
	expect(rest[3].id):toBe "j"
end)

local function model(directory: string, tree: { [string]: unknown }, output: string)
	local file = directory .. "/bundle.project.json"
	fs.writeStringToFile(file, Lute.encode { name = "Bundle", tree = tree })
	local result = process.run { "rojo", "build", file, "-o", output }
	assert(result.ok, result.stderr)
end

local function build(directory: string): Lute.CloudBuild
	return {
		src = "src",
		aliases = { harness = "tests/harness" },
		surfaces = { ["tests/harness/init.luau"] = "Test" },
		model = function(tree, output)
			model(directory, tree, output)
		end,
	}
end

it("builds one model and runs its generated entry with isolated spec and journey harnesses", function(_, context)
	local dir = temporary(context, "cloud-bundle")
	local options = build(dir)

	local sampleFile = "tests/fixtures/cloud-example.luau"
	local path = Checks.build({ sampleFile }, dir, options)
	expect(fs.readFileToString(path):sub(1, 8)):toBe "<roblox!"
	local xml = Lute.model.read(fs.readFileToString(dir .. "/VerifyModules.rbxmx"))
	local folder: { [string]: unknown } = {
		CloudConfig = { src = "src", core = Core, bdd = Bdd, slice = 1 },
		FindFirstChild = function(self: { [string]: unknown }, name: string)
			return self[name]
		end,
	}
	local env: { [string]: unknown } = {
		game = {
			PlaceId = 2,
			PlaceVersion = 3,
			GetService = function()
				return {}
			end,
		},
		require = function(value: unknown)
			return value
		end,
		task = { wait = function() end },
		assert = assert,
		error = error,
		math = math,
		table = table,
		type = type,
		os = os,
		coroutine = coroutine,
		debug = debug,
		xpcall = xpcall,
		tostring = tostring,
	}
	local compile: (luau.Bytecode, string, { [string]: unknown }) -> () -> unknown = luau.load
	for _, module in xml[1].children do
		if module.name == "Registry" or module.name:match "^M%d+$" then
			folder[module.name] = compile(luau.compile(module.properties.Source.value), module.name, env)()
		end
	end
	env.root = {
		VerifyModules = folder,
		FindFirstChild = function()
			return nil
		end,
	}
	env.payload = {
		versions = { ["2"] = "3" },
		commit = "rev",
		groups = {
			{ id = "first", paths = { sampleFile } },
			{ id = "second", paths = { sampleFile }, journey = "subset", cases = { "green" } },
		},
	}
	local entry = fs.readFileToString(dir .. "/Checks.luau")
	local run = compile(
		luau.compile("local launch=(function()\n" .. entry .. "\nend)()\nreturn launch(payload,'run',root)"),
		"=entry",
		env
	)
	local joined = Core.decode(run())
	expect(joined.total):toBe(3)
	expect(joined.passed):toBe(2)
	expect(joined.failed):toBe(1)
	expect(joined.results[3].id):toBe "2/green"
	expect(joined.results[1].source):toBe(sampleFile)
	expect(joined.environment.runId):toBe "run"
	env.payload = { versions = { ["2"] = "4" } }
	expect(pcall(run)):toBe(false)
end)

it("binds project globals per factory and refuses escaped and unknown host imports", function(_, context)
	local directory = temporary(context, "cloud-project")
	local options = build(directory)
	expect(Checks.resolve(options, spec, "@harness")):toBe "Test"
	expect(Checks.resolve(options, spec, "../src/core")):toBe "src/core/init.luau"
	expect(pcall(Checks.resolve, options, spec, "../../other")):toBe(false)
	expect(pcall(Checks.resolve, options, spec, "@std/process")):toBe(false)
	local file = "tests/fixtures/cloud-example.luau"
	local mount = file
	local data = "tests/fixtures/device-display-size.luau"
	options.extra = function(path: string, _source: string): { string }
		return if path == file then { data } else {}
	end
	options.project = function(_registry: { [string]: string }, _services: { [string]: boolean }): Lute.CloudProject
		return {
			mounts = { data },
			dataModules = { [data] = true },
			documents = { ["sample.rbxm"] = "bytes", ["metrics.bin"] = "\0\255" },
			manifests = { ["test.project.json"] = Lute.encode { tree = { Scripts = { ["$path"] = mount } } } },
		}
	end
	options.moduleBytes = 1
	local documents = ""
	local write = options.model
	options.model = function(tree: { [string]: unknown }, output: string)
		documents = if tree.Documents ~= nil then Lute.encode(tree.Documents) else documents
		write(tree, output)
	end
	local output = Checks.build({ file }, directory, options)
	expect(documents):toContain(Lute.encode(Checks.document("metrics.bin", "\0\255")))
	expect(fs.metadata(output).size > 0):toBe(true)
	expect(fs.exists(directory .. "/Place1.rbxm")):toBe(true)
	expect(fs.exists(directory .. "/M1.rbxm")):toBe(true)
	expect(fs.exists(directory .. "/M2.rbxm")):toBe(true)
	expect(fs.exists(directory .. "/Place2.rbxm")):toBe(false)
	options.maxBytes = 1
	expect(pcall(Checks.build, { file }, directory, options)):toBe(false)
	options.maxBytes = nil
	mount = "../outside"
	expect(pcall(Checks.build, { file }, directory, options)):toBe(false)
	local source = Checks.factory "return game, script"
	local factory = luau.load(luau.compile(source), "=factory", {})()
	local first = factory { game = "client", script = "one" }
	local second = factory { game = "server", script = "two" }
	local _, name = first()
	expect(name):toBe "one"
	expect(second()):toBe "server"
end)

it("base64-encodes every binary cloud document and restores identical bytes", function()
	local Base64 = require "../src/codec/base64"
	local all = table.create(256)
	for i = 0, 255 do
		all[i + 1] = string.char(i)
	end
	local cases: { [string]: string } = {
		["fixtures/text/metrics.bin"] = fs.readFileToString "src/lute/fixtures/text/metrics.bin",
		["a.bin"] = table.concat(all),
		["m.rbxm"] = "\0x",
	}
	for path, bytes in cases do
		local encoded = Base64.encode(bytes)
		expect(Checks.document(path, bytes)):toEqual {
			["$className"] = "StringValue",
			["$properties"] = { Value = encoded },
			["$attributes"] = { Base64 = true },
		}
		expect(Base64.decode(encoded) == bytes):toBe(true)
	end
	expect(Checks.document("notes.txt", "\0plain")):toEqual {
		["$className"] = "StringValue",
		["$properties"] = { Value = "\0plain" },
	}
end)
return nil
