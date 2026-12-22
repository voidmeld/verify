--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Core = require "../src/core"
local Lute = require "../src/lute"
local Native = require "../src/roblox/experience-host"
local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Instance = Roblox.Instance

local function find(root: Instance, path: string): Instance
	local current = root
	for name in string.gmatch(path, "[^%.]+") do
		current = assert(current:FindFirstChild(name), "missing " .. name .. " in " .. current:GetFullName())
	end
	return current
end

local function printed(place: Roblox.MultiplayerPlace, actor: string): { string }
	local lines: { string } = {}
	for _, entry in place.diagnostics() do
		if entry.actor == actor and entry.kind == "print" then
			table.insert(lines, entry.text)
		end
	end
	return lines
end

local function names(objects: { Instance }): { string }
	local found: { string } = {}
	for _, object in objects do
		table.insert(found, tostring(object.Name))
	end
	table.sort(found)
	return found
end

local function failure(body: () -> ()): string
	local ok, reason = pcall(function(): nil
		body()
		return nil
	end)
	expect(ok):toBe(false)
	return tostring(reason)
end

local ROLL = [[
	local players = game:GetService("Players")
	players.PlayerAdded:Connect(function(player) print("+" .. player.Name) end)
	players.PlayerRemoving:Connect(function(player) print("-" .. player.Name) end)
]]

