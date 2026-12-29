--!strict

local Test = require "./harness"
local throws = require("./brief").throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local Plan = require "../src/core/plan"
local Corpus = require "../src/lute/corpus"
local Verify = require "../src/core"
local Lute = require "../src/lute"

type Tree = { [string]: { Corpus.DirEntry } }

local function listDir(tree: Tree): Corpus.ListDir
	return function(path: string)
		local entries = tree[path]
		return if entries == nil then {} else entries
	end
end

local function reader(sources: { [string]: string }): Corpus.ReadFile
	return function(path: string): string
		local source = sources[path]
		if source == nil then
			error("no such file: " .. path)
		end
		return source
	end
end

local function planOf(files: { string }): Verify.PlanDraft
	local units: { Verify.PlanUnitDraft } = {}
	for _, file in files do
		table.insert(units, { id = file, locator = file })
	end
	return { id = "corpus", units = units }
end

local function selected(files: { string }, query: Corpus.Query?): { string }
	local narrowed = Plan.select(planOf(files), Corpus.selection(files, query))
	local ids: { string } = {}
	for _, unit in narrowed.units do
		table.insert(ids, unit.id)
	end
	return ids
end

local function dir(name: string): Corpus.DirEntry
	return { name = name, type = "dir" }
end

local function file(name: string): Corpus.DirEntry
	return { name = name, type = "file" }
end

local function found(tree: Tree, ...: Corpus.Rule): { string }
	return Corpus.discover { listDir = listDir(tree), rules = { ... } }
end

local REQUIRE_PATTERN = 'require%("@units/([%w%-_/%.]+)"%)'

local function grouped(files: { string }, sources: { [string]: string }): { { string } }
	return Corpus.groupByRequire(files, reader(sources), REQUIRE_PATTERN)
end

describe("corpus discovery", function()
	it("walks a root recursively and keeps only the files a rule's pattern names", function()
		local tree: Tree = {
			["units"] = { dir "nested", file "Root.verify.luau", file "Root.luau" },
			["units/nested"] = { file "Deep.verify.luau", file "helper.luau" },
		}
		local files = found(tree, { root = "units", pattern = "%.verify%.luau$" })
		expect(files):toEqual { "units/Root.verify.luau", "units/nested/Deep.verify.luau" }
	end)

	it("drops a file its rule excludes, whatever the pattern says", function()
		local tree: Tree = {
			["units"] = { file "A.verify.luau", file "B.engine.verify.luau" },
		}
		local rule: Corpus.Rule = { root = "units", pattern = "%.verify%.luau$", exclude = "%.engine%.verify%.luau$" }
		local files = found(tree, rule)
		expect(files):toEqual { "units/A.verify.luau" }
	end)

	it("matches a rule against the file name, so an anchored rule names exactly one file", function()
		local tree: Tree = {
			["units"] = { file "Exact.verify.luau", file "NotExact.verify.luau" },
		}
		local files = found(tree, { root = "units", pattern = "^Exact%.verify%.luau$" })
		expect(files):toEqual { "units/Exact.verify.luau" }
	end)

	it("deduplicates and sorts across overlapping rules, so no plan gains a duplicate", function()
		local tree: Tree = {
			["units"] = { dir "nested", file "Z.verify.luau" },
			["units/nested"] = { file "A.verify.luau" },
		}
		local files = found(
			tree,
			{ root = "units", pattern = "%.verify%.luau$" },
			{ root = "units/nested", pattern = "%.verify%.luau$" }
		)
		expect(files):toEqual { "units/Z.verify.luau", "units/nested/A.verify.luau" }
	end)

	it("refuses a rule with no root or no pattern rather than walking nothing quietly", function()
		local rootless: Corpus.Rule, patternless: Corpus.Rule =
			{ root = "", pattern = "x" }, { root = "units", pattern = "" }
		throws("has no root", found, {}, rootless)
		throws("has no pattern", found, {}, patternless)
	end)
end)

