--!strict

local fs = require "@std/fs"
local Test = require "./harness"
local temporary = require "./temporary"
local Recorded = require "./recorded-scenario"
local Scripted = require "./scripted-studio"
local Lute = require "../src/lute"
local Scenario = require "../src/scenario"
local Wire = require "../src/lute/wire"
local it, expect = Test.it, Test.expect

local function count(fake: Scripted.Fake, label: string): number
	local n = 0
	for _, event in fake.events do
		if event.label == label then
			n += 1
		end
	end
	return n
end

local function fixture(root: string): (Lute.ScenarioBatchOptions, Scripted.Fake)
	local fake = Scripted.fake(root, { Scripted.held "entry", Scripted.DONE, Scripted.held "entry", Scripted.DONE })
	local config = Recorded.settings(fake, root)
	local view: Lute.ScenarioViewport = { name = "desktop", device = "hd_1080", width = 1920, height = 1080 }
	local viewport = Lute.scenario.viewport
	fake.replies[viewport.source(view)] = viewport.marker(view)
	fake.replies[viewport.reset(view, nil)] = "viewport-reset"
	local items: { Lute.ScenarioBatchItem } = {}
	for i, id in { "one", "two" } do
		local value = Wire.encode { score = i }
		fake.replies["result-" .. id] = value
		fake.replies["start-" .. id] = "started|" .. id
		fake.replies["reset-" .. id] = "reset|" .. id
		table.insert(items, {
			runId = id,
			scenarioId = "visit-" .. id,
			start = "start-" .. id,
			reset = "reset-" .. id,
			requireClips = true,
			requiredImages = { "entry" },
			prepare = function(dir)
				local drive = Scripted.options(fake, dir, { { from = "entry", leadSeconds = 0, tailSeconds = 0 } })
				drive.result = function()
					return "result-" .. id
				end
				return drive
			end,
			judge = function(outcome: Lute.StudioCheckpointOutcome): Lute.ScenarioJudgment
				return { ok = outcome.result == value, measurements = { score = Scenario.metrics.reduce { i } } }
			end,
		})
	end
	fake.respond = function(code: string, model: string): Lute.StudioExchange?
		local id = code:match '^local run, name = "(%w+)"'
		if id then
			local valid, err = Lute.chunk.check(code)
			assert(valid, err)
			local reply = if code:find(":Invoke", 1, true)
				then Wire.encode { run = id, console = model .. "-error-" .. id }
				else "open|" .. id
			return { status = "answered", result = Scripted.text(reply) }
		end
		return nil
	end
	return {
		attach = config.attach,
		place = config.place,
		root = root,
		viewport = view,
		scenarios = items,
		arm = "install",
		reset = "uninstall",
		install = function()
			return { commit = "abc", tree = "def", clean = true, digest = "build-id" }
		end,
	},
		fake
end

