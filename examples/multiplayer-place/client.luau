--!strict
--!nolint DeprecatedApi

local Order = require "./order"
local Probe = require "./probe"
local Roblox = require "../../src/roblox/multiplayer"

type Point = { read X: number, read Y: number, read Z: number }

local show = Probe.show

return function(own: { read Name: string }?)
	if Order.beats(own, "client") then
		return
	end
	local globals = getfenv(0)
	local game, task, Instance = globals.game, globals.task, globals.Instance
	local storage = game:GetService "ReplicatedStorage"
	local players, workspace = game:GetService "Players", game:GetService "Workspace"
	local player = players.LocalPlayer
	local before = player.Character == nil
	do
		local gui = Instance.new "ScreenGui"
		gui.Name = "Before"
		gui.Parent = player:WaitForChild "PlayerGui"
	end
	local lobby = storage:WaitForChild "Lobby"
	local event, loose = lobby:WaitForChild "Event", lobby:WaitForChild "Loose"
	local ask, late, queue = lobby:WaitForChild "Ask", lobby:WaitForChild "Late", lobby:WaitForChild "Queue"
	local received: { string } = {}
	local scores: { string } = {}
	local crates: { string } = {}
	local distinct: { [unknown]: boolean } = {}
	local queued: { string } = {}
	local characters: { string } = {}
	local departures: { string } = {}
	local deaths = 0
	local walking = false
	local traced = Order.trace()
	local body = globals.nothing
	local spawns: { unknown } = {}
	local crate, held = globals.nothing, globals.nothing
	local kept, reset = globals.nothing, globals.nothing
	local early = game:GetService("ReplicatedFirst"):WaitForChild "OrderEarly1"
	Instance.new("Folder", early).Name = "Mine"

	event.OnClientEvent:Connect(function(...)
		local first = ...
		if type(first) == "table" then
			table.insert(
				received,
				("%d items: %s, %s, %s"):format(#first, show(first[1]), show(first[2]), show(first[3]))
			)
			return
		end
		table.insert(received, show { ... } .. " at score " .. show(lobby:GetAttribute "Score"))
	end)
	lobby:GetAttributeChangedSignal("Score"):Connect(function()
		table.insert(scores, show(lobby:GetAttribute "Score"))
	end)
	workspace.ChildAdded:Connect(function(child)
		if child.Name == "Crate" then
			crate = child
			distinct[child] = true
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
		table.insert(spawns, Probe.copies(player))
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
	local keys: { [string]: unknown } = {
		["boolean key"] = true,
		["EnumItem key"] = globals.Enum.KeyCode.A,
		["Vector3 key"] = globals.Vector3.new(1, 2, 3),
		["Vector2 key"] = globals.Vector2.new(1, 2),
		["Color3 key"] = globals.Color3.new(1, 0, 0.5),
		["CFrame key"] = globals.CFrame.new(1, 2, 3),
		["UDim key"] = globals.UDim.new(1, 2),
		["UDim2 key"] = globals.UDim2.new(1, 2, 3, 4),
		["BrickColor key"] = globals.BrickColor.new "Bright red",
		["NumberRange key"] = globals.NumberRange.new(1, 2),
		["Rect key"] = globals.Rect.new(1, 2, 3, 4),
		["Font key"] = globals.Font.fromName "Arial",
		["Ray key"] = globals.Ray.new(globals.Vector3.zero, globals.Vector3.one),
		["Vector3int16 key"] = globals.Vector3int16.new(1, 2, 3),
		["Vector2int16 key"] = globals.Vector2int16.new(1, 2),
		["fraction key"] = 1.5,
		["table key"] = {},
		["function key"] = print,
		["thread key"] = coroutine.create(function() end),
		["buffer key"] = buffer.create(1),
	}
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
		elseif type(kind) == "string" and keys[kind] ~= nil then
			return { [keys[kind]] = "value" }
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
			local ok, answer = pcall(ask.InvokeServer, ask, "describe", arguments(kind))
			return if ok then answer else "raises " .. tostring(answer)
		end,
		late = function(): unknown
			local started = os.clock()
			local answer = late:InvokeServer()
			return { answer, os.clock() - started > 0.3 }
		end,
		flood = function(value: unknown): unknown
			for index = 1, if type(value) == "number" then value else 0 do
				loose:FireServer(index)
			end
			return "sent"
		end,
		dropped = function(name: unknown): unknown
			return Probe.dropped(game, name)
		end,
		glance = function(): unknown
			local heard: { string } = {}
			local connection = lobby.Shy.OnClientEvent:Connect(function(value)
				table.insert(heard, show(value))
			end)
			ask:InvokeServer "glance"
			task.wait(0.5)
			connection:Disconnect()
			return heard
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
		["distinct crates"] = function(): unknown
			local count = 0
			for _ in distinct do
				count += 1
			end
			return count
		end,
		["mark parcel"] = function(value: unknown): unknown
			local parcel = workspace:WaitForChild "Parcel"
			parcel:SetAttribute("Mark", "local")
			parcel:SetAttribute("Version", 9)
			parcel.Value = "local"
			parcel.Archivable = false
			parcel:AddTag "Local"
			Instance.new("Folder", parcel).Name = "Extra"
			parcel.Inside.Value = "local"
			held = if value == "hold" then parcel else globals.nothing
			return "marked"
		end,
		parcel = function(): unknown
			local parcel = workspace:FindFirstChild "Parcel"
			if parcel == nil then
				return "none"
			end
			local inside = parcel:FindFirstChild "Inside"
			return {
				mark = parcel:GetAttribute "Mark",
				version = parcel:GetAttribute "Version",
				value = parcel.Value,
				archivable = parcel.Archivable,
				tagged = parcel:HasTag "Local",
				extra = parcel:FindFirstChild "Extra" ~= nil,
				inside = if inside then inside.Value else "missing",
				children = Probe.names(parcel),
			}
		end,
		first = function(): unknown
			local first = game:GetService "ReplicatedFirst"
			local early = first:FindFirstChild "Early"
			return {
				late = first:FindFirstChild "LateFirst" ~= nil,
				early = early ~= nil,
				changed = early ~= nil and early:GetAttribute "Changed" == true,
				children = if early then Probe.names(early) else "none",
			}
		end,
		["first copy"] = function(): unknown
			return {
				children = Probe.names(early),
				parent = tostring(early.Parent),
				same = early == workspace:FindFirstChild "OrderEarly1",
			}
		end,
		["first tree"] = function(): unknown
			local tree: { [string]: unknown } = {}
			for _, child in game:GetService("ReplicatedFirst"):GetChildren() do
				if string.sub(child.Name, 1, 5) == "Order" then
					tree[child.Name] = Probe.names(child)
				end
			end
			return tree
		end,
		nested = function(): unknown
			local box = workspace:FindFirstChild "NestedBox"
			return if box then Probe.names(box) else "none"
		end,
		["held parcel"] = function(): unknown
			return {
				same = held == workspace:FindFirstChild "Parcel",
				parent = tostring(held.Parent),
				children = Probe.names(held),
			}
		end,
		["make interfaces"] = function(): unknown
			local interfaces: { [string]: boolean } = { Mine = true, MineKept = false }
			for name, resets in interfaces do
				local gui = Instance.new "ScreenGui"
				gui.Name = name
				gui.ResetOnSpawn = resets
				gui.Parent = player.PlayerGui
			end
			return "made"
		end,
		["local interfaces"] = function(): unknown
			return {
				mine = player.PlayerGui:FindFirstChild "Mine" ~= nil,
				kept = player.PlayerGui:FindFirstChild "MineKept" ~= nil,
			}
		end,
		["interface before spawn"] = function(): unknown
			return { before = before, present = player.PlayerGui:FindFirstChild "Before" ~= nil }
		end,
		["interfaces at spawn"] = function(): unknown
			return spawns
		end,
		copies = function(): unknown
			return Probe.copies(player)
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
		where = function(name: unknown): unknown
			local walker = players:FindFirstChild(name)
			return ("%.2f"):format(walker.Character.HumanoidRootPart.Position.X)
		end,
		anchor = function(value: unknown): unknown
			player.Character.HumanoidRootPart.Anchored = value == "on"
			return value
		end,
		walk = function(value: unknown): unknown
			walking = value == "start"
			if walking then
				local root = player.Character.HumanoidRootPart
				local height = root.Position.Y
				task.spawn(function()
					while walking do
						local seconds = game:GetService("RunService").Heartbeat:Wait()
						local at = root.Position
						root.AssemblyLinearVelocity = globals.Vector3.zero
						root.CFrame = globals.CFrame.new(at.X + 20 * seconds, height, at.Z)
					end
				end)
			end
			return value
		end,
		properties = function(): unknown
			local block = workspace:WaitForChild "Block"
			local function near(at: Point, x: number, y: number, z: number): boolean
				return math.abs(at.X - x) + math.abs(at.Y - y) + math.abs(at.Z - z) < 0.01
			end
			return {
				position = near(block.Position, 4, 80, 80),
				orientation = near(block.Orientation, 0, 90, 0),
				attachment = near(block.Attachment.Position, 1, 2, 3),
				turned = near(block.Attachment.Orientation, 0, 45, 0),
				transparency = block.Transparency,
				localTransparency = block.LocalTransparencyModifier,
				decal = block.Decal.LocalTransparencyModifier,
				archivable = block.Archivable,
				volume = block.Sound.Volume,
				timePosition = block.Sound.TimePosition,
				camera = workspace.CurrentCamera.FieldOfView == 33,
				respawnTime = players.RespawnTime,
				walkSpeed = player.Character.Humanoid.WalkSpeed,
			}
		end,
		departures = function(): unknown
			return departures
		end,
		traced = function(): unknown
			return traced()
		end,
		["script beats"] = function(): unknown
			return Order.beating(player)
		end,
		["move script"] = function(value: unknown): unknown
			body = player.Character:FindFirstChild(Order.BEATER) or body
			if value == "out and back" then
				local parent = body.Parent
				body.Parent = nil
				body.Parent = parent
				return value
			end
			body.Parent = if value == "nil" then nil elseif value == "Workspace" then workspace else player.Character
			return value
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
