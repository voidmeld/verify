--!strict
--!nolint DeprecatedApi

local Case = require "./case"
local Order = require "./order"
local Probe = require "./probe"
local Core = require "../../src/core"
local Entry = require "../../src/roblox/case-entry"
local Multi = require "../../src/roblox/multiplayer"

local show = Probe.show

local factory: Entry.Factory = function(host)
	assert(host == "simulator" or host == "studio", "this entry runs inside a simulated place or Studio")
	local simulated, g = host == "simulator", getfenv(0)
	local game, task, new = g.game, g.task, g.Instance.new
	local storage, ws, players =
		game:GetService "ReplicatedStorage", game:GetService "Workspace", game:GetService "Players"
	local ss, rf = game:GetService "ServerStorage", game:GetService "ReplicatedFirst"
	local lobby = storage:WaitForChild "Lobby"
	local received: { string }, origins: { [string]: number } = {}, {}
	local departures, deaths, orders = 0, 0, Order.steps()
	local crate, parcel, body = g.nothing, g.nothing, g.nothing
	local function mk(c: string, n: string, p: unknown)
		local item = new(c)
		item.Name, item.Parent = n, p
		return item
	end
	local function named(v: unknown)
		return assert(players:FindFirstChild(v), "missing player " .. tostring(v))
	end
	local function rootOf(v: unknown)
		return named(v).Character:WaitForChild "HumanoidRootPart"
	end

	players.RespawnTime = 1
	players.PlayerRemoving:Connect(function(p)
		departures += 1
		local c = p.Character
		Probe.write(
			p,
			("PlayerRemoving with parent %s and %s"):format(
				show(p.Parent),
				if c then "a character in " .. show(c.Parent) else "no character"
			)
		)
	end)
	lobby.Event.OnServerEvent:Connect(function(p, v)
		table.insert(received, tostring(p.Name) .. " sent " .. show(v))
		lobby:SetAttribute("Score", 1)
		lobby.Event:FireClient(p, "reply")
		lobby:SetAttribute("Score", 2)
	end)
	lobby.Ask.OnServerInvoke = function(p, v, arg)
		if v == "fail" then
			error("the server refused", 0)
		elseif v == "glance" then
			lobby.Shy:FireClient(p, "seen")
			return "sent"
		elseif v ~= "describe" then
			return "answers " .. show(v)
		elseif type(arg) ~= "table" then
			return if arg == nil then "nil" else show { typeof(arg), arg == p }
		end
		local rows: { [string]: unknown } = { inherited = arg.inherited == nil }
		for k, item in arg do
			rows[typeof(k) .. " " .. tostring(k)] = item
		end
		return show(rows)
	end

	local function dispatch(name: string, v: unknown): unknown
		if name == "containers" then
			local p = named(v)
			local r: { [string]: unknown } = { scripts = p:FindFirstChildOfClass "PlayerScripts" ~= nil }
			r.gui, r.copied = p:FindFirstChildOfClass "PlayerGui" ~= nil, p.PlayerGui:FindFirstChild "Kept" ~= nil
			return r
		elseif name == "received" then
			return table.concat(received, "; ")
		elseif name == "announce" then
			lobby.Event:FireAllClients(v)
			return "sent"
		elseif name == "announce gap" then
			local item = mk("Folder", "Folder", if v == "stored" then ss else ws)
			lobby.Event:FireAllClients { 1, item, 3 }
			lobby.Event:FireAllClients { 1, 2, item }
			lobby.Event:FireAllClients { "after", v }
			if v == "destroyed" then
				item:Destroy()
			end
			return "sent"
		elseif name == "order" then
			assert(type(v) == "string")
			orders[v]()
			return "done"
		elseif name == "add script" then
			local sp = game:GetService "StarterPlayer"
			local src = if v == "client"
				then sp.StarterPlayerScripts:FindFirstChildWhichIsA("LocalScript", true) or storage:FindFirstChildWhichIsA(
					"LocalScript",
					true
				)
				else game:GetService("ServerScriptService"):FindFirstChildWhichIsA("Script", true)
			body = src:Clone()
			body.Name, body.Parent = Order.BEATER, if v == "client" then sp.StarterCharacterScripts else ws
			return "added"
		elseif name == "script beats" then
			return Order.beating(ws)
		elseif name == "take script" then
			body = named(v).Character[Order.BEATER]
			return "taken"
		elseif name == "move script" then
			return Order.move(body, v, function(t)
				return if t == "nil"
					then nil
					elseif t == "Workspace" or t == "ServerStorage" then game:GetService(t)
					else named(t).Character
			end)
		elseif name == "where" then
			return ("%.2f"):format(rootOf(v).Position.X)
		elseif name == "teleport" then
			local c = named(v).Character
			c:PivotTo(c:GetPivot() + g.Vector3.new(1000, 0, 0))
			return "teleported"
		elseif name == "home again" then
			assert(type(v) == "string")
			named(v).Character:PivotTo(g.CFrame.new(origins[v] + 30, 5, 0))
			return "home"
		elseif name == "properties" then
			local V = g.Vector3
			if v == "create" then
				local b = mk("Part", "Block", nil)
				b.Anchored, b.Position = true, V.new(0, 80, 80)
				for _, cls in { "Attachment", "Decal", "Sound" } do
					mk(cls, cls, b)
				end
				b.Parent = ws
				return v
			end
			local b = ws.Block
			b.Position, b.Orientation = V.new(4, 80, 80), V.new(0, 90, 0)
			b.Attachment.Position, b.Attachment.Orientation = V.new(1, 2, 3), V.new(0, 45, 0)
			b.Transparency, b.LocalTransparencyModifier, b.Archivable = 0.5, 0.5, false
			b.Decal.LocalTransparencyModifier, b.Sound.Volume, b.Sound.TimePosition = 0.5, 0.25, 3
			ws.CurrentCamera.FieldOfView, players.RespawnTime = 33, 0.75
			for _, p in players:GetPlayers() do
				p.Character.Humanoid.WalkSpeed = 21
			end
			return v
		elseif name == "invoke" then
			local f = Core.shape.record(v, "invoke")
			return Probe.invoke("the client refused", lobby.Ask.InvokeClient, lobby.Ask, named(f.name), f.value)
		elseif name == "answer later" then
			task.delay(1, function()
				lobby.Late.OnServerInvoke = function(): string
					return "finally"
				end
			end)
			return "scheduled"
		elseif name == "queue" then
			for i = 1, 3 do
				lobby.Queue:FireAllClients(i)
				lobby.Loose:FireAllClients(i)
			end
			return "sent"
		elseif name == "drop" then
			local rn, count = string.match(tostring(v), "^(%a+) (%d+)$")
			for i = 1, tonumber(count) or 0 do
				lobby:FindFirstChild(rn):FireAllClients(i)
			end
			return "sent"
		elseif name == "dropped" then
			return Probe.dropped(game, v)
		elseif name == "copies" then
			return Probe.copies(named(v))
		elseif name == "tag copies" then
			local gui = named(v).PlayerGui
			for _, key in { "Kept", "Reset" } do
				local item = gui:FindFirstChild(key)
				if item then
					item:SetAttribute("Server", true)
				end
			end
			return "tagged"
		elseif name == "parcel" then
			if v == "create" then
				if parcel then
					parcel:Destroy()
				end
				parcel = mk("StringValue", "Parcel", nil)
				parcel.Value = "server"
				parcel:SetAttribute("Version", 1)
				for _, key in { "Inside", "Doomed", "Leaver" } do
					mk("StringValue", key, parcel).Value = "server"
				end
				parcel.Parent = ws
			elseif v == "store" or v == "return" then
				parcel.Parent = if v == "store" then ss else ws
			elseif v == "change" then
				parcel:SetAttribute("Version", 2)
				parcel.Doomed:Destroy()
				parcel.Leaver.Parent = nil
				mk("Folder", "Newcomer", parcel)
			end
			return v
		elseif name == "spawn order" then
			return Probe.journaled(v)
		elseif name == "first" then
			mk("Folder", "LateFirst", rf)
			rf.Early:SetAttribute("Changed", true)
			mk("Folder", "Child", rf.Early)
			return "made"
		elseif name == "nest" then
			mk("Folder", "NestedLid", ws).Parent = mk("Folder", "NestedBox", ws)
			return "nested"
		elseif name == "score" then
			return lobby:GetAttribute "Score"
		elseif name == "set score" then
			lobby:SetAttribute("Score", v)
			return "set"
		elseif name == "crate" then
			if v == "create" then
				crate = mk("Model", "Crate", nil)
				local lid = mk("Part", "Lid", crate)
				lid.Anchored, lid.Position, crate.Parent = true, g.Vector3.new(0, 50, 40), ws
			elseif v == "store" or v == "return" then
				crate.Parent = if v == "store" then ss else ws
			else
				crate:Destroy()
			end
			return v
		elseif name == "interface" then
			local gui = mk("ScreenGui", "FromServer", nil)
			gui.ResetOnSpawn, gui.Parent = false, named(v).PlayerGui
			return "made"
		elseif name == "shifted" then
			local x = rootOf(v).Position.X
			assert(type(v) == "string")
			origins[v] = origins[v] or x
			return ("%d tens"):format(math.round((x - origins[v]) / 10))
		elseif name == "respawn with changes" then
			Order.respawn(named(v))
			return "respawned"
		elseif name == "respawn" then
			named(v):LoadCharacterAsync()
			return "respawned"
		elseif name == "kill" then
			local hum = named(v).Character:WaitForChild "Humanoid"
			hum.Died:Connect(function()
				deaths += 1
			end)
			hum.Health = 0
			return "killed"
		elseif name == "deaths" then
			return deaths
		elseif name == "kick" then
			named(v):Kick "the example removes this client"
			return "kicked"
		elseif name == "departures" then
			return departures
		end
		error("unknown probe " .. name, 0)
	end

	local sleep: (number) -> () = task.wait
	return {
		cases = { Case(sleep, not simulated) },
		now = os.clock,
		expectedErrors = {
			["multiplayer-place"] = {
				"the server refused",
				"the client refused",
				"the example removes this client",
				"events dropped)",
			},
		},
		options = {
			executor = if simulated then "simulated-multiplayer" else "roblox-studio",
			bind = function(context)
				local remote = mk("RemoteEvent", "VerifyActors", storage)
				context:defer(function()
					remote:Destroy()
				end)
				return Multi.server(context, {
					remote = remote,
					runId = "multiplayer-place",
					clients = 2,
					authorize = function(p)
						return p.Parent == players
					end,
					registry = { actions = {}, queries = { probe = Probe.endpoint(dispatch) } },
					engine = {
						studio = not simulated,
						simulated = simulated,
						context = "server",
						placeId = game.PlaceId,
						gameId = game.GameId,
						version = if simulated then "simulated" else g.version(),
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