it("shares one Play but seals independent frames, videos, metrics and console windows", function(_, context)
	local root = temporary(context, "verify-batch")
	local options, fake = fixture(root)
	local batch = Lute.scenario.batch(options)
	for i, id in { "one", "two" } do
		local entry = batch.entries[i]
		assert(entry.ok, entry.detail)
		local dir = root .. "/" .. id
		local saved = Lute.scenario.readRun(dir .. "/run.json")
		local ready = Lute.scenario.checkReady({ dir .. "/run.json" }, {
			expectedScenarioId = "visit-" .. id,
			requiredViewports = { "desktop" },
			requiredCheckpoints = { "entry" },
			requiredClips = { "entry" },
			requireEvidence = true,
			limits = { score = { max = i } },
		})
		assert(ready.ready, Lute.scenario.explainReady(ready))
		expect(saved.runId):toBe(id)
		expect(saved.viewport):toBe "desktop"
		expect(fs.readFileToString(dir .. "/result.json")):toBe(Wire.encode { score = i })
		expect(fs.readFileToString(dir .. "/console.txt")):toBe(
			"[Server] Server-error-" .. id .. "\n[Client] Client-error-" .. id
		)
		local fields = Recorded.readRun(dir .. "/run.json")
		expect(Wire.record(Wire.record(fields.measurements).score).max):toBe(i)
		local outcome = assert(entry.receipt).outcome
		expect(#outcome.checkpoints):toBe(1)
		expect(fs.exists(dir .. "/frames/01-entry.png")):toBe(true)
		expect(fs.readFileToString(assert(outcome.clips[1].path))):toBe("mp4-bytes-" .. i)
		expect(outcome.stopped and outcome.reset):toBe(true)
	end
	expect(batch.ok):toBe(true)
	for _, label in { "play", "stop play", "install", "uninstall", "reset-one", "reset-two" } do
		expect(count(fake, label)):toBe(1)
	end
	expect(count(fake, "get_console_output")):toBe(0)
end)

for _, failure in { "lost", "reset", "poll", "console" } do
	it("reboots after " .. failure .. " and completes the next scenario", function(_, context)
		local options, fake = fixture(temporary(context, "verify-batch-" .. failure))
		if failure == "lost" then
			fake.exchanges["start-one"] = Scripted.LOST
		elseif failure == "reset" then
			fake.replies["reset-one"] = "reset|two"
		elseif failure == "poll" then
			fake.states = { '{"failure":"crash"}', Scripted.held "entry", Scripted.DONE }
		else
			local respond = assert(fake.respond)
			fake.respond = function(code: string, model: string): Lute.StudioExchange?
				if code:find('"one"', 1, true) and code:find(":Invoke", 1, true) then
					return { status = "answered", result = Scripted.text '{"run":"two","console":"wrong"}' }
				end
				return respond(code, model)
			end
		end
		local batch = Lute.scenario.batch(options)
		expect(batch.ok):toBe(false)
		expect(batch.entries[1].ok):toBe(false)
		expect(assert(batch.entries[1].receipt).ok):toBe(false)
		assert(batch.entries[2].ok, batch.entries[2].detail)
		expect(count(fake, "play")):toBe(2)
	end)
end

it("rejects colliding directories before attachment", function(_, context)
	local options, fake = fixture(temporary(context, "verify-batch-ids"))
	options.scenarios[2].runId = "ONE"
	local ok = pcall(Lute.scenario.batch, options)
	expect(ok):toBe(false)
	expect(#fake.events):toBe(0)
end)

it("does not seal a pass if shared stop fails", function(_, context)
	local options, fake = fixture(temporary(context, "verify-batch-stop"))
	fake.exchanges["stop play"] = Scripted.LOST
	local result = Lute.scenario.batch(options)
	for _, entry in result.entries do
		expect(assert(entry.receipt).outcome.stopped):toBe(false)
		expect(entry.ok):toBe(false)
	end
end)

it("replaces a lost transport and rechecks the place", function(_, context)
	local root = temporary(context, "verify-batch-reconnect")
	local options, first = fixture(root)
	local replacement, second = fixture(root)
	first.exchanges["start-one"] = Scripted.LOST
	options.scenarios[2].prepare = replacement.scenarios[2].prepare
	options.reconnect = function(id: string): Lute.StudioAttachOptions
		assert(id == "studio-a")
		return replacement.attach
	end
	local result = Lute.scenario.batch(options)
	expect(result.entries[1].ok):toBe(false)
	assert(result.entries[2].ok, result.entries[2].detail)
	expect(count(second, "return tostring(game.PlaceId)")):toBe(1)
	expect(count(second, "play")):toBe(1)
end)

it("keeps a failed judgment local after the shared Stop", function(_, context)
	local options, fake = fixture(temporary(context, "verify-batch-judge"))
	options.scenarios[1].judge = function(): Lute.ScenarioJudgment
		assert(count(fake, "stop play") == 1)
		return { ok = false }
	end
	local result = Lute.scenario.batch(options)
	expect(result.entries[1].ok):toBe(false)
	assert(result.entries[2].ok, result.entries[2].detail)
	expect(count(fake, "play")):toBe(1)
end)

it("checks the lock again after shared teardown", function(_, context)
	local root = temporary(context, "verify-batch-lock")
	local options, fake = fixture(root)
	local path = root .. "/lock"
	options.lock = { path = path, owner = "held" }
	fs.writeStringToFile(path, "held")
	local respond = assert(fake.respond)
	fake.respond = function(code: string, model: string): Lute.StudioExchange?
		if code == "uninstall" then
			fs.writeStringToFile(path, "lost")
		end
		return respond(code, model)
	end
	for _, entry in Lute.scenario.batch(options).entries do
		expect(entry.ok):toBe(false)
		expect(tostring(entry.detail)):toContain "lock is not held"
	end
end)

it("leaves record on its original independent Play and console path", function(_, context)
	local root = temporary(context, "verify-batch-single")
	local fake = Scripted.fake(root, { Scripted.held "entry", Scripted.DONE })
	local receipt = Lute.scenario.record(Recorded.settings(fake, root))
	expect(receipt.ok):toBe(true)
	expect(count(fake, "get_console_output")):toBe(1)
	expect(count(fake, "play")):toBe(1)
	expect(count(fake, "stop play")):toBe(1)
end)

return nil
