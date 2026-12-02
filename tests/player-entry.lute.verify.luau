--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Wire = require "../src/lute/wire"
local json = require "@std/json"

local Entry = require "../src/roblox/player-entry"
local Channel = require "../src/roblox/report-channel"
local CaseEntry = require "../src/roblox/case-entry"

local function decode(raw: string): unknown
	return json.deserialize(raw)
end

local function factory(): CaseEntry.Factory
	return function(host: CaseEntry.Host, runId: string?): CaseEntry.Entry
		assert(host == "player" and runId == "run-7")
		return {
			cases = {
				{ id = "arrives", name = "arrives", timeoutSeconds = 5, run = function() end },
				{
					id = "fails",
					name = "fails",
					timeoutSeconds = 5,
					run = function()
						error("no", 0)
					end,
				},
			},
			options = { executor = "player", capabilities = {}, environment = { runtime = "roblox-player" } },
			now = function()
				return 0
			end,
		}
	end
end

describe("player entry", function()
	it("reads only a well-formed launch from the Player host", function()
		local value = Entry.launch('{"verifyRun":"run-7","verifyCases":["arrives"]}', decode)
		expect(value and value.runId):toBe "run-7"
		expect(value and value.caseIds and value.caseIds[1]):toBe "arrives"
		expect(Entry.launch(nil, decode)):toBe(nil)
		expect(Entry.launch("", decode)):toBe(nil)
		expect(Entry.launch("{", decode)):toBe(nil)
		expect(Entry.launch('{"verifyRun":""}', decode)):toBe(nil)
		expect(Entry.launch('{"verifyRun":"r","verifyCases":[]}', decode)):toBe(nil)
		expect(Entry.launch('{"verifyRun":"r","verifyCases":["a","a"]}', decode)):toBe(nil)
		expect(Entry.launch(string.rep("x", 2049), decode)):toBe(nil)
	end)

	it("runs the selected cases and emits a report the host can collect for that run", function()
		local lines: { string } = {}
		local value = assert(Entry.launch('{"verifyRun":"run-7","verifyCases":["arrives"]}', decode))
		local report = Entry.run(value, factory(), function(item)
			return Wire.encode(item)
		end, function(line)
			table.insert(lines, line)
		end)
		expect(report.passed):toBe(1)
		expect(report.total):toBe(1)
		local collected = Channel.collect(table.concat(lines, "\n") .. "\n", "run-7", Wire.parse)
		expect(collected.passed):toBe(1)
		expect(pcall(Channel.collect, table.concat(lines, "\n") .. "\n", "run-8", Wire.parse)):toBe(false)
	end)
end)

return nil
