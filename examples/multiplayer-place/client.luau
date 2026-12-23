--!strict
--!nolint DeprecatedApi

local Order = require "./order"
local Probe = require "./probe"
local Roblox = require "../../src/roblox/multiplayer"

type Point = { read X: number, read Y: number, read Z: number }

local show = Probe.show
local function near(at: Point, x: number, y: number, z: number): boolean
	return math.abs(at.X - x) + math.abs(at.Y - y) + math.abs(at.Z - z) < 0.01
end

return function(own: { read Name: string }?)
	if Order.beats(own, "client") then
		return
	end
	local g = getfenv(0)
	local game, task, new = g.game, g.task, g.Instance.new
	local storage, ws, players =
		game:GetService "ReplicatedStorage", game:GetService "Workspace", game:GetService "Players"
	local rf, ss = game:GetService "ReplicatedFirst", game:GetService "ServerStorage"
	local player = players.LocalPlayer
	local before = player.Character == nil
	local function mk(c: string, n: string, p: unknown)
		local item = new(c)
		item.Name, item.Parent = n, p
		return item
	end
	local function has(p, n: string): boolean
		return p:FindFirstChild(n) ~= nil
	end
	mk("ScreenGui", "Before", player:WaitForChild "PlayerGui")
	local lobby = storage:WaitForChild "Lobby"
	local event, loose = lobby:WaitForChild "Event", lobby:WaitForChild "Loose"
	local ask, late, queue = lobby:WaitForChild "Ask", lobby:WaitForChild "Late", lobby:WaitForChild "Queue"
	local lists: { [string]: { string } } = { received = {}, scores = {}, crates = {}, characters = {} }
	local queued: { string }, departures: { string }, distinct: { [unknown]: boolean }, spawns: { unknown } =
		{}, {}, {}, {}
	local deaths, walking, traced = 0, false, Order.trace()
	local body, crate, held, kept, reset = g.nothing, g.nothing, g.nothing, g.nothing, g.nothing
	local early = rf:WaitForChild "OrderEarly1"
	mk("Folder", "Mine", early)

	event.OnClientEvent:Connect(function(...)
		local first = ...
		table.insert(
			lists.received,
			if type(first) == "table"
				then ("%d items: %s, %s, %s"):format(#first, show(first[1]), show(first[2]), show(first[3]))
				else show { ... } .. " at score " .. show(lobby:GetAttribute "Score")
		)
	end)
	lobby:GetAttributeChangedSignal("Score"):Connect(function()
		table.insert(lists.scores, show(lobby:GetAttribute "Score"))
	end)
	ws.ChildAdded:Connect(function(child)
		if child.Name ~= "Crate" then
			return
		end
		crate, distinct[child] = child, true
		table.insert(lists.crates, "added with lid " .. tostring(has(child, "Lid")))
		child.Destroying:Connect(function()
			table.insert(lists.crates, "destroying")
		end)
	end)
	ask.OnClientInvoke = function(v: unknown): string
		task.wait(0.1)
		if v == "fail" then
			error("the client refused", 0)
		end
		return "answers " .. show(v)
	end
	players.PlayerRemoving:Connect(function(leaving)
		table.insert(departures, if leaving == player then "self" else "other")
	end)
	local function watch(ch)
		table.insert(lists.characters, "own " .. tostring(ch.Name == player.Name))
		table.insert(spawns, Probe.copies(player))
		ch:WaitForChild("Humanoid").Died:Connect(function()
			deaths += 1
		end)
	end
	if player.Character then
		task.spawn(watch, player.Character)
	end
	player.CharacterAdded:Connect(watch)

	local function other()
		for _, c in players:GetPlayers() do
			if c ~= player then
				return c
			end
		end
		return nil
	end
	local keys: { [string]: unknown } =
		{ ["boolean key"] = true, ["fraction key"] = 1.5, ["table key"] = {}, ["function key"] = print }
	keys["EnumItem key"], keys["Vector3 key"], keys["Vector2 key"] =
		g.Enum.KeyCode.A, g.Vector3.new(1, 2, 3), g.Vector2.new(1, 2)
	keys["Color3 key"], keys["CFrame key"], keys["UDim key"] =
		g.Color3.new(1, 0, 0.5), g.CFrame.new(1, 2, 3), g.UDim.new(1, 2)
	keys["UDim2 key"], keys["BrickColor key"], keys["NumberRange key"] =
		g.UDim2.new(1, 2, 3, 4), g.BrickColor.new "Bright red", g.NumberRange.new(1, 2)
	keys["Rect key"], keys["Font key"], keys["Ray key"] =
		g.Rect.new(1, 2, 3, 4), g.Font.fromName "Arial", g.Ray.new(g.Vector3.zero, g.Vector3.one)
	keys["Vector3int16 key"], keys["Vector2int16 key"] = g.Vector3int16.new(1, 2, 3), g.Vector2int16.new(1, 2)
	keys["thread key"], keys["buffer key"] = coroutine.create(function() end), buffer.create(1)
	local sArgs: { [string]: unknown } = { ["instance key"] = { [lobby] = true }, player = player }
	sArgs["mixed table"], sArgs["table with a gap"] = { "first", name = "second" }, { [1] = "first", [3] = "third" }
	sArgs["numeric dictionary"], sArgs["function in an array"] = { [500] = "far" }, { "first", print, "third" }
	local function arguments(kind: unknown): unknown
		if kind == "table" then
			return setmetatable({ list = { 1, 2 }, call = print }, { __index = { inherited = true } })
		elseif kind == "local instance" then
			return mk("Folder", "Folder", ws)
		elseif type(kind) == "string" then
			return if keys[kind] ~= nil then { [keys[kind]] = "value" } else sArgs[kind]
		end
		return nil
	end

	local function dispatch(name: string, v: unknown): unknown
		if lists[name] then
			return Probe.drain(lists[name])
		elseif name == "identity" then
			return player.Name
		elseif name == "isolation" then
			local n = other()
			local function cls(c: string): boolean
				return n ~= nil and n:FindFirstChildOfClass(c) ~= nil
			end
			return {
				gui = cls "PlayerGui",
				scripts = cls "PlayerScripts",
				backpack = cls "Backpack",
				storage = #ss:GetChildren(),
			}
		elseif name == "fire" then
			event:FireServer(v)
			return "sent"
		elseif name == "score" then
			return lobby:GetAttribute "Score"
		elseif name == "scribble" then
			lobby:SetAttribute("Score", v)
			mk("Folder", "Scribble", lobby)
			return "local"
		elseif name == "scribbled" then
			return has(lobby, "Scribble")
		elseif name == "invoke" then
			return Probe.invoke("the server refused", ask.InvokeServer, ask, v)
		elseif name == "argument" then
			local ok, ans = pcall(ask.InvokeServer, ask, "describe", arguments(v))
			return if ok then ans else "raises " .. tostring(ans)
		elseif name == "late" then
			local t = os.clock()
			return { late:InvokeServer(), os.clock() - t > 0.3 }
		elseif name == "flood" then
			for i = 1, if type(v) == "number" then v else 0 do
				loose:FireServer(i)
			end
			return "sent"
		elseif name == "dropped" then
			return Probe.dropped(game, v)
		elseif name == "glance" then
			local heard: { string } = {}
			local conn = lobby.Shy.OnClientEvent:Connect(function(val)
				table.insert(heard, show(val))
			end)
			ask:InvokeServer "glance"
			task.wait(0.5)
			conn:Disconnect()
			return heard
		elseif name == "listen" then
			queue.OnClientEvent:Connect(function(val)
				table.insert(queued, show(val))
			end)
			loose.OnClientEvent:Connect(function(val)
				table.insert(queued, "loose " .. show(val))
			end)
			task.wait(0.3)
			return queued
		elseif name == "distinct crates" then
			local n = 0
			for _ in distinct do
				n += 1
			end
			return n
		elseif name == "mark parcel" then
			local p = ws:WaitForChild "Parcel"
			p:SetAttribute("Mark", "local")
			p:SetAttribute("Version", 9)
			p.Value, p.Archivable, p.Inside.Value = "local", false, "local"
			p:AddTag "Local"
			mk("Folder", "Extra", p)
			held = if v == "hold" then p else g.nothing
			return "marked"
		elseif name == "parcel" then
			local p = ws:FindFirstChild "Parcel"
			if p == nil then
				return "none"
			end
			local inside = p:FindFirstChild "Inside"
			local r: { [string]: unknown } = { mark = p:GetAttribute "Mark", version = p:GetAttribute "Version" }
			r.value, r.archivable, r.tagged, r.extra = p.Value, p.Archivable, p:HasTag "Local", has(p, "Extra")
			r.inside, r.children = if inside then inside.Value else "missing", Probe.names(p)
			return r
		elseif name == "first" then
			local item = rf:FindFirstChild "Early"
			local r: { [string]: unknown } = { late = has(rf, "LateFirst"), early = item ~= nil }
			r.changed, r.children =
				item ~= nil and item:GetAttribute "Changed" == true, if item then Probe.names(item) else "none"
			return r
		elseif name == "first copy" then
			return {
				children = Probe.names(early),
				parent = tostring(early.Parent),
				same = early == ws:FindFirstChild "OrderEarly1",
			}
		elseif name == "first tree" then
			local tree: { [string]: unknown } = {}
			for _, child in rf:GetChildren() do
				if string.sub(child.Name, 1, 5) == "Order" then
					tree[child.Name] = Probe.names(child)
				end
			end
			return tree
		elseif name == "nested" then
			local box = ws:FindFirstChild "NestedBox"
			return if box then Probe.names(box) else "none"
		elseif name == "held parcel" then
			return {
				same = held == ws:FindFirstChild "Parcel",
				parent = tostring(held.Parent),
				children = Probe.names(held),
			}
		elseif name == "make interfaces" then
			local interfaces: { [string]: boolean } = { Mine = true, MineKept = false }
			for guiName, resets in interfaces do
				local gui = mk("ScreenGui", guiName, nil)
				gui.ResetOnSpawn, gui.Parent = resets, player.PlayerGui
			end
			return "made"
		elseif name == "local interfaces" then
			return { mine = has(player.PlayerGui, "Mine"), kept = has(player.PlayerGui, "MineKept") }
		elseif name == "interface before spawn" then
			return { before = before, present = has(player.PlayerGui, "Before") }
		elseif name == "interfaces at spawn" then
			return spawns
		elseif name == "copies" then
			return Probe.copies(player)
		elseif name == "crate parent" then
			return if crate == nil then "none" else tostring(crate.Parent ~= nil)
		elseif name == "server interface" then
			local n = other()
			local gui = if n then n:FindFirstChildOfClass "PlayerGui" else nil
			return { own = has(player.PlayerGui, "FromServer"), other = gui ~= nil and has(gui, "FromServer") }
		elseif name == "remember interface" then
			kept, reset = player.PlayerGui:FindFirstChild "Kept", player.PlayerGui:FindFirstChild "Reset"
			return { kept ~= nil, reset ~= nil }
		elseif name == "interface" then
			local pg = player.PlayerGui
			return { kept = pg:FindFirstChild "Kept" == kept, reset = pg:FindFirstChild "Reset" == reset }
		elseif name == "deaths" then
			return deaths
		elseif name == "shift" then
			local root = (if v == "own" then player else other()).Character:WaitForChild "HumanoidRootPart"
			root.CFrame += g.Vector3.new(30, 0, 0)
			return "moved"
		elseif name == "where" then
			return ("%.2f"):format(players:FindFirstChild(v).Character.HumanoidRootPart.Position.X)
		elseif name == "anchor" then
			player.Character.HumanoidRootPart.Anchored = v == "on"
			return v
		elseif name == "walk" then
			walking = v == "start"
			if walking then
				local root = player.Character.HumanoidRootPart
				local height, hb = root.Position.Y, game:GetService("RunService").Heartbeat
				task.spawn(function()
					while walking do
						local dt, at = hb:Wait(), root.Position
						root.AssemblyLinearVelocity, root.CFrame =
							g.Vector3.zero, g.CFrame.new(at.X + 20 * dt, height, at.Z)
					end
				end)
			end
			return v
		elseif name == "properties" then
			local b = ws:WaitForChild "Block"
			local r: { [string]: unknown } =
				{ position = near(b.Position, 4, 80, 80), orientation = near(b.Orientation, 0, 90, 0) }
			r.attachment, r.turned = near(b.Attachment.Position, 1, 2, 3), near(b.Attachment.Orientation, 0, 45, 0)
			r.transparency, r.localTransparency, r.archivable =
				b.Transparency, b.LocalTransparencyModifier, b.Archivable
			r.decal, r.volume, r.timePosition = b.Decal.LocalTransparencyModifier, b.Sound.Volume, b.Sound.TimePosition
			r.camera, r.respawnTime = ws.CurrentCamera.FieldOfView == 33, players.RespawnTime
			r.walkSpeed = player.Character.Humanoid.WalkSpeed
			return r
		elseif name == "departures" then
			return departures
		elseif name == "traced" then
			return traced()
		elseif name == "script beats" then
			return Order.beating(player)
		elseif name == "move script" then
			body = player.Character:FindFirstChild(Order.BEATER) or body
			return Order.move(body, v, function(t)
				return if t == "nil" then nil elseif t == "Workspace" then ws else player.Character
			end)
		end
		error("unknown probe " .. name, 0)
	end

	local remote = storage:WaitForChild "VerifyActors"
	while not remote:GetAttribute "Armed" do
		task.wait()
	end
	Roblox.client {
		remote = remote,
		runId = "multiplayer-place",
		registry = { actions = {}, queries = { probe = Probe.endpoint(dispatch) } },
		capabilities = { "query:probe" },
		now = os.clock,
		spawn = task.spawn,
	}
end
