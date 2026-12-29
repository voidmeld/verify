--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local temporary = require "./temporary"

local fs = require "@std/fs"
local process = require "@std/process"
local Bdd = require "../src/bdd"
local Core = require "../src/core"
local Files = require "../src/lute/files"
local Platform = require "../src/lute/platform"
local Wire = require "../src/lute/wire"

local function slow(name: string, body: (root: string, own: Bdd.Own) -> ())
	it(name, {
		timeoutSeconds = 600,
		run = function(own, context)
			body(temporary(context, "verify-platform-tests"), own)
		end,
	})
end

local function simulate(output: string, caseIds: { string }?, requiredMedia: { string }?): Platform.Result
	return Platform.run {
		host = "simulator",
		entry = "examples/platform-entry.luau",
		caseIds = caseIds,
		output = output,
		deadlineSeconds = 300,
		requiredMedia = requiredMedia,
	}
end

describe("single platform execution", function()
	slow("simulator subprocess runs selected ordinary case and persists its report", function(root)
		local result = simulate(root, { "instance-state" })
		expect(result.report.passed):toEqual(1)
		expect(result.report.results[1].id):toEqual "instance-state"
		expect(Wire.decode(fs.readFileToString(result.reportPath)).passed):toEqual(1)
	end)
	slow("unknown and empty explicit selection fail instead of running all cases", function(root)
		local selections: { { string } } = { { "missing" }, {} }
		for _, ids in selections do
			local result = simulate(root, ids)
			expect(result.report.failed):toEqual(1)
			expect(result.report.passed):toEqual(0)
		end
	end)
	slow("required absent media adds a failure and updates the persisted summary", function(root)
		local result = simulate(root, nil, { "image/png" })
		expect(result.report.passed):toEqual(1)
		expect(result.report.failed):toEqual(1)
		expect(Wire.decode(fs.readFileToString(result.reportPath)).failed):toEqual(1)
		local summary = fs.readFileToString(result.directory .. "/summary.txt")
		expect(summary):toContain "required durable evidence missing"
		expect(summary):toContain "1 failed"
	end)
	slow("nonyielding simulator is killed by the parent deadline", function(root, own)
		local fixture = Files.claimDirectory(tostring(process.cwd()) .. "/.verify-platform-fixtures")
		own(function()
			fs.removeDirectory(fixture, { recursive = true })
		end)
		local entry = fixture .. "/spin.luau"
		fs.writeStringToFile(
			entry,
			"return function() return { cases = { { id = 'spin', name = 'spin', run = function() while true do end end } }, now = os.clock, options = { executor = 'spin' } } end"
		)
		local result = Platform.run { host = "simulator", entry = entry, output = root, deadlineSeconds = 1 }
		expect(result.report.timedOut):toEqual(1)
		expect(Wire.decode(fs.readFileToString(result.reportPath)).timedOut):toEqual(1)
		expect(fs.exists(result.directory .. "/summary.txt")):toEqual(true)
	end)
	it("runCases selects exactly requested cases and closes the host once", function()
		local executed: { string } = {}
		local closed = 0
		local deferred = 0
		local cases: { Core.NamedCase } = {
			{
				id = "first",
				name = "first",
				run = function()
					table.insert(executed, "first")
				end,
			},
			{
				id = "second",
				name = "second",
				run = function(context: Core.Context)
					table.insert(executed, "second")
					context:defer(function()
						deferred += 1
					end)
				end,
			},
		}
		local report = Core.runCases(cases, {
			executor = "selection",
			bind = function(): Core.CaseHost
				return {
					name = "fixture",
					capabilities = {},
					environment = {},
					now = os.clock,
					invoke = function(): unknown
						return nil
					end,
					close = function()
						closed += 1
					end,
				}
			end,
		}, os.clock, { "second" })
		expect(report.total):toEqual(1)
		expect(executed):toEqual { "second" }
		expect(closed):toEqual(1)
		expect(deferred):toEqual(1)
	end)
	it("runCases rejects unknown, duplicate and empty ids before executing", function()
		local calls = 0
		local spec: Core.NamedCase = {
			id = "known",
			name = "known",
			run = function()
				calls += 1
			end,
		}
		local options: Core.RunOptions = { executor = "selection" }
		local selections: { { string } } = { { "missing" }, { "known", "known" }, {} }
		for _, ids in selections do
			local ok = pcall(Core.runCases, { spec }, options, os.clock, ids)
			expect(ok):toEqual(false)
		end
		local duplicate = pcall(Core.runCases, { spec, spec }, options, os.clock, nil)
		expect(duplicate):toEqual(false)
		expect(calls):toEqual(0)
	end)
end)

return nil
