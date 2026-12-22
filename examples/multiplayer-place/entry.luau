--!strict
--!nolint DeprecatedApi

local Case = require "./case"
local Probe = require "./probe"
local Entry = require "../../src/roblox/case-entry"
local Multi = require "../../src/roblox/multiplayer"

local show = Probe.show

local factory: Entry.Factory = function(host)
	assert(host == "simulator" or host == "studio", "this entry runs inside a simulated place or Studio")
	local simulated = host == "simulator"
	local globals = getfenv(0)
	local game, task, Instance = globals.game, globals.task, globals.Instance
	local storage = game:GetService "ReplicatedStorage"
	local players, workspace = game:GetService "Players", game:GetService "Workspace"
	local lobby = storage:WaitForChild "Lobby"
	local received: { string } = {}
	local origins: { [string]: number } = {}
	local departures = 0
	local deaths = 0
	local crate = globals.nothing

	players.RespawnTime = 1
	players.PlayerRemoving:Connect(function()
		departures += 1
	end)
	lobby.Event.OnServerEvent:Connect(function(player, value)
		table.insert(received, tostring(player.Name) .. " sent " .. show(value))
		lobby:SetAttribute("Score", 1)
		lobby.Event:FireClient(player, "reply")
		lobby:SetAttribute("Score", 2)
	end)
	lobby.Ask.OnServerInvoke = function(player, value, argument)
		if value == "fail" then
			error("the server refused", 0)
		end
		if value ~= "describe" then
			return "answers " .. show(value)
		end
		if type(argument) ~= "table" then
			return if argument == nil then "nil" else show { typeof(argument), argument == player }
		end
		local rows: { [string]: unknown } = { inherited = argument.inherited == nil }
		for key, item in argument do
			rows[typeof(key) .. " " .. tostring(key)] = item
		end
		return show(rows)
	end
	local function named(value: unknown)
		local player = players:FindFirstChild(value)
		assert(player, "missing player " .. tostring(value))
		return player
	end
	local function rootOf(value: unknown)
		return named(value).Character:WaitForChild "HumanoidRootPart"
	end

	local probes: { [string]: (value: unknown) -> unknown } = {
		containers = function(value: unknown): unknown
			local player = named(value)
			return {
				scripts = player:FindFirstChildOfClass "PlayerScripts" ~= nil,
				gui = player:FindFirstChildOfClass "PlayerGui" ~= nil,
				copied = player.PlayerGui:FindFirstChild "Kept" ~= nil,
			}
		end,
		received = function(): unknown
			return table.concat(received, "; ")
		end,
		announce = function(value: unknown): unknown
			lobby.Event:FireAllClients(value)
			return "sent"
		end,
		invoke = function(value: unknown): unknown
			assert(type(value) == "table")
			local fields = value
			local target, payload = nil, nil
			for key, item in fields do
				if key == "name" then
					target = item
				elseif key == "value" then
					payload = item
				end
			end
			local ok, answer = pcall(lobby.Ask.InvokeClient, lobby.Ask, named(target), payload)
			return { ok, if ok then answer else (string.find(tostring(answer), "the client refused", 1, true) ~= nil) }
		end,
		["answer later"] = function(): unknown
			task.delay(1, function()
				lobby.Late.OnServerInvoke = function(): string
					return "finally"
				end
			end)
			return "scheduled"
		end,
		queue = function(): unknown
			for index = 1, 3 do
				lobby.Queue:FireAllClients(index)
				lobby.Loose:FireAllClients(index)
			end
			return "sent"
		end,
		score = function(): unknown
			return lobby:GetAttribute "Score"
		end,
		["set score"] = function(value: unknown): unknown
			lobby:SetAttribute("Score", value)
			return "set"
		end,
		crate = function(value: unknown): unknown
			if value == "create" then
				crate = Instance.new "Model"
				crate.Name = "Crate"
				local lid = Instance.new "Part"
				lid.Name, lid.Anchored = "Lid", true
				lid.Position = globals.Vector3.new(0, 50, 40)
				lid.Parent = crate
				crate.Parent = workspace
			elseif value == "store" then
				crate.Parent = game:GetService "ServerStorage"
			elseif value == "return" then
				crate.Parent = workspace
			else
				crate:Destroy()
			end
			return value
		end,
		interface = function(value: unknown): unknown
			local gui = Instance.new "ScreenGui"
			gui.Name = "FromServer"
			gui.ResetOnSpawn = false
			gui.Parent = named(value).PlayerGui
			return "made"
		end,
		shifted = function(value: unknown): unknown
			local x = rootOf(value).Position.X
			assert(type(value) == "string")
			local origin = origins[value] or x
			origins[value] = origin
			return ("%d tens"):format(math.round((x - origin) / 10))
		end,
		respawn = function(value: unknown): unknown
			named(value):LoadCharacterAsync()
			return "respawned"
		end,
		kill = function(value: unknown): unknown
			local humanoid = named(value).Character:WaitForChild "Humanoid"
			humanoid.Died:Connect(function()
				deaths += 1
			end)
			humanoid.Health = 0
			return "killed"
		end,
		deaths = function(): unknown
			return deaths
		end,
		kick = function(value: unknown): unknown
			named(value):Kick "the example removes this client"
			return "kicked"
		end,
		departures = function(): unknown
			return departures
		end,
	}

	local sleep: (number) -> () = task.wait
	return {
		cases = { Case(sleep, not simulated) },
		now = os.clock,
		expectedErrors = {
			["multiplayer-place"] = {
				"the server refused",
				"the client refused",
				"the example removes this client",
			},
		},
		options = {
			executor = if simulated then "simulated-multiplayer" else "roblox-studio",
			bind = function(context)
				local remote = Instance.new "RemoteEvent"
				remote.Name = "VerifyActors"
				remote.Parent = storage
				context:defer(function()
					remote:Destroy()
				end)
				return Multi.server(context, {
					remote = remote,
					runId = "multiplayer-place",
					clients = 2,
					authorize = function(player)
						return player.Parent == players
					end,
					registry = { actions = {}, queries = { probe = Probe.endpoint(probes) } },
					engine = {
						studio = not simulated,
						simulated = simulated,
						context = "server",
						placeId = game.PlaceId,
						gameId = game.GameId,
						version = if simulated then "simulated" else globals.version(),
						now = os.clock,
					},
					sleep = sleep,
					deadlineSeconds = 30,
					armed = function()
						remote:SetAttribute("Armed", true)
					end,
				})
			end,
		},
	}
end

return factory