describe("corpus fixture grouping", function()
	it("groups a fixture with every file that requires it", function()
		local files = { "Consumer.verify.luau", "Fixture.verify.luau", "Standalone.verify.luau" }
		local groups = grouped(files, {
			["Consumer.verify.luau"] = 'require("@units/Fixture.verify")',
			["Fixture.verify.luau"] = "return {}",
			["Standalone.verify.luau"] = "return {}",
		})
		expect(groups):toEqual { { "Consumer.verify.luau", "Fixture.verify.luau" }, { "Standalone.verify.luau" } }
	end)

	it("merges a transitive chain into one group", function()
		local files = { "One.verify.luau", "Three.verify.luau", "Two.verify.luau" }
		local groups = grouped(files, {
			["One.verify.luau"] = 'require("@units/Two.verify")',
			["Two.verify.luau"] = 'require("@units/Three.verify")',
			["Three.verify.luau"] = "return {}",
		})
		expect(groups):toEqual { { "One.verify.luau", "Three.verify.luau", "Two.verify.luau" } }
	end)

	it("ignores a require naming something that is not one of the files", function()
		local files = { "Lonely.verify.luau" }
		local groups = grouped(files, { ["Lonely.verify.luau"] = 'require("@units/elsewhere/Fixture.verify")' })
		expect(groups):toEqual { { "Lonely.verify.luau" } }
	end)

	it("gives a file it could not read no edges rather than abandoning the walk", function()
		local files = { "A.verify.luau", "B.verify.luau" }
		local groups = grouped(files, { ["B.verify.luau"] = "return {}" })
		expect(groups):toEqual { { "A.verify.luau" }, { "B.verify.luau" } }
	end)

	it("carries the affinity into partitioning at every batch count", function()
		local files = { "A.verify.luau", "B.verify.luau", "C.verify.luau", "D.verify.luau" }
		local groups = grouped(files, {
			["A.verify.luau"] = "return {}",
			["B.verify.luau"] = 'require("@units/A.verify")',
			["C.verify.luau"] = 'require("@units/A.verify")',
			["D.verify.luau"] = "return {}",
		})
		local groupOf: { [string]: string } = {}
		for _, group in groups do
			for _, file in group do
				groupOf[file] = group[1]
			end
		end
		local units: { Verify.PlanUnitDraft } = {}
		for _, file in files do
			table.insert(units, { id = file, locator = file, group = groupOf[file] })
		end
		local plan: Verify.PlanDraft = { id = "corpus", units = units }
		for batchCount = 1, 5 do
			local batches = Plan.partition(plan, batchCount)
			local home: { [string]: number } = {}
			for _, batch in batches do
				for _, unit in batch.units do
					home[unit.id] = batch.index
				end
			end
			expect(home["B.verify.luau"]):toEqual(home["A.verify.luau"])
			expect(home["C.verify.luau"]):toEqual(home["A.verify.luau"])
		end
	end)
	it("joins single-key groups without transitively bridging unrelated keys across multi-key files", function()
		local keys: { [string]: { string } } = {
			["a.verify.luau"] = { "dewmere" },
			["b.verify.luau"] = { "dewmere" },
			["bridge.verify.luau"] = { "dewmere", "sunderfall" },
			["c.verify.luau"] = { "sunderfall" },
			["d.verify.luau"] = { "sunderfall" },
			["plain.verify.luau"] = {},
		}
		local joined = Corpus.groupBySingleKey({
			{ "a.verify.luau" },
			{ "b.verify.luau" },
			{ "bridge.verify.luau" },
			{ "c.verify.luau" },
			{ "d.verify.luau" },
			{ "plain.verify.luau" },
		}, function(file: string): { string }
			return keys[file] or {}
		end)
		expect(joined):toEqual {
			{ "a.verify.luau", "b.verify.luau" },
			{ "bridge.verify.luau" },
			{ "c.verify.luau", "d.verify.luau" },
			{ "plain.verify.luau" },
		}
	end)

	it("caps heavy shared groups into balanced chunks while keeping required atoms together", function()
		local sources = reader {
			["a.verify.luau"] = 'require("@units/b.verify")',
			["b.verify.luau"] = "",
			["c.verify.luau"] = "",
			["d.verify.luau"] = "",
			["heavy.verify.luau"] = "",
		}
		local weights: { [string]: number } = {
			["a.verify.luau"] = 60,
			["b.verify.luau"] = 60,
			["c.verify.luau"] = 90,
			["d.verify.luau"] = 80,
			["heavy.verify.luau"] = 300,
		}
		local capped = Corpus.capGroups(
			{ { "a.verify.luau", "b.verify.luau", "c.verify.luau", "d.verify.luau", "heavy.verify.luau" } },
			function(group: { string }): { { string } }
				return Corpus.groupByRequire(group, sources, REQUIRE_PATTERN)
			end,
			weights,
			180
		)
		expect(capped):toEqual {
			{ "a.verify.luau", "b.verify.luau" },
			{ "c.verify.luau", "d.verify.luau" },
			{ "heavy.verify.luau" },
		}
	end)

	it("scales single-producer deadlines for heavy weights within the floor and cap", function()
		expect((Corpus.producerDeadline(600, nil, 3, 1800))):toEqual(600)
		expect((Corpus.producerDeadline(600, 120, 3, 1800))):toEqual(600)
		expect((Corpus.producerDeadline(600, 206.1, 3, 1800))):toEqual(619)
		expect((Corpus.producerDeadline(600, 900, 3, 1800))):toEqual(1800)
	end)
end)

