--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local Core = require "../src/core"
local Eval = require "../src/agent-eval"
local Consumer = require "../src/consumer"
local Scenario = require "../src/scenario"
local SimulatedPlayers = require "../src/simulated-players"
local Package = require "../pkg"
local Config = require "../tools/checks-config"
local fs = require "@std/fs"

type ConsumerTypes = {
	instance: Lute.ModelInstance?,
	gate: Lute.GateOptions?,
	launched: Lute.StudioLaunched?,
	event: Roblox.EnvironmentEvent?,
	class: Roblox.EnvironmentClass?,
	layoutOptions: Roblox.UiLayoutOptions?,
	layoutController: Roblox.UiLayoutController?,
	shard: Core.ShardPayload?,
	verdict: Eval.Verdict?,
	record: Lute.ScenarioRecordOptions?,
	receipt: Lute.ScenarioReceipt?,
	viewport: Lute.ScenarioViewport?,
	device: Scenario.Device?,
	walk: Scenario.WalkContext<number, number>?,
	authority: SimulatedPlayers.Authority?,
}

local function strings(value: unknown): { [string]: string }
	local out: { [string]: string } = {}
	if type(value) == "table" then
		for key, item in value do
			if type(key) == "string" and type(item) == "string" then
				out[key] = item
			end
		end
	end
	return out
end

describe("consumer surface", function()
	it("keeps the types and helpers that consumers import", function()
		local _types: ConsumerTypes = {}
		expect(Lute.typePolicy.explicitAny "local value: any = 1"):toEqual { 1 }
		expect(Lute.typePolicy.explicitAny "local value: number = 1"):toEqual {}
	end)
	it("exports every documented root from the package manifest", function()
		local exports = strings(Package.package.metadata.exports)
		local documented: { [string]: boolean } = {}
		for _, entry in Config.publicSurface.packages do
			documented[entry.prefix] = true
			local target = exports[entry.prefix]
			expect(target ~= nil and fs.exists(target)):toBe(true)
			expect(target == entry.entry or target .. "/init.luau" == entry.entry):toBe(true)
		end
		for name in exports do
			expect(documented[name] == true):toBe(true)
		end
	end)
	it("reaches scenario drives and reviews through public roots", function()
		expect(type(Lute.scenario.record)):toBe "function"
		expect(type(Lute.scenario.sources)):toBe "function"
		expect(type(Lute.scenario.viewport.source)):toBe "function"
		expect(type(Scenario.player.walk)):toBe "function"
		expect(type(Scenario.readback.write)):toBe "function"
		expect(Scenario.walkTraversal(3).travelSeconds(3, 3) > 1):toBe(true)
		expect(type(Core.scenarioResult.review)):toBe "function"
		expect(type(Core.captureStream.collect)):toBe "function"
		expect(SimulatedPlayers.actor(2)):toBe "client-2"
	end)
	it("refuses a scan without a ruleset", function()
		expect(pcall(Lute.chunk.load('return Consumer.scan("return nil", "case.verify.luau", {})', {
			environment = { Consumer = Consumer },
		}))):toEqual(false)
	end)

	it("refuses a call missing listDir or readFile", function()
		expect(pcall(Lute.chunk.load('return Consumer.scanTree(".", {})', {
			environment = { Consumer = Consumer },
		}))):toEqual(false)
	end)
end)

describe("matcher runtime input validation", function()
	it("requires the authored float32 number", function()
		local _, misuse: unknown =
			pcall(Lute.chunk.load('Core.expect(0.55):toBeFloat32("0.55")', { environment = { Core = Core } }))
		expect(tostring(misuse)):toContain "requires the authored number"
	end)

	it("locates runtime matcher misuse at the calling source", function()
		local ok, misuse: unknown = pcall(
			Lute.chunk.load(
				'Core.expect(1):toBeNear(1, "wide")',
				{ name = "tests/core.verify.luau", environment = { Core = Core } }
			)
		)
		expect(ok):toEqual(false)
		expect(tostring(misuse)):toContain "core.verify.luau"
	end)

	it("names an unknown matcher instead of failing as a nil call", function()
		local ok, thrown: unknown =
			pcall(Lute.chunk.load("Core.expect(true):toBeTrue()", { environment = { Core = Core } }))
		assert(not ok)
		expect(tostring(thrown)):toContain 'unknown matcher "toBeTrue"'
	end)
end)

return nil
