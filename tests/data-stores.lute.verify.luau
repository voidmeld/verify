--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

local function printed(place: Roblox.MultiplayerPlace): { string }
	local lines: { string } = {}
	for _, entry in place.diagnostics() do
		if entry.actor == "server" and entry.kind == "print" then
			table.insert(lines, entry.text)
		end
	end
	return lines
end

local function check(own: (() -> ...unknown) -> (), source: string): { string }
	local place = boot(own, {
		["server/a.server.luau"] = "local stores = game:GetService('DataStoreService')\n" .. source,
	}, { keepLines = true })
	expect(place.lines()):toEqual {}
	return printed(place)
end

describe("the data stores of a simulated place", function()
	it("give a player who rejoins what PlayerRemoving saved", function(own)
		local place = boot(own, {
			["server/a.server.luau"] = [[
				local players = game:GetService("Players")
				local store = game:GetService("DataStoreService"):GetDataStore("Saves")
				players.PlayerAdded:Connect(function(player)
					local saved = store:GetAsync(player.UserId)
					print(player.Name, saved and saved.coins, saved and table.concat(saved.items, "+"))
				end)
				players.PlayerRemoving:Connect(function(player)
					local save = { coins = 5, items = { "rope", "lamp" } }
					store:SetAsync(player.UserId, save)
					save.coins = 99
				end)
			]],
		})
		place.disconnect "client-1"
		place.sleep(0.5)
		place.rejoin "client-1"
		place.settle()
		expect(printed(place)):toEqual { "Ada nil nil", "Bo nil nil", "Ada 5 rope+lamp" }
	end)

	it("keep each name, scope and kind apart and answer like the engine", function(own)
		expect(check(
			own,
			[[
				local store = stores:GetDataStore("A")
				print(store.ClassName, store == stores:GetDataStore("A", "global"), store == stores:GetDataStore("A", "B"))
				store:SetAsync("key", { 1, 2 })
				print(stores:GetDataStore("A", "B"):GetAsync("key"), stores:GetDataStore("B"):GetAsync("key"))
				print(stores:GetGlobalDataStore():GetAsync("key"), stores:GetOrderedDataStore("A"):GetAsync("key"))
				local read = store:GetAsync("key")
				read[1] = 9
				print(store:GetAsync("key")[1], (select(2, store:GetAsync("key"))).ClassName)
				print(store:UpdateAsync("key", function(old) table.insert(old, 3) return old end)[3])
				print(store:UpdateAsync("key", function() return nil end), #store:GetAsync("key"))
				print(#store:RemoveAsync("key"), store:GetAsync("key"))
				print((store:IncrementAsync("count")), (store:IncrementAsync("count", 4)))
				print(select("#", stores:GetOrderedDataStore("A"):IncrementAsync("wins", 2)))
			]]
		)):toEqual {
			"DataStore true false",
			"nil nil nil",
			"nil nil nil",
			"1 DataStoreKeyInfo",
			"3",
			"nil 3",
			"3 nil nil",
			"1 5",
			"2",
		}
	end)

	it("raise for a value that the engine cannot store", function(own)
		expect(check(
			own,
			[[
				local store, ordered = stores:GetDataStore("A"), stores:GetOrderedDataStore("A")
				local cycle = {}
				cycle.own = cycle
				for _, value in { workspace, Vector3.one, print, cycle, { deep = { workspace } }, "\255" } do
					local ok, reason = pcall(store.SetAsync, store, "key", value)
					print(ok, reason)
				end
				print(pcall(store.SetAsync, store, "key"))
				print(pcall(ordered.SetAsync, ordered, "key", 1.5))
				print((pcall(store.GetAsync, store, "")), (pcall(store.GetAsync, store, string.rep("k", 51))))
				print(store:GetAsync("key"))
			]]
		)):toEqual {
			"false 104: Can't store Instance in DataStore.",
			"false 104: Can't store Vector3 in DataStore.",
			"false 104: Can't store function in DataStore.",
			"false 104: Can't store table in DataStore.",
			"false 104: Can't store Instance in DataStore.",
			"false 104: Can't store string in DataStore.",
			"false 104: Can't store nil in DataStore.",
			"false 103: Can't allow number in DataStore.",
			"false false",
			"nil nil",
		}
	end)

	it("refuse by name what is not modelled, also when the code catches it", function(own)
		local place = boot(own, {})
		local engine = place.server.engine
		local service = engine.service "DataStoreService"
		local opened: unknown = engine.environment.method(service, "GetDataStore")(service, "A")
		local store = engine.environment.assertInstance(opened)
		local set = engine.environment.method(store, "SetAsync")
		local holed: { [number]: unknown } = { 1, 2, 3, 4, 5, 6, 7, 8 }
		holed[5] = nil
		local sparse: { [number]: string } = { [1] = "a", [2] = "b", [4] = "d" }
		local values: { unknown } =
			{ { "first", name = "second" }, { [1] = 1, [3] = 3 }, { [7] = 7 }, holed, sparse, math.nan, math.huge }
		for _, value in values do
			pcall(set, store, "key", value)
			local ok, reason = pcall(function(): nil
				place.step()
				return nil
			end)
			expect(ok):toBe(false)
			expect(tostring(reason)):toContain "server: unsupported_data_store_value: "
		end
		for _, member in { "ListKeysAsync", "GetVersionAsync", "OnUpdate" } do
			local ok, reason = pcall(engine.environment.method(store, member), store, "key")
			expect(ok):toBe(false)
			expect(tostring(reason)):toContain("unsupported_method: DataStore." .. member)
		end
	end)
end)

return nil
