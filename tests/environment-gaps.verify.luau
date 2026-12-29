--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant = Brief.constant
local describe, it, expect = Test.describe, Test.it, Test.expect
local Environment = require "../src/roblox/environment"
local F = require "./lib/place-fixture"
local Kit = require "./lib/bridge-fixture"
type Extra = Kit.Extra
local bridge, plain = Kit.bridge, Kit.plain
local noop, invoke, signal, readMember, writeMember = F.noop, F.invoke, F.sig, F.read, F.write
local expectThrow, raisedExact = Brief.raised, F.raisedExact

local function pinged(object: Environment.Instance)
	return signal(object.Pinged)
end

local function raiseHandler(): ()
	error("handler failed", 0)
end

describe("member access and handler errors", function()
	it("callback members stay write-only before and after assignment with permissive doubles", function()
		local env = Environment.create { functionDoubles = true, undeclaredWrites = true, undeclaredReads = "nil" }
		local callbacks: { [string]: { string } } = {
			RemoteFunction = { "OnServerInvoke", "OnClientInvoke" },
			BindableFunction = { "OnInvoke" },
			TextChannel = { "ShouldDeliverCallback" },
		}
		for className, members in callbacks do
			local object = env.createInstance(className)
			for _, member in members do
				local expected =
					`{member} is a callback member of {className}; you can only set the callback value, get is not available`
				for _, assigned in { false, true } do
					if assigned then
						object[member] = noop
					end
					expectThrow(expected, pcall(readMember, object, member))
				end
				expect((pcall(writeMember, object, member, nil))):toBe(true)
				local values: { unknown } = { true, 1, "value", {} }
				for _, value in values do
					object[member] = value
					assert(env.propertyOf(object, member) == value and not pcall(readMember, object, member))
				end
			end
		end
	end)

	it("collects errors by default, rethrows and joins in raise mode, and passes through bridge", function()
		local collectEnv = plain()
		local cw = collectEnv.createInstance "Widget"
		cw:GetPropertyChangedSignal("Count"):Connect(raiseHandler)
		cw.Count = 1
		assert(cw.Count == 1 and #collectEnv.errors == 1)

		local env = plain { handlerErrors = "raise" }
		local widget, other = env.createInstance "Widget", env.createInstance "Widget"
		widget:GetPropertyChangedSignal("Count"):Connect(raiseHandler)
		widget:GetPropertyChangedSignal("Parent"):Connect(raiseHandler)
		widget:GetAttributeChangedSignal("Mark"):Connect(raiseHandler)
		pinged(widget):Connect(raiseHandler)
		raisedExact("handler failed", pcall(writeMember, widget, "Count", 1))
		assert(widget.Count == 1 and #env.errors == 0)
		raisedExact("handler failed", pcall(writeMember, widget, "Parent", env.root))
		assert(widget.Parent == env.root)
		raisedExact("handler failed", pcall(widget.SetAttribute, widget, "Mark", 1))
		raisedExact("handler failed", pcall(env.poke, widget, "Count", 2))
		raisedExact("handler failed", pcall(env.fire, widget, "Pinged"))
		raisedExact("handler failed", pcall(pinged(widget).Fire, pinged(widget)))
		widget:GetAttributeChangedSignal("Other"):Connect(raiseHandler)
		raisedExact("handler failed", pcall(widget.SetAttribute, widget, "Other", 1))
		expect((pcall(writeMember, other, "Count", 3))):toBe(true)

		local jEnv = plain { handlerErrors = "raise" }
		local jw, ran = jEnv.createInstance "Widget", 0
		local sig = jw:GetPropertyChangedSignal "Count"
		sig:Connect(function()
			ran += 1
			error("first", 0)
		end)
		sig:Connect(function()
			ran += 1
			error("second", 0)
		end)
		raisedExact("second\nfirst", pcall(writeMember, jw, "Count", 1))
		expect(ran):toBe(2)

		local nEnv = plain { handlerErrors = "raise" }
		local nw = nEnv.createInstance "Widget"
		local child = nEnv.createInstance("Widget", { Parent = nw })
		child.Destroying:Connect(raiseHandler)
		nw:GetPropertyChangedSignal("Count"):Connect(function()
			child.Count = 9
		end)
		child:GetPropertyChangedSignal("Count"):Connect(raiseHandler)
		raisedExact("handler failed", pcall(writeMember, nw, "Count", 1))
		raisedExact("handler failed", pcall(child.Destroy, child))
		nEnv.heartbeat:Connect(raiseHandler)
		raisedExact("handler failed", pcall(nEnv.step, 0.1))

		expectThrow("is not a valid member", pcall(writeMember, widget, "Missing", 1))
		expectThrow("handlerErrors", pcall(invoke, plain, { handlerErrors = "ignore" }))

		local frame = bridge({ handlerErrors = "raise" }).environment.createInstance "Frame"
		frame:GetPropertyChangedSignal("Visible"):Connect(raiseHandler)
		raisedExact("handler failed", pcall(writeMember, frame, "Visible", false))
	end)
end)

describe("connection counts and per-instance method doubles", function()
	it("counts signal and instance connections, drops on destroy and rejects foreign signals", function()
		local env = plain()
		local widget, bystander = env.createInstance "Widget", env.createInstance "Widget"
		local changed, attr, own =
			widget:GetPropertyChangedSignal "Count", widget:GetAttributeChangedSignal "Mark", env.newSignal()
		assert(env.connectionsOf(changed) == 0 and env.connectionsOfInstance(widget) == 0)
		local conn = changed:Connect(noop)
		attr:Connect(noop)
		own:Connect(noop)
		env.heartbeat:Connect(noop)
		assert(
			env.connectionsOf(changed) == 1
				and env.connectionsOf(attr) == 1
				and env.connectionsOf(own) == 1
				and env.connectionsOf(env.heartbeat) == 1
		)
		widget.Count = 1
		widget.Count = 2
		own:Fire()
		env.step(1)
		assert(env.firesOf(changed) == 2 and env.firesOf(own) == 1 and env.firesOf(env.heartbeat) == 1)
		conn:Disconnect()
		expect(env.connectionsOf(changed)):toBe(0)

		pinged(widget):Connect(noop)
		widget.Changed:Connect(noop)
		widget:GetPropertyChangedSignal("Count"):Connect(noop)
		pinged(bystander):Connect(noop)
		assert(env.connectionsOfInstance(widget) == 4 and env.connectionsOfInstance(bystander) == 1)
		widget:Destroy()
		expect(env.connectionsOfInstance(widget)):toBe(0)

		expectThrow("not created by this environment", pcall(env.connectionsOf, plain().newSignal()))
		expectThrow("not created by this environment", pcall(invoke, env.firesOf, {}))
	end)

	it("supports fakeOn and functionDoubles without leaking across instances, properties or Clone", function()
		local env = plain()
		local first, second, seen: { unknown } = env.createInstance "Widget", env.createInstance "Widget", {}
		env.fakeOn(first, "IsKeyDown", function(self: Environment.Instance, key: string): boolean
			table.insert(seen, self)
			return key == "A"
		end)
		local call = first.IsKeyDown
		assert(invoke(call, first, "A") == true and invoke(call, first, "B") == false and seen[1] == first)
		expectThrow("is not a valid member", pcall(readMember, second, "IsKeyDown"))
		env.fakeOn(first, "IsKeyDown", constant(false))
		expect(invoke(first.IsKeyDown, first, "A")):toBe(false)

		for _, name in { "Count", "Pinged", "Parent", "ClassName" } do
			expectThrow("cannot be a method double", pcall(env.fakeOn, first, name, noop))
		end
		expectThrow("is not a valid member", pcall(writeMember, first, "GetGuiInset", noop))

		env.fakeOn(first, "Probe", constant(1))
		expectThrow("is not a valid member", pcall(readMember, assert(first:Clone()), "Probe"))

		local dEnv = plain { functionDoubles = true }
		local dw, other = dEnv.createInstance "Widget", dEnv.createInstance "Widget"
		dw.GetFocusedTextBox = function(self: Environment.Instance): unknown
			return self
		end
		assert(invoke(dw.GetFocusedTextBox, dw) == dw)
		dw.GetFocusedTextBox = constant "second"
		expect(invoke(dw.GetFocusedTextBox, dw)):toBe "second"
		expectThrow("is not a valid member", pcall(readMember, other, "GetFocusedTextBox"))
		expectThrow("is not a valid member", pcall(writeMember, dw, "Missing", 5))
		expectThrow("is not a valid member", pcall(writeMember, dw, "Pinged", noop))

		local label = bridge({ functionDoubles = true }).environment.createInstance "TextLabel"
		expectThrow("requires", pcall(writeMember, label, "Text", noop))
	end)
end)

return nil
