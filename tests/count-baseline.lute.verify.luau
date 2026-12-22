--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local Checks = require "../src/checks"
local Exemptions = require "../src/checks/exemptions"
local SourceScan = require "../src/checks/source-scan"
local fs = require "@std/fs"

local Baseline = Checks.countBaseline

it("rejects both a rise and a new file even when the overall count falls", function()
	local limits = { ["a:read"] = 1, ["a:write"] = 5, old = 2 }
	local counts = { ["a:read"] = 2, ["a:write"] = 1, new = 1 }
	local failures, reduced, total = Baseline.compare(counts, limits)
	expect(failures):toEqual { "a:read exceeds 1 with 2", "new exceeds 0 with 1" }
	expect(reduced):toEqual { "a:write", "old" }
	expect(total):toBe(4)
	local lines: { string } = {}
	local function report(line: string)
		table.insert(lines, line)
	end
	expect(Baseline.check(counts, limits, report)):toBe(1)
	expect(lines):toEqual { failures[1], failures[2], "total: 4" }
	table.clear(lines)
	expect(Baseline.check({ ["a:read"] = 1 }, limits, report)):toBe(0)
	expect(Baseline.check({}, limits, report)):toBe(0)
	expect(lines):toEqual { "total: 1", "total: 0" }
end)

it("writes sorted escaped keys and never restores an allowance after cleanup", function()
	Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "baseline", function(root)
		local file = root .. "/counts.json"
		expect(Baseline.read(file)):toEqual {}
		local counts = { z = 2, ['a"b'] = 1 }
		Baseline.write(file, counts)
		expect(Baseline.read(file)):toEqual(counts)
		local original = fs.readFileToString(file)
		expect(original):toBe '{\n\t"a\\"b": 1,\n\t"z": 2\n}\n'
		expect(pcall(Baseline.write, file, { z = 3 })):toBe(false)
		expect(pcall(Baseline.write, file, { other = 1 })):toBe(false)
		expect(fs.readFileToString(file)):toBe(original)
		Baseline.write(file, { z = 1 })
		expect(pcall(Baseline.write, file, counts)):toBe(false)
		Baseline.write(file, {})
		expect(Baseline.read(file)):toEqual {}
		expect(pcall(Baseline.write, file, { z = 1 })):toBe(false)
		return true
	end)
end)

it("provides the store for the specification source check", function()
	Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "spec-counts", function(root)
		local file = root .. "/counts.json"
		local spec = root .. "/example.verify.luau"
		local lines: { string } = {}
		local function run(args: { string }): number
			return Checks.specSource.check(args, { root }, file, Baseline, function(line)
				table.insert(lines, line)
			end)
		end
		fs.writeStringToFile(spec, 'fs.readFileToString("example.luau")')
		expect(run {}):toBe(1)
		expect(run { "--write-baseline" }):toBe(0)
		expect(Baseline.read(file)):toEqual { [spec] = 1 }
		expect(run {}):toBe(0)
		fs.writeStringToFile(spec, "return nil")
		expect(run { "--write-baseline" }):toBe(0)
		expect(Baseline.read(file)):toEqual {}
		return true
	end)
end)

it("rejects malformed baselines including invalid entries", function()
	for _, source in { "[]", "[1]", "null", '{"a":0}', '{"a":1.5}', '{"a":-1}', '{"a":"2"}', '{"":1}' } do
		expect(pcall(Baseline.decode, source)):toBe(false)
	end
	expect(pcall(Baseline.compare, { a = -1 }, {})):toBe(false)
	expect(pcall(Baseline.compare, {}, { a = math.huge })):toBe(false)
end)

it("indexes only justified exemptions for the exact file or category", function()
	local entries: { Exemptions.Entry } = {
		{ path = "a", reason = "  café  " },
		{ path = "b", category = "read", limit = 2, reason = "read adapter" },
		{ path = "b", category = "write", limit = 1, reason = "write adapter" },
	}
	local index = Checks.exemptions(entries, 4)
	expect(index):toEqual { a = math.huge, ["b:read"] = 2, ["b:write"] = 1 }
	expect(pcall(Checks.exemptions, entries, 5)):toBe(false)
	expect(pcall(Checks.exemptions, entries, 0)):toBe(false)
	expect(pcall(Checks.exemptions, { entries[1], entries[1] }, 1)):toBe(false)
	local blank: Exemptions.Entry = { path = "a", reason = "   " }
	local empty: Exemptions.Entry = { path = "a", reason = "read", limit = 0 }
	expect(pcall(Checks.exemptions, { blank }, 1)):toBe(false)
	expect(pcall(Checks.exemptions, { empty }, 1)):toBe(false)
end)

it("uses the filesystem host for a scan over selected roots", function()
	Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "source", function(root)
		local file = root .. "/a.luau"
		fs.writeStringToFile(file, "return true")
		fs.writeStringToFile(root .. "/skip.txt", "")
		expect(SourceScan.collect({ root, root .. "/missing" }, Checks.sourceHost, "%.luau$")):toEqual { file }
		return true
	end)
end)

return nil