describe("corpus worker counts", function()
	it("leaves the margin free by default and never drops below one", function()
		expect((Corpus.workers(12, nil, 1000, 2, 16))):toEqual(10)
		expect((Corpus.workers(2, nil, 1000, 2, 16))):toEqual(1)
		expect((Corpus.workers(1, nil, 1000, 2, 16))):toEqual(1)
	end)

	it("honours an override, the cap and the file count", function()
		expect((Corpus.workers(12, 4, 1000, 2, 16))):toEqual(4)
		expect((Corpus.workers(128, nil, 1000, 2, 16))):toEqual(16)
		expect((Corpus.workers(12, nil, 3, 2, 16))):toEqual(3)
		expect((Corpus.workers(12, nil, 0, 2, 16))):toEqual(1)
	end)
end)

describe("corpus literal names", function()
	it("matches a hyphenated name that raw concatenation cannot match at all", function()
		local name = "check-test-corpus"
		local file = "check-test-corpus.lute.verify.luau"
		expect(string.match(file, Corpus.literal(name)) ~= nil):toEqual(true)
		expect(string.match(file, name .. ".*%.verify%.luau$") ~= nil):toEqual(false)
	end)

	it("escapes every character the matcher reads as syntax, the escape included", function()
		for _, text in { "a%b", "a^b", "a$b", "a(b)", "a.b", "a[b]", "a*b", "a+b", "a-b", "a?b" } do
			expect((string.match(text, Corpus.literal(text)))):toEqual(text)
			expect(string.match(text .. "x", "^" .. Corpus.literal(text) .. "$") == nil):toEqual(true)
		end
	end)
end)

