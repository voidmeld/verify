--!strict

local Test = require "./harness"
local Brief = require "./brief"
local find = Brief.find
local describe, it, expect = Test.describe, Test.it, Test.expect
local boot = require "./multiplayer-fixture"
local W = require "./lib/input-world"
local ws, hrp, make, call, cf, raises, x = W.ws, W.hrp, W.mk, W.call, W.cf, W.raisesIn, W.partX
local expectThrow = Brief.raised

describe("client physics in a multiplayer place", function()
	it("moves a character from its owner to the server and the other clients, and from nobody else", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		local target = cf(ada, 10, 5, 0)
		ada.run(function()
			hrp(ada, "Ada").CFrame = target
		end)
		place.sleep(0.1)
		assert(hrp(place.server, "Ada").CFrame == target and hrp(bo, "Ada").CFrame == target)
		bo.run(function()
			hrp(bo, "Ada").CFrame = cf(bo, -1)
		end)
		place.sleep(0.1)
		assert(hrp(place.server, "Ada").CFrame == target and hrp(ada, "Ada").CFrame == target)
	end)

	it("lets a teleport by the server win over a player who walks in every frame", function(own)
		for _, delay in { 0, 0.07 } do
			local place = boot(own, {}, { network = { delaySeconds = delay } })
			local ada, bo = place.client "client-1", place.client "client-2"
			ada.engine.environment.scheduler.spawn(function()
				local root = hrp(ada, "Ada")
				while true do
					root.CFrame = cf(ada, x(root) + 0.5)
					ada.engine.environment.scheduler.wait()
				end
			end)
			place.sleep(1)
			local model = find(ws(place.server), "Ada")
			expect(x(find(model, "HumanoidRootPart"))):toBeGreaterThan(10)
			place.server.run(function()
				call(place.server, model, "PivotTo", cf(place.server, 1000))
			end)
			place.sleep(2)
			expect(x(find(model, "HumanoidRootPart"))):toBeGreaterThan(1030)
			place.server.engine.environment.connect(place.server.engine.service("RunService").Heartbeat, function()
				if x(find(model, "HumanoidRootPart")) < 5000 then
					find(model, "HumanoidRootPart").CFrame = cf(place.server, 5000)
				end
			end)
			place.sleep(2)
			local reached = x(find(model, "HumanoidRootPart"))
			expect(reached):toBeGreaterThan(5030)
			for _, client in { ada, bo } do
				expect(math.abs(x(hrp(client, "Ada")) - reached) < 10):toBe(true)
			end
		end
	end)

	it("settles on the last owner's position when a push and a server write cross", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.05 } })
		local ada, bo = place.client "client-1", place.client "client-2"
		local root, copy = hrp(place.server, "Ada"), hrp(ada, "Ada")
		root.CFrame, copy.CFrame = cf(place.server, 500), cf(ada, 3)
		place.sleep(0.5)
		assert(x(root) == 500 and x(copy) == 500)
		copy.CFrame = cf(ada, 4)
		place.sleep(0.5)
		for _, actor in { place.server, ada, bo } do
			expect(x(hrp(actor, "Ada"))):toBe(4)
		end
	end)

	it("sends the position of an anchored part only from the server", function(own)
		local place = boot(own, {})
		local ada, bo = place.client "client-1", place.client "client-2"
		local slab = make(place.server, "Part", "Slab", ws(place.server))
		slab.Anchored = true
		place.sleep(0.05)
		ada.run(function()
			find(ws(ada), "Slab").CFrame = cf(ada, 9)
		end)
		place.sleep(0.05)
		assert(x(slab) == 0 and x(find(ws(bo), "Slab")) == 0)
		slab.CFrame = cf(place.server, 2)
		place.sleep(0.05)
		expect(x(find(ws(ada), "Slab"))):toBe(2)
	end)

	it("corrects a client whose part changed owner or left workspace while a push was under way", function(own)
		for _, mode in { "owner", "parent" } do
			local place = boot(own, {}, { network = { delaySeconds = 0.05 } })
			local ada, bo = place.client "client-1", place.client "client-2"
			local cart = make(place.server, "Part", "Cart", ws(place.server))
			call(place.server, cart, "SetNetworkOwner", ada.serverPlayer)
			place.sleep(0.2)
			local copy = find(ws(ada), "Cart")
			copy.CFrame = cf(ada, 9)
			place.step()
			if mode == "owner" then
				call(place.server, cart, "SetNetworkOwner", nil)
			else
				cart.Parent = place.server.engine.service "ServerStorage"
				cart.Parent = ws(place.server)
			end
			place.sleep(0.3)
			assert(x(cart) == 0 and x(find(ws(ada), "Cart")) == 0 and x(find(ws(bo), "Cart")) == 0)
		end
	end)

	it("lets a client keep moving a character that the server already replaced", function(own)
		local place = boot(own, {}, { network = { delaySeconds = 0.1 } })
		local ada = place.client "client-1"
		local old = hrp(ada, "Ada")
		place.respawn "client-1"
		ada.run(function()
			old.CFrame = cf(ada, 9)
		end)
		place.settle()
		assert(hrp(ada, "Ada") ~= old and x(hrp(place.server, "Ada")) ~= 9)
	end)

	it("forgets the owner of a part when that player leaves", function(own)
		local place = boot(own, {})
		local bo = place.client "client-2"
		local cart = make(place.server, "Part", nil, ws(place.server))
		call(place.server, cart, "SetNetworkOwner", bo.serverPlayer)
		place.disconnect "client-2"
		expectThrow(
			"unsupported_replication: the automatic network owner",
			pcall(call, place.server, cart, "GetNetworkOwner")
		)
		place.rejoin "client-2"
		place.settle()
		expect((pcall(call, place.server, cart, "GetNetworkOwner"))):toBe(false)
	end)

	it("follows SetNetworkOwner over a joined assembly and refuses automatic ownership", function(own)
		local place = boot(own, {})
		local server, ada = place.server, place.client "client-1"
		local cart, wheel, loose =
			make(server, "Part", "Cart", ws(server)),
			make(server, "Part", "Wheel", ws(server)),
			make(server, "Part", "Loose", ws(server))
		local weld = make(server, "WeldConstraint", nil, cart)
		weld.Part0, weld.Part1 = cart, wheel
		call(server, cart, "SetNetworkOwner", ada.serverPlayer)
		expect((call(server, wheel, "GetNetworkOwner"))):toBe(ada.serverPlayer)
		place.sleep(0.05)
		ada.run(function()
			find(ws(ada), "Wheel").CFrame = cf(ada, 3)
		end)
		place.sleep(0.05)
		expect(wheel.CFrame):toBe(cf(server, 3))
		call(server, cart, "SetNetworkOwner", nil)
		ada.run(function()
			find(ws(ada), "Wheel").CFrame = cf(ada, 9)
		end)
		place.sleep(0.05)
		expect(wheel.CFrame):toBe(cf(server, 3))

		expectThrow(
			"unsupported_replication: the automatic network owner",
			pcall(call, server, loose, "GetNetworkOwner")
		)
		expect(raises(ada, function()
			find(ws(ada), "Loose").CFrame = cf(ada, 1)
		end)):toContain "whose network owner is automatic"
		loose.Anchored = true
		expectThrow("cannot be called on Anchored parts", pcall(call, server, loose, "SetNetworkOwner", nil))
		expectThrow(
			"can only be called from the Server",
			pcall(call, ada, find(ws(ada), "Cart"), "SetNetworkOwner", nil)
		)
	end)

	it("refuses client changes to its own character that the engine may replicate", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		expect(raises(ada, function()
			find(find(ws(ada), "Ada"), "Head"):Destroy()
		end)):toContain "destroyed Workspace.Ada.Head"
		expect(raises(ada, function()
			find(find(ws(ada), "Ada"), "Humanoid").Health = 0
		end)):toContain "set the health of its own character"
		place.step()
	end)
