--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Scheduler = require "../src/roblox/scheduler"

describe("scheduler groups", function()
	it("share one clock and one queue while each member keeps its own failures", function()
		local group = Scheduler.group()
		local first, second = group.member(), group.member()
		local order: { string } = {}
		first.delay(0.2, function()
			table.insert(order, "first")
			error("first failed", 0)
		end)
		second.delay(0.1, function()
			table.insert(order, "second")
			second.wait(0.05)
			table.insert(order, "resumed")
			error("second failed", 0)
		end)
		expect(group.pending()):toBe(2)
		for _ = 1, 4 do
			group.elapse(0.1)
			second.expire()
			first.expire()
			group.drain(8)
		end
		expect(order):toEqual { "second", "resumed", "first" }
		expect({ first.clock(), second.clock() }):toEqual { group.clock(), group.clock() }
		expect({ #first.failures, #second.failures }):toEqual { 1, 1 }
		expect(first.failures[1]):toContain "first failed"
		expect(second.failures[1]):toContain "second failed"
	end)

	it("drop the threads of a closed member and keep the others", function()
		local group = Scheduler.group()
		local first, second = group.member(), group.member()
		local ran: { string } = {}
		for index, member in { first, second } do
			member.delay(0.1, function()
				table.insert(ran, ({ "first", "second" })[index])
			end)
		end
		group.close(first)
		expect(group.pending()):toBe(1)
		first.spawn(function()
			table.insert(ran, "spawned")
		end)
		group.elapse(0.1)
		first.expire()
		expect(ran):toEqual {}
		second.expire()
		expect(ran):toEqual { "second" }
		expect((pcall(group.close, Scheduler.create()))):toBe(false)
	end)

	it("skip a timer that another timer of the same frame cancelled", function()
		local scheduler = Scheduler.create()
		local ran: { string } = {}
		local later: thread? = nil
		scheduler.delay(0.1, function()
			table.insert(ran, "first")
			scheduler.cancel(assert(later))
		end)
		later = scheduler.delay(0.1, function()
			table.insert(ran, "cancelled")
		end)
		scheduler.advance(0.2)
		scheduler.drain(8)
		expect(ran):toEqual { "first" }
		later = scheduler.delay(0.1, function() end)
		scheduler.delay(0.05, function()
			scheduler.cancel(assert(later))
		end)
		scheduler.elapse(0.2)
		scheduler.expire()
		expect(scheduler.failures):toEqual {}
	end)

	it("retire a scope with its waiting threads and owned resources", function()
		local scheduler = Scheduler.create()
		local tag = { source = "script" }
		scheduler.scope(tag)
		local beats, disposed = 0, 0
		scheduler.spawnTagged(tag, function()
			while true do
				scheduler.wait(0.1)
				beats += 1
			end
		end)
		local forget = scheduler.own(tag, function()
			disposed += 10
		end)
		forget()
		scheduler.own(tag, function()
			disposed += 1
		end)
		scheduler.advance(0.1)
		scheduler.drain(8)
		scheduler.retire(tag)
		for _ = 1, 3 do
			scheduler.advance(0.1)
			scheduler.drain(8)
		end
		expect({ beats, disposed, scheduler.pending() }):toEqual { 1, 1, 0 }
		expect((pcall(scheduler.scope, tag))):toBe(false)
	end)
end)

return nil