describe("corpus selection", function()
	local FILES = {
		"shared/BalanceLab.verify.luau",
		"tools/check-test-corpus-routing.verify.luau",
		"tools/check-test-corpus.lute.verify.luau",
		"tools/worker-setup.verify.luau",
	}

	it("narrows to the files whose name carries a literal fragment", function()
		expect((selected(FILES, { name = "worker-setup" }))):toEqual { "tools/worker-setup.verify.luau" }
	end)

	it("uses an already-complete pattern exactly as given rather than doubling it", function()
		expect((selected(FILES, { pattern = "^BalanceLab%.verify%.luau$" }))):toEqual { "shared/BalanceLab.verify.luau" }
		expect((#selected(FILES, { pattern = "%.verify%.luau$" }))):toEqual(#FILES)
	end)

	it("keeps only the files under a named root", function()
		expect((selected(FILES, { root = "shared" }))):toEqual { "shared/BalanceLab.verify.luau" }
	end)

	it("keeps every file when the query names nothing", function()
		expect((#selected(FILES, nil))):toEqual(#FILES)
		expect((#selected(FILES, {}))):toEqual(#FILES)
	end)

	it("selects nothing at all when nothing matched, rather than everything", function()
		expect((selected(FILES, { name = "no-such-unit" }))):toEqual {}
	end)

	it("refuses a query naming both a pattern and a literal name", function()
		local source = 'return Corpus.selection(files, { name = "a", pattern = "b" })'
		throws("never both", Lute.chunk.load(source, { environment = { Corpus = Corpus, files = FILES } }))
	end)
end)

describe("corpus lock bytes", function()
	it("emits a frozen module a consumer can compare byte for byte", function()
		local text = Corpus.lockText {
			{ name = "tier1", fields = { { name = "count", value = 12 }, { name = "digest", value = "abc-1" } } },
		}
		expect(text):toEqual(table.concat({
			"--!strict",
			"",
			"return table.freeze({",
			"	schemaVersion = 1,",
			"	tier1 = table.freeze({",
			"		count = 12,",
			'		digest = "abc-1",',
			"	}),",
			"})",
			"",
		}, "\n"))
	end)

	it("emits sections in the order it was given them", function()
		local text = Corpus.lockText {
			{ name = "second", fields = { { name = "count", value = 2 } } },
			{ name = "first", fields = { { name = "count", value = 1 } } },
		}
		local second = string.find(text, "second", 1, true)
		local first = string.find(text, "first", 1, true)
		assert(second ~= nil and first ~= nil)
		assert(second < first)
	end)

	it("refuses a field that is neither a number nor a string", function()
		local source = 'return Corpus.lockText { { name = "s", fields = { { name = "f", value = true } } } }'
		throws("neither a number nor a string", Lute.chunk.load(source, { environment = { Corpus = Corpus } }))
	end)
end)

describe("corpus discovery order", function()
	local tree: Tree = {
		["units"] = { dir "b", file "a.verify.luau", file "b.verify.luau" },
		["units/b"] = { file "z.verify.luau", file "c.verify.luau" },
	}
	local rules: { Corpus.Rule } = { { root = "units", pattern = "%.verify%.luau$" } }

	it("keeps the walk order when the consumer asks for it", function()
		local walked = Corpus.discover { listDir = listDir(tree), rules = rules, order = "walk" }
		expect(walked):toEqual {
			"units/a.verify.luau",
			"units/b/c.verify.luau",
			"units/b/z.verify.luau",
			"units/b.verify.luau",
		}
		local sorted = Corpus.discover { listDir = listDir(tree), rules = rules }
		expect(sorted):toEqual {
			"units/a.verify.luau",
			"units/b.verify.luau",
			"units/b/c.verify.luau",
			"units/b/z.verify.luau",
		}
	end)

	it("applies the consumer's comparison to entries and paths", function()
		local descending = function(left: string, right: string): boolean
			return left > right
		end
		local walked = Corpus.discover { listDir = listDir(tree), rules = rules, order = "walk", compare = descending }
		expect(walked):toEqual {
			"units/b.verify.luau",
			"units/b/z.verify.luau",
			"units/b/c.verify.luau",
			"units/a.verify.luau",
		}
		local sorted = Corpus.discover { listDir = listDir(tree), rules = rules, compare = descending }
		expect(sorted[1]):toEqual "units/b/z.verify.luau"
	end)

	it("does not reorder the entries that the runtime returned", function()
		local entries: { Corpus.DirEntry } = { file "z.verify.luau", file "a.verify.luau" }
		Corpus.discover {
			listDir = function()
				return entries
			end,
			rules = rules,
			order = "walk",
		}
		expect(entries[1].name):toEqual "z.verify.luau"
	end)

	it("refuses an unknown order and a comparison that is not a function", function()
		local environment = { Corpus = Corpus, listDir = listDir(tree), rules = rules }
		for _, setting in { 'order = "random"', "compare = 3" } do
			local source = `return Corpus.discover \{ listDir = listDir, rules = rules, {setting} }`
			expect({ setting, (pcall(Lute.chunk.load(source, { environment = environment }))) }):toEqual {
				setting,
				false,
			}
		end
	end)
end)

return nil
