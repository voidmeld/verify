--!strict

local Test = require "./harness"
local Brief = require "./brief"
local failure, find = Brief.failure, Brief.find
local describe, it, expect = Test.describe, Test.it, Test.expect
local Core = require "../src/core"
local Lute = require "../src/lute"
local Native = require "../src/roblox/experience-host"
local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
local ROLL, printed = W.ROLL, W.printed

describe("running a multiplayer place", function()
	it("repeats a whole run exactly, including random values and unique ids", function(own)
		local sources = {
			["server/a.server.luau"] = [[
				local http = game:GetService("HttpService")
				local event = Instance.new("RemoteEvent")
				event.Name = "Event"
				event.Parent = game:GetService("ReplicatedStorage")
				event.OnServerEvent:Connect(function(player, value)
					print(player.Name, value, math.random(1, 1000), http:GenerateGUID(false), os.time(), os.clock())
				end)
			]],
			["client/b.client.luau"] = [[
				local event = game:GetService("ReplicatedStorage"):WaitForChild("Event")
				for _ = 1, 5 do
					event:FireServer(Random.new():NextInteger(1, 1000))
					task.wait(math.random() * 0.2)
				end
			]],
		}
		local function run(seed: number): string
			local place =
				boot(own, sources, { seed = seed, network = { delaySeconds = { minimum = 0, maximum = 0.2 } } })
			place.sleep(2)
			return table.concat(printed(place, "server"), "\n")
		end
		local first = run(1)
		expect(#string.split(first, "\n")):toBe(10)
		expect(run(1)):toBe(first)
		expect(run(2) == first):toBe(false)
	end)

	it("reports handler, delayed and script errors with their actor", function(own)
		local place = boot(own, {
			["client/bad.client.luau"] = [[
				if game:GetService("Players").LocalPlayer.Name ~= "Bo" then return end
				task.delay(0.1, function() error("delayed", 0) end)
				local bindable = Instance.new("BindableEvent")
				bindable.Event:Connect(function() error("handler", 0) end)
				bindable:Fire()
				error("script", 0)
			]],
		}, { keepLines = true })
		place.sleep(0.2)
		local source = "Players.Bo.PlayerScripts.bad"
		expect(place.lines()):toEqual {
			("error client-2 %s: handler"):format(source),
			("error client-2 %s: script"):format(source),
			("error client-2 %s: delayed"):format(source),
		}
	end)

	it("binds named cases to its actors like the native coordinator", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = [[
				local event = Instance.new("RemoteEvent")
				event.Name = "Add"
				event.Parent = game:GetService("ReplicatedStorage")
				workspace:SetAttribute("Total", 0)
				event.OnServerEvent:Connect(function(_, amount) workspace:SetAttribute("Total", workspace:GetAttribute("Total") + amount) end)
			]],
		})
		local add = Core.operation {
			kind = "action",
			name = "add",
			input = function(value: unknown): number
				assert(type(value) == "number")
				return value
			end,
			output = function(value: unknown): nil
				assert(value == nil)
				return nil
			end,
		}
		local total = Core.operation {
			kind = "query",
			name = "total",
			input = function(value: unknown): nil
				assert(value == nil)
				return nil
			end,
			output = function(value: unknown): number
				assert(type(value) == "number")
				return value
			end,
		}
		local function totalQuery(actor: Roblox.MultiplayerPlaceActor): Native.Endpoint
			return Core.bindOperation(total, function(): number
				local value = actor.engine.service("Workspace"):GetAttribute "Total"
				assert(type(value) == "number")
				return value
			end)
		end
		local report = Core.runCase(
			{
				id = "shared-total",
				name = "two clients add to one total",
				timeoutSeconds = 10,
				run = function(context: Core.Context)
					context:perform("client-1", add, 2)
					context:perform("client-2", add, 3)
					for _, actor in { "server", "client-1", "client-2" } do
						context:await(actor, total, nil, function(value)
							return value == 5
						end, 0.02)
					end
				end,
			},
			place.host {
				server = { actions = {}, queries = { total = totalQuery(place.server) } },
				client = function(client)
					local remote = find(client.engine.service "ReplicatedStorage", "Add")
					return {
						actions = {
							add = Core.bindOperation(add, function(value: number): nil
								client.engine.environment.method(remote, "FireServer")(remote, value)
								return nil
							end),
						},
						queries = { total = totalQuery(client) },
					}
				end,
			}
		)
		expect(report.failed):toBe(0)
		expect(report.passed):toBe(1)
		expect(report.executor):toBe "simulated-multiplayer"
		place.step()
		place.close()
		expect(failure(function()
			place.step()
		end)):toContain "the multiplayer place is closed"
	end)

	it("gives a client that joined or rejoined after the host its own operations", function(own)
		local place = boot(own, {})
		local whoami = Core.operation {
			kind = "query",
			name = "whoami",
			input = function(value: unknown): nil
				assert(value == nil)
				return nil
			end,
			output = function(value: unknown): string
				assert(type(value) == "string")
				return value
			end,
		}
		local function answer(text: string): Native.Registry
			return {
				actions = {},
				queries = {
					whoami = Core.bindOperation(whoami, function(): string
						return text
					end),
				},
			}
		end
		local bound = 0
		local host = place.host {
			server = answer "server",
			client = function(client)
				bound += 1
				return answer(("%s %s %d"):format(client.actor, client.subject.name, bound))
			end,
		}
		local function ask(actor: string): unknown
			return host.invoke { kind = "query", actor = actor, name = "whoami", deadline = host.now() + 1 }
		end
		expect(ask "client-1"):toBe "client-1 Ada 1"
		expect(ask "client-1"):toBe "client-1 Ada 1"
		place.join { name = "Cy", userId = 3 }
		place.disconnect "client-1"
		place.rejoin "client-1"
		place.settle()
		expect(ask "client-3"):toBe "client-3 Cy 3"
		expect(ask "client-1"):toBe "client-1 Ada 4"
		expect(ask "server"):toBe "server"
		expect(table.find(host.capabilities, "client-3:query:whoami") ~= nil):toBe(true)
	end)

	it("refuses an operation that needs a capability which the host lacks", function(own)
		local place = boot(own, {})
		local host = place.host {
			server = {
				actions = {},
				queries = {
					frame = {
						run = function(): string
							return "taken"
						end,
						requires = { "capture" },
					},
				},
			},
		}
		expect(failure(function()
			host.invoke { kind = "query", actor = "server", name = "frame", deadline = host.now() + 1 }
		end)):toContain "unavailable capability capture"
		expect(failure(function()
			host.invoke { kind = "query", actor = "client-1", name = "frame", deadline = host.now() + 1 }
		end)):toContain "unavailable query frame"
	end)

	it("waits for BindToClose callbacks and then returns", function(own)
		local place = boot(own, {
			["server/save.server.luau"] = [[
				game:BindToClose(function()
					task.wait(2)
					print("saved")
				end)
				game:BindToClose(function() print("closing") end)
			]],
		})
		local before = place.now()
		place.close()
		expect(printed(place, "server")):toEqual { "closing", "saved" }
		expect(place.now() - before >= 2):toBe(true)
	end)

	it("raises after the cleanup when a BindToClose callback never ends", function(own)
		local place = boot(own, {
			["server/save.server.luau"] = [[
				game:BindToClose(function() while true do task.wait(1) end end)
				game:BindToClose(function() error("no store") end)
			]],
		})
		expect(failure(place.close)):toContain "1 BindToClose callback(s) did not finish within 30 simulated seconds"
		expect(place.server.bridge.accounting().connections):toBe(0)
		expect(#place.lines()):toBe(1)
		expect(place.lines()[1]):toContain "no store"
	end)

	it("names the client that did not settle and the bridge that ignored its options", function(own)
		expect(failure(function()
			boot(own, {}, { network = { delaySeconds = 5 }, settleSeconds = 1 })
		end)):toContain "client-1 at stage server, client-2 at stage server"
		local host = Lute.fixture.host
		local ok, reason = pcall(function(): unknown
			return Roblox.bootMultiplayerPlace({
				projectPath = "examples/place-boot/default.project.json",
				identity = { universeId = 0, placeId = 0, placeVersion = 0 },
				aliases = {},
				engineProvidedInput = false,
			}, {
				newBridge = function()
					return Lute.fixture.bridge()
				end,
				cache = Roblox.createPlaceCache(host),
				host = host,
				files = Lute.fixture.files,
			})
		end)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "newBridge must pass options.scheduler"
	end)

	it("releases every connection when it closes", function(own)
		local place = boot(own, { ["client/roll.client.luau"] = ROLL, ["server/roll.server.luau"] = ROLL })
		local bridges = { place.server.bridge }
		for _, client in place.clients() do
			table.insert(bridges, client.bridge)
		end
		place.close()
		place.close()
		for _, bridge in bridges do
			expect(bridge.accounting().connections):toBe(0)
		end
	end)
end)

return nil
