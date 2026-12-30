--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Checks = require "../src/checks"

local Boundary = Checks.harnessBoundary

local function isHarness(name: string): boolean
	return string.sub(name, 1, 7) == "Harness"
end

local function marks(source: string): { string }
	local out: { string } = {}
	local function resolve(request: string): string?
		return request
	end
	for index, edge in Boundary.scan(source, resolve, isHarness).edges do
		out[index] = ("%s %s%s"):format(
			edge.target,
			if edge.harness then "harness" else "live",
			if edge.eager then " eager" else ""
		)
	end
	return out
end

local function gated(source: string): boolean
	return Boundary.scan(source, function(): string?
		return nil
	end, isHarness).gated
end

local function findings(sources: { [string]: string }, entries: { string }, absent: { string }?): { string }
	local modules: { string } = {}
	for path in sources do
		if absent == nil or table.find(absent, path) == nil then
			table.insert(modules, path)
		end
	end
	return Boundary.check {
		modules = modules,
		entries = entries,
		isHarness = isHarness,
		read = function(path: string): string
			return assert(sources[path], path)
		end,
		resolve = function(_: string, request: string): string?
			return request
		end,
		external = function(path: string): boolean
			return string.sub(path, 1, 4) == "lib/"
		end,
	}
end

describe("harness flow", function()
	it("separates live requires from requires behind a harness test", function()
		expect(marks 'local a = require("a")\na()'):toEqual { "a live eager" }
		expect(marks 'if HarnessOn then require("a")() else require("b")() end'):toEqual { "a harness", "b live" }
		expect(marks 'if not HarnessOn then require("a")() else require("b")() end'):toEqual { "a live", "b harness" }
		expect(marks 'local x = HarnessOn and require("a")'):toEqual { "a harness" }
		expect(marks 'local x = if HarnessOn then require("a") else require("b")'):toEqual { "a harness", "b live" }
		expect(marks 'if Ready or HarnessOn then require("a")() end'):toEqual { "a live" }
		expect(marks 'if Ready and HarnessOn then require("a")() end'):toEqual { "a harness" }
		expect(marks 'local function f() return require("a") end'):toEqual { "a live" }
	end)

	it("follows a flag through locals, attributes and comparisons", function()
		expect(marks 'local on = game:GetAttribute("HarnessRun")\nif on then require("a")() end'):toEqual { "a harness" }
		expect(marks 'local on = root.HarnessRun ~= nil\nif on then require("a")() end'):toEqual { "a harness" }
		expect(marks 'local on = root.HarnessRun == nil\nif on then require("a")() end'):toEqual { "a live" }
		expect(marks 'if mode == "HarnessMode" then require("a")() end'):toEqual { "a harness" }
		expect(marks 'local on = HarnessRun\non = true\nif on then require("a")() end'):toEqual { "a live" }
	end)

	it("marks a top-level require that only harness code uses", function()
		expect(marks 'local a = require("a")\nif HarnessOn then a.start() end'):toEqual { "a harness eager" }
		expect(marks 'local a = require("a")\nif HarnessOn then a.start() end\na.live()'):toEqual { "a live eager" }
	end)

	it("sees a script that stops without the harness", function()
		expect(gated 'if not HarnessOn then return end\nprint("on")'):toBe(true)
		expect(gated 'assert(HarnessOn, "off")\nprint("on")'):toBe(true)
		expect(gated 'if HarnessOn then return end\nprint("live")'):toBe(false)
		expect(gated "local function f() if not HarnessOn then return end end"):toBe(false)
	end)
end)

describe("harness boundary", function()
	it("passes a place whose every module is live", function()
		expect(findings({
			main = 'local a = require("a")\nrequire("lib/x")\na()',
			a = 'return require("b")',
			b = "return 1",
		}, { "main" })):toEqual {}
	end)

	it("names harness-only, unused and missing modules", function()
		expect(findings({
			main = 'require("gone")()\nif HarnessOn then require("probe")() end',
			probe = 'return require("helper")',
			helper = "return 1",
			unused = "return 1",
			bench = "if not HarnessOn then return end\nprint(1)",
			gone = "return 1",
		}, { "main", "bench" }, { "gone" })):toEqual {
			"bench: it stops unless the harness is present",
			"helper: only probe requires it",
			"main: it cannot load without gone, which is not shipped",
			"probe: only harness code in main uses it",
			"unused: no live entry or module requires it",
		}
	end)

	it("keeps a module that live code also uses", function()
		expect(findings({
			main = 'if HarnessOn then require("a")() end\nrequire("b")()',
			a = "return 1",
			b = 'return require("a")',
		}, { "main" })):toEqual {}
		expect(function()
			findings({ a = "return 1" }, {})
		end):toThrow "at least one entry"
	end)
end)

return nil