end)

describe("limits of a multiplayer place", function()
	it("refuses instance streaming until the caller accepts full replication", function(own)
		local tree = { Workspace = { ["$className"] = "Workspace", ["$properties"] = { StreamingEnabled = true } } }
		expectThrow(
			"streaming is not modelled",
			pcall(function(): unknown
				return boot(own, {}, nil, tree)
			end)
		)
		expect(#boot(own, {}, { streaming = "everything" }, tree).clients()):toBe(2)
	end)

	it("raises for engine features that would cross clients and server services called from a client", function(own)
		local place = boot(own, {})
		local ada = place.client "client-1"
		for _, entry in
			{
				{ obj = find(ada.engine.service "TextChatService", "TextChannels.RBXGeneral"), method = "SendAsync" },
				{ obj = ada.engine.newInstance "ProximityPrompt", method = "InputHoldBegin" },
				{ obj = find(find(ws(ada), "Ada"), "Humanoid"), method = "EquipTool" },
			}
		do
			expectThrow("unsupported_method", pcall(call, ada, entry.obj, entry.method))
		end
		local serverCalls: { [string]: string } = {
			DataStoreService = "GetDataStore",
			MemoryStoreService = "GetHashMap",
			MessagingService = "PublishAsync",
		}
		for service, method in serverCalls do
			expectThrow(
				"can only be called from the server",
				pcall(call, ada, ada.engine.service(service), method, "name")
			)
		end
	end)
end)

return nil