describe("lifecycle of a multiplayer place", function()
	it("boots the server once and takes every client through the same stages", function(own)
		local stages: { string } = {}
		local place = boot(own, { ["server/roll.server.luau"] = ROLL }, {
			observe = function(stage, view)
				table.insert(stages, stage .. ":" .. view.actor)
			end,
		})
		expect(stages[1]):toBe "server:server"
		for _, actor in { "client-1", "client-2" } do
			local own_stages: { string } = {}
			for _, stage in stages do
				if string.find(stage, actor, 1, true) then
					table.insert(own_stages, stage)
				end
			end
			expect(own_stages):toEqual { "player:" .. actor, "client:" .. actor, "character:" .. actor }
			expect(place.client(actor).stage()):toBe "character"
		end
		expect(printed(place, "server")):toEqual { "+Ada", "+Bo" }
		expect(#place.server.scripts()):toBe(1)
	end)

	it("lets a client join late and shows it the state that built up before", function(own)
		local place = boot(own, {
			["server/roll.server.luau"] = ROLL,
			["client/roll.client.luau"] = ROLL .. [[
				for _, player in players:GetPlayers() do print("=" .. player.Name) end
				print("score", workspace:GetAttribute("Score"))
			]],
		})
		place.server.run(function()
			place.server.engine.service("Workspace"):SetAttribute("Score", 7)
		end)
		place.sleep(0.2)
		local late = place.join { name = "Cy", userId = 3 }
		expect(late.stage()):toBe "server"
		place.settle()
		expect(late.actor):toBe "client-3"
		expect(printed(place, "client-3")):toEqual { "=Cy", "=Ada", "=Bo", "score 7" }
		expect(printed(place, "client-1")):toEqual { "=Ada", "=Bo", "score nil", "+Cy" }
		expect(names(late.engine.service("Players"):GetChildren())):toEqual { "Ada", "Bo", "Cy" }
		expect(late.player.Character):toBe(late.engine.service("Workspace"):FindFirstChild "Cy")
		expect(find(late.engine.service "Workspace", "Ada"):FindFirstChild "Humanoid" == nil):toBe(false)
	end)

	it(
		"removes a leaving client from the server and the others, and gives a rejoining one a fresh client",
		function(own)
			local place = boot(own, {
				["server/roll.server.luau"] = ROLL .. [[
				players.PlayerAdded:Connect(function(player) player:SetAttribute("Visits", 1) end)
			]],
				["client/roll.client.luau"] = ROLL .. [[
				local State = require(game:GetService("ReplicatedStorage").State)
				State.count += 1
				print("count", State.count)
				game:GetService("RunService").Heartbeat:Connect(function() State.beats += 1 end)
			]],
				["shared/State.luau"] = "return { count = 0, beats = 0 }",
			})
			local bo = place.client "client-2"
			local old = bo.serverPlayer
			place.disconnect "client-2"
			place.sleep(0.1)
			expect(bo.stage()):toBe "disconnected"
			expect(old.Parent):toBe(nil)
			expect(place.server.engine.service("Workspace"):FindFirstChild "Bo"):toBe(nil)
			expect(place.client("client-1").engine.service("Workspace"):FindFirstChild "Bo"):toBe(nil)
			expect(printed(place, "server")):toEqual { "+Ada", "+Bo", "-Bo" }
			expect(printed(place, "client-1")):toEqual { "count 1", "-Bo" }
			expect(failure(function()
				place.client "client-2"
			end)):toBe "actor unavailable: client-2"
			expect(failure(function()
				bo.run(function() end)
			end)):toBe "actor unavailable: client-2"
			expect(bo.bridge.environment.liveConnections()):toBe(0)

			local back = place.rejoin "client-2"
			place.settle()
			expect(back.actor):toBe "client-2"
			expect(back.serverPlayer == old):toBe(false)
			expect(back.engine == bo.engine):toBe(false)
			expect(printed(place, "client-2")):toEqual { "count 1", "count 1" }
			expect(back.serverPlayer:GetAttribute "Visits"):toBe(1)
			expect(failure(function()
				place.rejoin "client-2"
			end)):toContain "client-2 is already connected"
			expect(failure(function()
				place.join { name = "Ada again", userId = 1 }
			end)):toContain "userId 1 is already connected"
		end
	)

	it("respawns with fresh character scripts, interface and pack, and stops the scripts of the old ones", function(own)
		local place = boot(own, {
			["character/body.client.luau"] = [[
				local player = game:GetService("Players").LocalPlayer
				print("body", script.Parent == player.Character)
				game:GetService("RunService").Heartbeat:Connect(function()
					player:SetAttribute("Bodies", (player:GetAttribute("Bodies") or 0) + 1)
				end)
			]],
			["gui/panel.client.luau"] = 'print("panel", script.Parent.Name)',
			["pack/tool.client.luau"] = 'print("tool", script.Parent.Name)',
		})
		local ada = place.client "client-1"
		expect(printed(place, "client-1")):toEqual { "tool Backpack", "body true", "panel PlayerGui" }
		local before = ada.player.Character
		ada.player:SetAttribute("Bodies", 0)
		place.step()
		expect(ada.player:GetAttribute "Bodies"):toBe(1)
		place.respawn "client-1"
		place.sleep(0.1)
		expect(ada.player.Character == before):toBe(false)
		expect(#printed(place, "client-1")):toBe(6)
		expect(#ada.playerGui:GetChildren()):toBe(1)
		ada.player:SetAttribute("Bodies", 0)
		place.step()
		expect(ada.player:GetAttribute "Bodies"):toBe(1)
		expect(printed(place, "client-2")):toEqual { "tool Backpack", "body true", "panel PlayerGui" }
	end)

	it("keeps interfaces with ResetOnSpawn off through a respawn", function(own)
		local place = boot(own, {}, nil, {
			StarterGui = {
				["$className"] = "StarterGui",
				Kept = { ["$className"] = "ScreenGui", ["$properties"] = { ResetOnSpawn = false } },
				Reset = { ["$className"] = "ScreenGui", ["$properties"] = { ResetOnSpawn = true } },
			},
		})
		local ada = place.client "client-1"
		local kept, reset = find(ada.playerGui, "Kept"), find(ada.playerGui, "Reset")
		place.respawn "client-1"
		place.sleep(0.1)
		expect(names(ada.playerGui:GetChildren())):toEqual { "Kept", "Reset" }
		expect(find(ada.playerGui, "Kept")):toBe(kept)
		expect(find(ada.playerGui, "Reset") == reset):toBe(false)
	end)

	it("reports a death on both sides and respawns after RespawnTime", function(own)
		local place = boot(own, {
			["character/body.client.luau"] = [[
				script.Parent:WaitForChild("Humanoid").Died:Connect(function() print("died here") end)
			]],
		})
		local ada = place.client "client-1"
		local server = place.server.engine
		server.service("Players").RespawnTime = 2
		local character = find(server.service "Workspace", "Ada")
		local humanoid = find(character, "Humanoid")
		local deaths = 0
		server.environment.event(humanoid, "Died"):Connect(function()
			deaths += 1
		end)
		place.server.run(function()
			humanoid.Health = 0
			humanoid.Health = -1
		end)
		place.sleep(1)
		expect(deaths):toBe(1)
		expect(printed(place, "client-1")):toEqual { "died here" }
		expect(ada.serverPlayer.Character):toBe(character)
		place.sleep(1.2)
		expect(ada.serverPlayer.Character == character):toBe(false)
		expect(find(server.service "Workspace", "Ada.Humanoid").Health):toBe(100)
	end)

	it("runs each script once on the side that its RunContext names, and again when it is enabled", function(own)
		local place = boot(own, {}, nil, {
			ReplicatedStorage = {
				["$className"] = "ReplicatedStorage",
				OnClient = { ["$path"] = "OnClient.server.luau", ["$properties"] = { RunContext = "Client" } },
				OnServer = { ["$path"] = "OnServer.server.luau", ["$properties"] = { RunContext = "Server" } },
				Legacy = { ["$path"] = "Legacy.server.luau" },
			},
			Workspace = {
				["$className"] = "Workspace",
				Later = {
					["$path"] = "Later.server.luau",
					["$properties"] = { RunContext = "Client", Enabled = false },
				},
			},
		}, {
			["OnClient.server.luau"] = "print('client context')",
			["OnServer.server.luau"] = "print('server context')",
			["Legacy.server.luau"] = "print('legacy')",
			["Later.server.luau"] = "print('later')",
		})
		expect(printed(place, "server")):toEqual { "server context" }
		expect(printed(place, "client-1")):toEqual { "client context" }
		place.server.run(function()
			find(place.server.engine.service "Workspace", "Later").Enabled = true
		end)
		place.sleep(0.1)
		expect(printed(place, "client-1")):toEqual { "client context", "later" }
		expect(printed(place, "client-2")):toEqual { "client context", "later" }
		expect(printed(place, "server")):toEqual { "server context" }
	end)

	it("leaves character loading to the server when CharacterAutoLoads is off", function(own)
		local place = boot(own, {
			["server/late.server.luau"] = [[
				local players = game:GetService("Players")
				players.CharacterAutoLoads = false
				players.PlayerAdded:Connect(function(player)
					task.wait(1)
					player:LoadCharacterAsync()
				end)
			]],
			["gui/panel.client.luau"] = 'print("panel")',
		})
		local ada = place.client "client-1"
		expect(ada.stage()):toBe "client"
		expect(ada.player.Character):toBe(nil)
		expect(printed(place, "client-1")):toEqual {}
		place.sleep(1.2)
		expect(ada.stage()):toBe "character"
		expect(printed(place, "client-1")):toEqual { "panel" }
	end)

	it("disconnects a kicked client at the end of the frame", function(own)
		local place = boot(own, { ["server/roll.server.luau"] = ROLL }, { keepLines = true })
		local bo = place.client "client-2"
		place.server.run(function()
			place.server.engine.environment.method(bo.serverPlayer, "Kick")(bo.serverPlayer, "bye")
		end)
		place.step()
		expect(#place.clients()):toBe(1)
		local ada = place.client "client-1"
		ada.engine.environment.scheduler.spawn(function()
			ada.engine.environment.method(ada.player, "Kick")(ada.player)
		end)
		place.step()
		expect(#place.clients()):toBe(0)
		expect(printed(place, "server")):toEqual { "+Ada", "+Bo", "-Bo", "-Ada" }
	end)
end)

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
