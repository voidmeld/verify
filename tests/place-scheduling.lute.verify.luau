--!strict

local task = require "@std/task"

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local eventOrder = require "./fixtures/event-order"
local frameOrder = require "./fixtures/frame-order"
local taskOrder = require "./fixtures/task-order"

local function runtime(own: (() -> ()) -> (), source: string): (Roblox.PlaceRuntime, Roblox.PlaceRuntimeEngine)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local engine = bridge.placeEngine()
	local base = Lute.fixture.host
	local host: Lute.FixturePlaceHost = {
		readFile = function(): string
			return source
		end,
		compile = base.compile,
		load = base.load,
		encodeJson = base.encodeJson,
		decodeJson = base.decodeJson,
	}
	local script = engine.newInstance("LocalScript", true)
	script.Name = "Subject"
	script.Parent = engine.service "ReplicatedFirst"
	local made = Roblox.createPlaceRuntime(
		engine,
		{ root = engine.game, scripts = { script }, sources = { [script] = "subject.client.luau" } },
		{
			aliases = {},
			cache = Roblox.createPlaceCache(host),
			host = host,
			client = { name = "Solo", userId = 1, viewport = { x = 800, y = 600 } },
		}
	)
	own(function()
		for index = #made.closeHandlers, 1, -1 do
			made.closeHandlers[index]()
		end
	end)
	made.runScript(script, "client")
	return made, engine
end

local function texts(engine: Roblox.PlaceRuntimeEngine): { string }
	local found: { string } = {}
	for _, entry in engine.diagnostics do
		table.insert(found, ("%s %s: %s"):format(entry.kind, entry.source, string.split(entry.text, "\n")[1]))
	end
	return found
end

local SUBJECT = "ReplicatedFirst.Subject"

