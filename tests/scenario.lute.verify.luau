--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local Scenario = require "../src/lute/studio-scenario"
local Sources = require "../src/lute/scenario-readback"
local Player = require "../src/scenario/player"
local Input = require "../src/scenario/input"
local Arrival = require "../src/scenario/walk-arrival"
local Traversal = require "../src/scenario/walk-traversal"
local Aim = require "../src/scenario/camera-aim"
local Contact = require "../src/scenario/contact"
local Samples = require "../src/scenario/frame-samples"
local Frame = require "../src/scenario/frame-timing"
local Metrics = require "../src/scenario/metrics"
local Readback = require "../src/scenario/readback"
local Exhibit = require "../examples/scenario"

Test.describe("scenario components", function()
	Test.it("records genuine contacts and releases both subscriptions on failure", function()
		local connected = 0
		local function subscribe(emit: () -> ()): () -> ()
			connected += 1
			emit()
			return function()
				connected -= 1
			end
		end
		local point, began, ended = Contact.observe(subscribe, subscribe, constant(3))
		assert(point == 3 and began == 1 and ended == 1 and connected == 0)
		assert(not pcall(function()
			Contact.observe(subscribe, subscribe, function(): number
				error "gone"
			end)
		end))
		assert(connected == 0)
	end)
	Test.it("excludes held frames and the first resumed sample", function()
		local channel = Samples.new("render", "setup")
		local function sample(dt: number, held: boolean)
			Samples.observe(channel, dt, held, "tour", 2, 1, constant(4), 0.03, 1)
		end
		sample(5, true)
		channel.skipNext = true
		sample(8, false)
		sample(0.04, false)
		sample(0.06, false)
		assert(channel.heldSamples == 2 and #channel.samples == 2)
		assert(
			#channel.longFrames == 1 and channel.longFrameDropped == 1 and channel.longFrames[1].phaseElapsedSec == 2
		)
	end)

	Test.it("matches only a channel's published place or local file", function()
		local place = { placeId = "12", localFile = "gallery.rbxl" }
		assert(Scenario.matches(place, "12", nil) and Scenario.matches(place, "0", "gallery.rbxl"))
		assert(not Scenario.matches(place, "13", "gallery.rbxl") and not Scenario.matches(place, "0", "other.rbxl"))
	end)
	Test.it("opens the exhibit and releases every device input", function()
		local events: { string } = {}
		local function event(name: string, down: boolean)
			table.insert(events, name .. tostring(down))
		end
		local device: Player.Device = {
			key = event,
			gamepad = event,
			touch = function(x: number, y: number, down: boolean)
				event(tostring(x + y), down)
			end,
		}
		local now = 0
		local clock: Player.Clock = {
			now = function()
				return now
			end,
			sleep = function(seconds: number)
				now += seconds
			end,
		}
		assert(Exhibit(
			device,
			clock,
			function()
				return 0, "arrived"
			end,
			constant(true),
			function()
				return { x = 1, y = 2 }
			end
		))
		Player.gamepad(device, "ButtonA", clock, 0.05)
		assert(table.concat(events, ",") == "Etrue,Efalse,3true,3false,ButtonAtrue,ButtonAfalse")
		assert(not pcall(Input.press, function(down)
			event("key", down)
		end, function(_seconds: number): ()
			error("interrupted", 0)
		end, 0.1))
		assert(events[#events] == "keyfalse")
		local reached, index = Player.walk({ 1, 2 }, function()
			return 1, "stalled"
		end)
		assert(not reached and index == 1 and not Player.act("target", constant(false), function()
			error "acted"
		end))
		assert(Aim.signedYawDelta(179, -179) == 2 and Traversal.travelSeconds(3, 3, 3) > 1)
		assert(Arrival.advance(Arrival.begin(12), 3, 12).kind == "retry")
	end)
	Test.it("keeps slow rendered frames over budget even with inexpensive work", function()
		local function channel(delta: number): Frame.Report
			local summary = Frame.summarize(table.create(140, delta), 140 * delta)
			return {
				sampleCount = summary.sampleCount,
				invalidSampleCount = 0,
				elapsedSec = summary.elapsedSec,
				p50Ms = summary.p50Ms,
				p95Ms = summary.p95Ms,
				p99Ms = summary.p99Ms,
				maxMs = summary.maxMs,
				over50MsCount = summary.over50MsCount,
				over50MsRatio = summary.over50MsRatio,
				signal = "frame",
				phases = {},
				longFrames = {},
				longFrameThresholdMs = 30,
				longFrameCap = 128,
				longFrameDropped = 0,
				heldSampleCount = 0,
			}
		end
		local report = channel(0.01)
		report.work = channel(0.005)
		report.render = channel(0.08)
		local evaluate = Frame.configure({}, {}, 0, 35)
		local verdict = evaluate(report, true)
		assert(not verdict.ok and verdict.attribution == "throttled")
		report.render = channel(0.01)
		assert(evaluate(report, true).ok)
		local measured = Metrics.reduce({ 1, 2, 3 }, 2)
		assert(measured.over == 1 and not Metrics.report({ latency = measured }, { latency = { max = 2 } }).ok)
	end)
	Test.it("publishes completion last and binds pages and acknowledgments to the run", function()
		local writes: { string } = {}
		local names = { folder = "reports", run = "id", results = "json", done = "done" }
		local sink = {
			createFolder = function(name: string)
				return name
			end,
			writeString = function(_: string, k: string, v: string)
				table.insert(writes, k .. v)
			end,
			writeBool = function(_: string, k: string, v: boolean)
				table.insert(writes, k .. tostring(v))
			end,
		}
		Readback.write(sink, names, "a", "{}")
		assert(table.concat(writes, ",") == "donefalse,ida,json{},donetrue")
		local protocol = Sources.sources(names, "a", {
			STATE_ATTRIBUTE = "state",
			HELD_STATE = "waiting",
			CHECKPOINT_ATTRIBUTE = "checkpoint",
			LAST_CHECKPOINT_ATTRIBUTE = "last",
			ACK_ATTRIBUTE = "ack",
		})
		assert(protocol.release("display"):find("checkpoint_run_mismatch", 1, true) ~= nil)
		assert(protocol.result(3, 5):find("3, 7", 1, true) ~= nil)
	end)
end)
return nil
