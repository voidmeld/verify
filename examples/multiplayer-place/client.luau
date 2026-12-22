--!strict
--!nolint DeprecatedApi

local Probe = require "./probe"
local Roblox = require "../../src/roblox/multiplayer"

local show = Probe.show

return function()
	local globals = getfenv(0)
	local game, task, Instance = globals.game, globals.task, globals.Instance
	local storage = game:GetService "ReplicatedStorage"
	local players, workspace = game:GetService "Players", game:GetService "Workspace"
	local player = players.LocalPlayer
	local lobby = storage:WaitForChild "Lobby"
	local event, loose = lobby:WaitForChild "Event", lobby:WaitForChild "Loose"
	local ask, late, queue = lobby:WaitForChild "Ask", lobby:WaitForChild "Late", lobby:WaitForChild "Queue"
	local received: { string } = {}
	local scores: { string } = {}
	local crates: { string } = {}
	local queued: { string } = {}
	local characters: { string } = {}
	local departures: { string } = {}
	local deaths = 0
	local crate, kept, reset = globals.nothing, globals.nothing, globals.nothing

	event.OnClientEvent:Connect(function(...)
		table.insert(received, show { ... } .. " at score " .. show(lobby:GetAttribute "Score"))
	end)
	lobby:GetAttributeChangedSignal("Score"):Connect(function()
		table.insert(scores, show(lobby:GetAttribute "Score"))
	end)
	workspace.ChildAdded:Connect(function(child)
		if child.Name == "Crate" then
			crate = child
			table.insert(crates, "added with lid " .. tostring(child:FindFirstChild "Lid" ~= nil))
			child.Destroying:Connect(function()
				table.insert(crates, "destroying")
			end)
		end
	end)
	ask.OnClientInvoke = function(value: unknown): string
		task.wait(0.1)
		if value == "fail" then
			error("the client refused", 0)
		end
		return "answers " .. show(value)
	end
	players.PlayerRemoving:Connect(function(leaving)
		table.insert(departures, if leaving == player then "self" else "other")
	end)
	local function watch(character)
		table.insert(characters, "own " .. tostring(character.Name == player.Name))
		character:WaitForChild("Humanoid").Died:Connect(function()
			deaths += 1
		end)
	end
	if player.Character then
		task.spawn(watch, player.Character)
	end
	player.CharacterAdded:Connect(watch)

	local function other()
		for _, candidate in players:GetPlayers() do
			if candidate ~= player then
				return candidate
			end
		end
		return nil
	end
	local function arguments(kind: unknown): unknown
		if kind == "table" then
			local items = setmetatable({ list = { 1, 2 }, call = print }, { __index = { inherited = true } })
			return items
		elseif kind == "local instance" then
			local folder = Instance.new "Folder"
			folder.Parent = workspace
			return folder
		elseif kind == "instance key" then
			return { [lobby] = true }
		elseif kind == "player" then
			return player
		elseif kind == "mixed table" then
			return { "first", name = "second" }
		elseif kind == "table with a gap" then
			return { [1] = "first", [3] = "third" }
		elseif kind == "numeric dictionary" then
			return { [500] = "far" }
		elseif kind == "function in an array" then
			return { "first", print, "third" }
		end
		return nil
	end

	local probes: { [string]: (value: unknown) -> unknown } = {
		identity = function(): unknown
			return player.Name
		end,
		isolation = function(): unknown
			local neighbour = other()
			return {
				gui = neighbour ~= nil and neighbour:FindFirstChildOfClass "PlayerGui" ~= nil,
				scripts = neighbour ~= nil and neighbour:FindFirstChildOfClass "PlayerScripts" ~= nil,
				backpack = neighbour ~= nil and neighbour:FindFirstChildOfClass "Backpack" ~= nil,
				storage = #game:GetService("ServerStorage"):GetChildren(),
			}
		end,
		fire = function(value: unknown): unknown
			event:FireServer(value)
			return "sent"
		end,
		received = function(): unknown
			local copy = table.clone(received)
			table.clear(received)
			return copy
		end,
		scores = function(): unknown
			local copy = table.clone(scores)
			table.clear(scores)
			return copy
		end,
		score = function(): unknown
			return lobby:GetAttribute "Score"
		end,
		scribble = function(value: unknown): unknown
			lobby:SetAttribute("Score", value)
			local mine = Instance.new "Folder"
			mine.Name = "Scribble"
			mine.Parent = lobby
			return "local"
		end,
		scribbled = function(): unknown
			return lobby:FindFirstChild "Scribble" ~= nil
		end,
		invoke = function(value: unknown): unknown
			local ok, answer = pcall(ask.InvokeServer, ask, value)
			return { ok, if ok then answer else (string.find(tostring(answer), "the server refused", 1, true) ~= nil) }
		end,
		argument = function(kind: unknown): unknown
			return ask:InvokeServer("describe", arguments(kind))
		end,
		late = function(): unknown
			local started = os.clock()
			local answer = late:InvokeServer()
			return { answer, os.clock() - started > 0.3 }
		end,
		listen = function(): unknown
			queue.OnClientEvent:Connect(function(value)
				table.insert(queued, show(value))
			end)
			loose.OnClientEvent:Connect(function(value)
				table.insert(queued, "loose " .. show(value))
			end)
			task.wait(0.3)
			return queued
		end,
		crates = function(): unknown
			local copy = table.clone(crates)
			table.clear(crates)
			return copy
		end,
		["same crate"] = function(): unknown
			local current = workspace:FindFirstChild "Crate"
			return { present = current ~= nil, same = current ~= nil and current == crate }
		end,
		["remember crate"] = function(): unknown
			crate = workspace:FindFirstChild "Crate"
			return crate ~= nil
		end,
		["crate parent"] = function(): unknown
			return if crate == nil then "none" else tostring(crate.Parent ~= nil)
		end,
		["server interface"] = function(): unknown
			local neighbour = other()
			local gui = if neighbour then neighbour:FindFirstChildOfClass "PlayerGui" else nil
			return {
				own = player.PlayerGui:FindFirstChild "FromServer" ~= nil,
				other = gui ~= nil and gui:FindFirstChild "FromServer" ~= nil,
			}
		end,
		["remember interface"] = function(): unknown
			kept, reset = player.PlayerGui:FindFirstChild "Kept", player.PlayerGui:FindFirstChild "Reset"
			return { kept ~= nil, reset ~= nil }
		end,
		interface = function(): unknown
			return {
				kept = player.PlayerGui:FindFirstChild "Kept" == kept,
				reset = player.PlayerGui:FindFirstChild "Reset" == reset,
			}
		end,
		characters = function(): unknown
			local copy = table.clone(characters)
			table.clear(characters)
			return copy
		end,
		deaths = function(): unknown
			return deaths
		end,
		shift = function(value: unknown): unknown
			local target = if value == "own" then player else other()
			local root = target.Character:WaitForChild "HumanoidRootPart"
			root.CFrame += globals.Vector3.new(30, 0, 0)
			return "moved"
		end,
		departures = function(): unknown
			return departures
		end,
	}

	local remote = storage:WaitForChild "VerifyActors"
	while not remote:GetAttribute "Armed" do
		task.wait()
	end
	Roblox.client {
		remote = remote,
		runId = "multiplayer-place",
		registry = { actions = {}, queries = { probe = Probe.endpoint(probes) } },
		capabilities = { "query:probe" },
		now = os.clock,
		spawn = task.spawn,
	}
end