describe("a host that reads or loads a module while its coroutine is suspended", function()
	it("holds the other scripts back until the load returns, as Studio does", function(own)
		local bridge = Lute.fixture.bridge()
		own(function()
			bridge.close()
		end)
		local engine = bridge.placeEngine()
		local base = Lute.fixture.host
		local files: { [string]: string } = {
			["a.luau"] = 'print("start") print(require(script.Parent.Root))',
			["b.luau"] = 'print("start") coroutine.wrap(function() print(require(script.Parent.Late)) end)() print("end")',
			["root.luau"] = 'print("root") return require("@code/part") + 1',
			["late.luau"] = 'task.wait() print("late") return "waited"',
			["code/part"] = "return 1",
			["broken.luau"] = "print(",
			["c.luau"] = "print(pcall(require, script.Parent.Broken))",
		}
		local host: Lute.FixturePlaceHost = {
			readFile = function(path: string): string
				task.wait(0.05)
				return assert(files[path], path)
			end,
			compile = base.compile,
			load = function(bytecode, name, environment)
				task.wait(0.05)
				return base.load(bytecode, name, environment)
			end,
			encodeJson = base.encodeJson,
			decodeJson = base.decodeJson,
		}
		local sources: { [Roblox.Instance]: string } = {}
		local scripts: { [string]: Roblox.Instance } = {}
		local paths: { [string]: string } =
			{ A = "a.luau", B = "b.luau", C = "c.luau", Root = "root.luau", Late = "late.luau", Broken = "broken.luau" }
		for name, path in paths do
			local object = engine.newInstance(if #name == 1 then "Script" else "ModuleScript", true)
			object.Name = name
			object.Parent = engine.service "ServerScriptService"
			sources[object], scripts[name] = path, object
		end
		local made = Roblox.createPlaceRuntime(engine, { root = engine.game, scripts = {}, sources = sources }, {
			aliases = { code = "code" },
			cache = Roblox.createPlaceCache(host),
			host = host,
		})
		for _, name in { "A", "C", "B" } do
			made.runScript(scripts[name], "server")
		end
		made.step(1 / 60)
		made.step(1 / 60)
		local syntax = "broken.luau:1: Expected identifier when parsing expression, got <eof>"
		expect(texts(engine)):toEqual {
			"print ServerScriptService.A: start",
			"print ServerScriptService.A: root",
			"print ServerScriptService.A: 2",
			"error broken.luau: " .. syntax,
			"print ServerScriptService.C: false Requested module experienced an error while loading: " .. syntax,
			"print ServerScriptService.B: start",
			"print ServerScriptService.B: end",
			"print ServerScriptService.B: late",
			"print ServerScriptService.B: waited",
		}
	end)
end)

describe("scripts of a single-client place", function()
	it("records errors of event handlers and delayed callbacks with their script", function(own)
		local made, engine = runtime(
			own,
			[[
				local bindable = Instance.new("BindableEvent")
				bindable.Event:Connect(function() error("handler", 0) end)
				bindable:Fire()
				task.delay(0.01, function() error("delayed", 0) end)
				task.wait(0.05)
				error("waited", 0)
			]]
		)
		for _ = 1, 6 do
			made.step(1 / 60)
		end
		expect(texts(engine)):toEqual {
			("error %s: handler"):format(SUBJECT),
			("error %s: delayed"):format(SUBJECT),
			("error %s: waited"):format(SUBJECT),
		}
	end)

	it("returns from a log handler that raises or prints, and records it once", function(own)
		local bodies: { [string]: number } =
			{ ["local missing = nil; missing.y = 1"] = 3, ['error("handler", 0)'] = 3, ['print("nested")'] = 4 }
		for body, recorded in bodies do
			for _, signal in { "LogService.MessageOut", "ScriptContext.Error" } do
				local service, event = string.match(signal, "(%a+)%.(%a+)")
				local made, engine = runtime(
					own,
					([[
						local bindable = Instance.new("BindableEvent")
						bindable.Event:Connect(function() error("raised", 0) end)
						local calls = 0
						game:GetService(%q)[%q]:Connect(function()
							calls += 1
							%s
						end)
						print("one")
						bindable:Fire()
						task.wait()
						script:SetAttribute("Calls", calls)
						script:SetAttribute("Lines", #game:GetService("LogService"):GetLogHistory())
					]]):format(assert(service), assert(event), body)
				)
				made.step(1 / 60)
				made.step(1 / 60)
				local script = assert(engine.service("ReplicatedFirst"):FindFirstChild "Subject")
				local logged = service == "LogService"
				expect(#engine.diagnostics):toBe(if logged then recorded else 2)
				expect(script:GetAttribute "Calls"):toBe(if logged then 2 else 0)
				expect(script:GetAttribute "Lines"):toBe(2)
			end
		end
	end)

	it("stops a place that writes lines or starts threads without an end in one frame", function(own)
		local loops: { [string]: string } = {
			["while true do print('line') end"] = "runaway_output: the place wrote more than 10000 lines in one frame",
			["while true do task.defer(function() end) end"] = "runaway_threads: more than 100000 threads wait",
			["while true do task.delay(1, function() end) end"] = "runaway_threads: more than 100000 threads wait",
			["while true do task.spawn(function() task.wait(1) end) end"] = "runaway_threads: more than 100000 threads wait",
			["local event = Instance.new('BindableEvent'); event.Event:Connect(function() event:Fire(); event:Fire(); error('again', 0) end); event:Fire()"] = "runaway_output: the place wrote more than 10000 lines in one frame",
		}
		for loop, text in loops do
			local made, engine = runtime(own, "task.wait()\n" .. loop)
			for _ = 1, 2 do
				local ok, failure = pcall(function(): nil
					made.step(1 / 60)
					return nil
				end)
				expect(ok):toBe(false)
				expect(tostring(failure)):toContain(text)
			end
			expect(#engine.diagnostics <= 10_001):toBe(true)
		end
	end)

	it("counts the lines of each frame on their own", function(own)
		local made, engine = runtime(own, "while true do for _ = 1, 6000 do print('line') end task.wait() end")
		made.step(1 / 60)
		made.step(1 / 60)
		expect(#engine.diagnostics):toBe(18_000)
	end)

	it("runs the signals of a frame in the measured engine order", function(own)
		local made, engine = runtime(own, "script:SetAttribute('Order', (function()\n" .. frameOrder .. "\nend)())")
		for _ = 1, 80 do
			made.step(1 / 60)
		end
		expect(texts(engine)):toEqual {}
		expect(assert(engine.service("ReplicatedFirst"):FindFirstChild "Subject"):GetAttribute "Order"):toBe "BindToRenderStep > RenderStepped > PreRender > PreAnimation > Stepped > PreSimulation > PostSimulation > Heartbeat"
	end)

	it("runs handlers, tree events and property events in the measured engine order", function(own)
		local made, engine = runtime(own, eventOrder)
		made.step(1 / 60)
		expect(texts(engine)):toEqual {}
	end)

	it("resumes deferred, delayed and waiting tasks at the measured points of a frame", function(own)
		local made, engine = runtime(own, "print((function()\n" .. taskOrder .. "\nend)())")
		for _ = 1, 60 do
			made.step(1 / 60)
		end
		expect(texts(engine)):toEqual { ("print %s: Immediate tasks ran in the measured order"):format(SUBJECT) }
	end)

	it("returns the time that passed from task.wait", function(own)
		local made, engine = runtime(
			own,
			[[
				local total, turns = 0, 0
				while total < 1 do
					total += task.wait()
					turns += 1
				end
				print(turns >= 60 and turns <= 61, math.abs(total - 1) < 0.02)
				print(math.round(task.wait(0.04) * 60), math.round(wait(0.49) * 60))
				local short = 0
				for _ = 1, 40 do
					if task.wait(0.2) < 0.2 then short += 1 end
				end
				print(short)
			]]
		)
		for _ = 1, 640 do
			made.step(1 / 60)
		end
		expect(texts(engine)):toEqual {
			"print " .. SUBJECT .. ": true true",
			"print " .. SUBJECT .. ": 3 30",
			"print " .. SUBJECT .. ": 0",
		}
	end)

	it("cancels a scheduled task", function(own)
		local made, engine = runtime(
			own,
			[[
				local cancelled = task.delay(0.01, function() print("late") end)
				local kept = task.delay(0.01, function() print("kept") end)
				task.cancel(cancelled)
			]]
		)
		made.step(0.1)
		expect(texts(engine)):toEqual { ("print %s: kept"):format(SUBJECT) }
	end)

	it("keeps the script context of a coroutine that waits", function(own)
		local made, engine = runtime(
			own,
			[[
				coroutine.wrap(function()
					task.wait(0.01)
					print(game:GetService("RunService"):IsClient())
				end)()
			]]
		)
		made.step(0.1)
		expect(texts(engine)):toEqual { ("print %s: true"):format(SUBJECT) }
	end)

	it("runs render steps by priority and then by name", function(own)
		local made, engine = runtime(
			own,
			[[
				local run = game:GetService("RunService")
				local first = true
				for name, priority in { c = 300, a = 200, b = 200, z = 100 } do
					run:BindToRenderStep(name, priority, function() if first then print(name, run:IsClient()) end end)
				end
				run:BindToRenderStep("end", 400, function() first = false end)
			]]
		)
		made.step(1 / 60)
		made.step(1 / 60)
		expect(texts(engine)):toEqual {
			("print %s: z true"):format(SUBJECT),
			("print %s: a true"):format(SUBJECT),
			("print %s: b true"):format(SUBJECT),
			("print %s: c true"):format(SUBJECT),
		}
	end)
end)

return nil
