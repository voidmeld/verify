--!strict

local Core = require "../../src/core"
local Lute = require "../../src/lute"
local Scenario = require "../../src/scenario"

local ROOT = "VerifyScenarioFixture"
local RUN = "conformance"
local NAMES: Scenario.ReadbackNames =
	{ folder = "VerifyScenarioRun", run = "RunId", results = "Results", done = "Done" }

local START = ([[
if workspace:GetAttribute("VerifyScenarioStarted") == nil then
	workspace:SetAttribute("VerifyScenarioStarted", true)
	task.spawn(function()
		local storage = game:GetService("ReplicatedStorage")
		local Scenario = require(storage:WaitForChild(%q).src.scenario)
		local function value(class, folder, name, content)
			local child = folder:FindFirstChild(name) or Instance.new(class)
			child.Name, child.Value, child.Parent = name, content, folder
		end
		local sink = {
			createFolder = function(name)
				local folder = storage:FindFirstChild(name) or Instance.new("Folder")
				folder.Name, folder.Parent = name, storage
				return folder
			end,
			writeString = function(folder, name, content) value("StringValue", folder, name, content) end,
			writeBool = function(folder, name, content) value("BoolValue", folder, name, content) end,
		}
		local names = { folder = %q, run = %q, results = %q, done = %q }
		local folder = Scenario.readback.write(sink, names, %q, nil)
		local emitter = Scenario.checkpoints.new({
			attributes = Scenario.checkpoints.attributesOf(folder),
			clock = { now = os.clock, sleep = task.wait },
		})
		local began = os.clock()
		local result = { entry = emitter.hold("entry"), slow = emitter.hold("slow", 5) }
		result.elapsed = os.clock() - began
		result.active = emitter.activeNow() - began
		Scenario.readback.write(sink, names, %q, game:GetService("HttpService"):JSONEncode(result))
	end)
end
]]):format(ROOT, NAMES.folder, NAMES.run, NAMES.results, NAMES.done, RUN, RUN)

local WATCH_FRAMES = [[
workspace:SetAttribute("VerifyFrames", 0)
game:GetService("RunService").Heartbeat:Connect(function()
	workspace:SetAttribute("VerifyFrames", workspace:GetAttribute("VerifyFrames") + 1)
end)
return "watching"]]

local function options(directory: string): Lute.StudioCheckpointOptions
	local commands = Lute.scenario.sources(NAMES, RUN, Scenario.checkpoints.FIELDS)
	return {
		directory = directory,
		poll = START .. commands.poll,
		release = commands.release,
		result = commands.result,
		expected = { "entry", "slow" },
		deadlineSeconds = 120,
		pollSeconds = 0.25,
		observers = {
			{
				name = "frames",
				install = WATCH_FRAMES,
				read = 'return tostring(workspace:GetAttribute("VerifyFrames"))',
			},
			{
				name = "server",
				context = "Server",
				at = "entry",
				install = 'workspace:SetAttribute("VerifyServer", game:GetService("RunService"):IsServer()) return "set"',
				read = 'return tostring(workspace:GetAttribute("VerifyServer"))',
			},
			{ name = "delay", at = "slow", read = 'task.wait(8) return "waited"' },
		},
	}
end

local function problems(outcome: Lute.StudioCheckpointOutcome): { string }
	local found: { string } = {}
	local function want(label: string, observed: unknown, wanted: unknown)
		if observed ~= wanted then
			table.insert(found, ("%s: wanted %s, observed %s"):format(label, tostring(wanted), tostring(observed)))
		end
	end
	want("drive status", outcome.status .. " " .. (outcome.detail or ""), "done ")
	local late: { [string]: boolean } = {}
	for _, row in outcome.checkpoints do
		late[row.name] = row.late == true
	end
	want("entry released in time", late.entry, false)
	want("slow released late", late.slow, true)
	local texts: { [string]: string } = {}
	for _, observation in outcome.observations do
		texts[observation.name] = observation.text or observation.detail or observation.status
	end
	want("client monitor kept running", (tonumber(texts.frames) or 0) > 0, true)
	want("server observer", texts.server, "true")
	want("observer read during a hold", texts.delay, "waited")
	local parsed, result = pcall(function(): { [string]: unknown }
		return Core.shape.record(Lute.parse(outcome.result or ""), "scenario result")
	end)
	if not parsed then
		table.insert(found, "scenario result: " .. tostring(result))
		return found
	end
	want("entry hold", result.entry, "acknowledged")
	want("slow hold", result.slow, "timed_out")
	local elapsed, active = tonumber(result.elapsed) or 0, tonumber(result.active) or math.huge
	want("held time left the active clock", elapsed >= 5 and active < elapsed - 5, true)
	return found
end

return { ROOT = ROOT, options = options, problems = problems }
