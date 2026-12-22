--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Rows = require "../examples/multiplayer-place/rows"
local simulate = require "../examples/multiplayer-place/simulator"

local EXPECTED = {
	"clients have different players: true",
	"another player on a client: {backpack=true, gui=false, scripts=false, storage=0}",
	"client containers on the server: {copied=false, gui=true, scripts=false}",
	"server event sender: true",
	"events before a reply: {}",
	"score changes of one frame: {2}",
	"reply to the sender: {{reply} at score 2}",
	"announcement on client 1: {{all} at score 2}",
	"announcement on client 2: {{all} at score 2}",
	"argument table: {inherited=true, string list={1, 2}}",
	"argument local instance: nil",
	"argument instance key: {inherited=true, string Lobby=true}",
	"argument player: {Instance, true}",
	"invocation result: {true, answers ping}",
	"invocation error: {false, true}",
	"invocation before a callback: {finally, true}",
	"client invocation result: {true, answers ping}",
	"client invocation error: {false, true}",
	"events before a listener: {1, 2, 3}",
	"local change on the server: 2",
	"local change on the other client: 2",
	"local change on its client: 99",
	"local instance on the other client: false",
	"server change over a local change: 5",
	"parent before children: {added with lid false}",
	"crate in ServerStorage: false",
	"events of a stored crate: {}",
	"events of a returned crate: {added with lid false}",
	"crate after Destroy: false",
	"events of a destroyed crate: {destroying}",
	"server interface on its owner: {other=false, own=true}",
	"server interface on the other client: {other=false, own=false}",
	"position before a move: 0 tens",
	"own character moved by its client: 3 tens",
	"character moved by another client: 3 tens",
	"character events of a respawn: {own true}",
	"interface after a respawn: {kept=true, reset=false}",
	"death on its client: 1",
	"death on the server: 1",
	"character events after RespawnTime: {own true}",
	"departures on the server: 1",
	"departures on the other client: {other}",
}

describe("the shared multiplayer place example", function()
	it("reports the modelled behaviour through the native coordinator code", function()
		local report = simulate()
		expect({ report.total, report.passed }):toEqual { 1, 1 }
		expect(report.executor):toBe "simulated-multiplayer"
		local rows = Rows.parse(assert(report.results[1].artifacts[1].content))
		local lines: { string } = {}
		for _, name in rows.order do
			table.insert(lines, name .. ": " .. rows.values[name])
		end
		expect(lines):toEqual(EXPECTED)
	end)

	it("lists rows that differ, are missing or are only measured in Studio", function()
		local same, different, measured =
			Rows.compare(Rows.parse "a\t1\nb\t2\nc\t3", Rows.parse "a\t1\nb\t9\nextra\tseen")
		expect(same):toEqual { "a" }
		expect(different):toEqual { "b: simulated 2, Studio 9", "c: simulated 3, Studio did not report it" }
		expect(measured):toEqual { "extra: Studio seen" }
	end)
end)

return nil
