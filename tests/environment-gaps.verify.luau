--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Fixture = require "./reflection-fixture"

local Datatypes = require "../src/roblox/datatypes"
local Environment = require "../src/roblox/environment"
local Bridge = require "../src/roblox/fixture-bridge"
local Reflection = require "../src/roblox/reflection"
local UiFakes = require "../src/roblox/ui-fakes"

local function noop(...: unknown) end

local function asString(value: unknown): string
	assert(type(value) == "string")
	return value
end

local function invoke(callback: unknown, ...: unknown): ...unknown
	return Environment.vm.invoke(Environment.vm.value(callback), ...)
end

local function record(value: unknown): { [unknown]: unknown }
	assert(type(value) == "table" or type(value) == "userdata")
	return setmetatable({}, { __index = value, __newindex = value })
end

local function signal(value: unknown): Environment.Signal
	assert(type(value) == "table")
	local view: { Environment.Signal } = setmetatable({}, {
		__index = function(): unknown
			return value
		end,
	})
	local result = view[1]
	assert(type(result.Connect) == "function" and type(result.Wait) == "function" and type(result.Fire) == "function")
	return result
end

local function expectThrow(needle: string, ok: boolean, message: unknown)
	assert(not ok, "expected the call to raise")
	expect(tostring(message)):toContain(needle)
end

local function expectThrowExact(expected: string, ok: boolean, message: unknown)
	assert(not ok, "expected the call to raise")
	expect(tostring(message)):toBe(expected)
end

local function readMember(target: unknown, key: string): unknown
	return record(target)[key]
end

local function writeMember(target: unknown, key: string, value: unknown)
	record(target)[key] = value
end

local property, class = Fixture.property, Fixture.class

local function database(): Reflection.Database
	local classes: { [string]: Reflection.Class } = {
		Instance = class("Instance", nil, { property("Name", "String") }, { "NotCreatable" }),
		Folder = class("Folder", "Instance"),
		PlayerGui = class("PlayerGui", "Instance"),
		GuiObject = class(
			"GuiObject",
			"Instance",
			{ property("Visible", "Bool"), property("Selectable", "Bool") },
			{ "NotCreatable" }
		),
		Frame = class("Frame", "GuiObject"),
		TextLabel = class("TextLabel", "GuiObject", {
			property("Text", "String"),
			property("TextBounds", "Vector2"),
			{ Name = "TextFits", Datatype = "Bool", Scriptability = "Read", Tags = { "ReadOnly" } },
			property("Mass", "float"),
		}),
		GuiService = class("GuiService", "Instance", { property("SelectedObject", "Ref") }, { "Service" }),
	}
	classes.GuiObject.DefaultProperties.Visible = true
	classes.GuiObject.DefaultProperties.Selectable = true
	classes.TextLabel.DefaultProperties.Text = "Label"
	return Fixture.database(classes)
end

type Extra = {
	defaultProperty: ((className: string, property: string) -> unknown)?,
	handlerErrors: Environment.HandlerErrors?,
	computed: { [string]: Environment.Computed }?,
	undeclaredWrites: boolean?,
	functionDoubles: boolean?,
	ui: UiFakes.Options?,
}

local function bridge(extra: Extra?): Bridge.Bridge
	local s: Extra = extra or {}
	return Bridge.create {
		database = database(),
		typeName = Environment.typeName,
		enumType = Datatypes.enumType,
		defaultProperty = s.defaultProperty,
		handlerErrors = s.handlerErrors,
		computed = s.computed,
		undeclaredWrites = s.undeclaredWrites,
		functionDoubles = s.functionDoubles,
		ui = s.ui,
	}
end

local function plain(options: Environment.Options?): Environment.Environment
	local settings: Environment.Options = options or {}
	settings.classes = { Widget = { super = "Instance", properties = { Count = 0 }, events = { "Pinged" } } }
	return Environment.create(settings)
end

local function getters(entries: { [string]: Environment.Computed }): { [string]: Environment.Computed }
	return entries
end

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
		expectThrowExact("handler failed", pcall(writeMember, widget, "Count", 1))
		assert(widget.Count == 1 and #env.errors == 0)
		expectThrowExact("handler failed", pcall(writeMember, widget, "Parent", env.root))
		assert(widget.Parent == env.root)
		expectThrowExact("handler failed", pcall(widget.SetAttribute, widget, "Mark", 1))
		expectThrowExact("handler failed", pcall(env.poke, widget, "Count", 2))
		expectThrowExact("handler failed", pcall(env.fire, widget, "Pinged"))
		expectThrowExact("handler failed", pcall(pinged(widget).Fire, pinged(widget)))
		widget:GetAttributeChangedSignal("Other"):Connect(raiseHandler)
		expectThrowExact("handler failed", pcall(widget.SetAttribute, widget, "Other", 1))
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
		expectThrowExact("second\nfirst", pcall(writeMember, jw, "Count", 1))
		expect(ran):toBe(2)

		local nEnv = plain { handlerErrors = "raise" }
		local nw = nEnv.createInstance "Widget"
		local child = nEnv.createInstance("Widget", { Parent = nw })
		child.Destroying:Connect(raiseHandler)
		nw:GetPropertyChangedSignal("Count"):Connect(function()
			child.Count = 9
		end)
		child:GetPropertyChangedSignal("Count"):Connect(raiseHandler)
		expectThrowExact("handler failed", pcall(writeMember, nw, "Count", 1))
		expectThrowExact("handler failed", pcall(child.Destroy, child))
		nEnv.heartbeat:Connect(raiseHandler)
		expectThrowExact("handler failed", pcall(nEnv.step, 0.1))

		expectThrow("is not a valid member", pcall(writeMember, widget, "Missing", 1))
		expectThrow("handlerErrors", pcall(invoke, plain, { handlerErrors = "ignore" }))

		local frame = bridge({ handlerErrors = "raise" }).environment.createInstance "Frame"
		frame:GetPropertyChangedSignal("Visible"):Connect(raiseHandler)
		expectThrowExact("handler failed", pcall(writeMember, frame, "Visible", false))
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
		env.fakeOn(first, "IsKeyDown", function(): boolean
			return false
		end)
		expect(invoke(first.IsKeyDown, first, "A")):toBe(false)

		for _, name in { "Count", "Pinged", "Parent", "ClassName" } do
			expectThrow("cannot be a method double", pcall(env.fakeOn, first, name, noop))
		end
		expectThrow("is not a valid member", pcall(writeMember, first, "GetGuiInset", noop))

		env.fakeOn(first, "Probe", function(): number
			return 1
		end)
		expectThrow("is not a valid member", pcall(readMember, assert(first:Clone()), "Probe"))

		local dEnv = plain { functionDoubles = true }
		local dw, other = dEnv.createInstance "Widget", dEnv.createInstance "Widget"
		dw.GetFocusedTextBox = function(self: Environment.Instance): unknown
			return self
		end
		assert(invoke(dw.GetFocusedTextBox, dw) == dw)
		dw.GetFocusedTextBox = function(): unknown
			return "second"
		end
		expect(invoke(dw.GetFocusedTextBox, dw)):toBe "second"
		expectThrow("is not a valid member", pcall(readMember, other, "GetFocusedTextBox"))
		expectThrow("is not a valid member", pcall(writeMember, dw, "Missing", 5))
		expectThrow("is not a valid member", pcall(writeMember, dw, "Pinged", noop))

		local label = bridge({ functionDoubles = true }).environment.createInstance "TextLabel"
		expectThrow("requires", pcall(writeMember, label, "Text", noop))
	end)
end)

describe("rejected selection, veto and GetStyled", function()
	local function ui(selection: string?, requirePlayerGui: boolean?): Bridge.Bridge
		local mode: { ("raise" | "ignore")? } = setmetatable({}, {
			__index = function(): unknown
				return selection
			end,
		})
		return bridge { ui = { selection = mode[1], requirePlayerGui = requirePlayerGui } }
	end

	it("handles raise/ignore selection modes, requirePlayerGui, validation veto and GetStyled", function()
		local def = ui(nil)
		local dSvc = def.environment.createEngineInstance "GuiService"
		expectThrow(
			"hidden",
			pcall(writeMember, dSvc, "SelectedObject", def.environment.createInstance("Frame", { Visible = false }))
		)
		assert(dSvc.SelectedObject == nil and #assert(def.ui).rejectedSelections() == 0)

		local ign = ui "ignore"
		local env = ign.environment
		local hidden = env.createInstance("Frame", { Visible = false })
		local shown = env.createInstance("Frame", { Parent = hidden })
		local locked, open = env.createInstance("Frame", { Selectable = false }), env.createInstance "Frame"
		local svc, fired = env.createEngineInstance "GuiService", 0
		svc:GetPropertyChangedSignal("SelectedObject"):Connect(function()
			fired += 1
		end)
		svc.SelectedObject = shown
		svc.SelectedObject = locked
		assert(svc.SelectedObject == nil and fired == 0)
		local rejected = assert(ign.ui).rejectedSelections()
		assert(#rejected == 2 and rejected[1].target == shown)
		expect(rejected[1].reason):toContain "hidden"
		expect(rejected[2].reason):toContain "selectable"
		svc.SelectedObject = open
		assert(svc.SelectedObject == open and fired == 1 and #assert(ign.ui).rejectedSelections() == 2)
		expectThrow("GuiObject", pcall(writeMember, svc, "SelectedObject", env.createInstance "Folder"))
		expectThrow("requires", pcall(writeMember, svc, "SelectedObject", 5))

		for _, mode in { "raise", "ignore" } do
			local b = ui(mode, true)
			local s = b.environment.createEngineInstance "GuiService"
			expectThrow("PlayerGui", pcall(writeMember, s, "SelectedObject", b.environment.createInstance "Frame"))
			local inside = b.environment.createInstance("Frame", { Parent = b.environment.createInstance "PlayerGui" })
			s.SelectedObject = inside
			expect(s.SelectedObject == inside):toBe(true)
		end
		expectThrow("selection must be", pcall(ui, "drop", nil))

		local vEnv = plain {
			validateProperty = function(_className: string, prop: string, value: unknown): boolean?
				return if prop == "Count" and value == 99 then false else nil
			end,
		}
		local vw, vFired = vEnv.createInstance "Widget", 0
		vw:GetPropertyChangedSignal("Count"):Connect(function()
			vFired += 1
		end)
		vw.Count = 99
		assert(vw.Count == 0 and vFired == 0)
		vEnv.poke(vw, "Count", 99)
		assert(vw.Count == 0)
		vw.Count = 3
		assert(vw.Count == 3 and vFired == 1)

		local label = bridge().environment.createInstance "TextLabel"
		local styled, sFired = label.GetStyled, 0
		signal(invoke(label.GetStyledPropertyChangedSignal, label, "Text")):Connect(function()
			sFired += 1
		end)
		expect(invoke(styled, label, "Text")):toBe "Label"
		label.Text = "changed"
		assert(invoke(styled, label, "Text") == "changed" and sFired == 0)
		expectThrow("is not a valid member", pcall(invoke, styled, label, "Nope"))
	end)
end)

describe("datatype shells and defaults", function()
	it("supports TweenInfo, FloatCurveKey and Path2DControlPoint fields and equality", function()
		local defaults = Datatypes.TweenInfo.new()
		assert(
			defaults.Time == 1
				and defaults.EasingStyle == Datatypes.Enum.EasingStyle.Quad
				and defaults.EasingDirection == Datatypes.Enum.EasingDirection.Out
				and defaults.RepeatCount == 0
				and defaults.Reverses == false
				and defaults.DelayTime == 0
		)
		local full = Datatypes.TweenInfo.new(
			2,
			Datatypes.Enum.EasingStyle.Linear,
			Datatypes.Enum.EasingDirection.In,
			3,
			true,
			0.5
		)
		assert(full.Time == 2 and full.RepeatCount == 3 and full.Reverses and full.DelayTime == 0.5)
		assert(
			Datatypes.TweenInfo.new(1) == defaults
				and Datatypes.TweenInfo.new(2) ~= defaults
				and Datatypes.typeName(full) == "TweenInfo"
		)

		local widget = plain().createInstance "Widget"
		widget:SetAttribute("Info", Datatypes.TweenInfo.new(4))
		expect(record(widget:GetAttribute "Info").Time):toBe(4)
		local linear = Datatypes.Enum.KeyInterpolationMode.Linear
		local key = Datatypes.FloatCurveKey.new(0.5, 2, linear)
		expectThrow("FloatCurveKey", pcall(widget.SetAttribute, widget, "Key", key))
		assert(key.Time == 0.5 and key.Value == 2 and key.Interpolation == linear)
		assert(
			key == Datatypes.FloatCurveKey.new(0.5, 2, linear)
				and key ~= Datatypes.FloatCurveKey.new(0.5, 3, linear)
				and Datatypes.typeName(key) == "FloatCurveKey"
		)

		local pos = Datatypes.UDim2.new(0.5, 1, 0.25, 2)
		local pt = Datatypes.Path2DControlPoint.new(pos)
		assert(
			pt.Position == pos
				and pt.LeftTangent == Datatypes.UDim2.new(0, 0, 0, 0)
				and pt.RightTangent == Datatypes.UDim2.new(0, 0, 0, 0)
		)
		local tan = Datatypes.UDim2.new(0, 3, 0, 4)
		local fullPt = Datatypes.Path2DControlPoint.new(pos, tan, tan)
		assert(
			fullPt == Datatypes.Path2DControlPoint.new(pos, tan, tan)
				and fullPt ~= pt
				and Datatypes.typeName(pt) == "Path2DControlPoint"
		)
		assert(fullPt.LeftTangent.X.Offset == 3)
	end)

	it("consults defaultProperty hook and restores defaults via ResetPropertyToDefault", function()
		local asked: { string } = {}
		local built = bridge {
			defaultProperty = function(className: string, prop: string): unknown
				table.insert(asked, className .. "." .. prop)
				return if prop == "Mass" then 5 else nil
			end,
		}
		local label = built.environment.createInstance "TextLabel"
		assert(label.Mass == 5 and label.Text == "Label" and label.TextBounds == nil)
		assert(table.find(asked, "TextLabel.Text") == nil and table.find(asked, "TextLabel.TextBounds") ~= nil)
		expect(bridge().environment.createInstance("TextLabel").Mass):toBe(nil)

		local fired = 0
		label:GetPropertyChangedSignal("Mass"):Connect(function()
			fired += 1
		end)
		label.Mass = 9
		label.Text = "x"
		local reset = label.ResetPropertyToDefault
		reset(label, "Mass")
		reset(label, "Text")
		assert(label.Mass == 5 and label.Text == "Label" and fired == 2)
		reset(label, "Mass")
		expect(fired):toBe(2)
		label.TextBounds = Datatypes.Vector2.new(1, 1)
		reset(label, "TextBounds")
		expect(label.TextBounds):toBe(nil)
		expectThrow("is not a valid member", pcall(reset, label, "Nope"))

		local widget = plain().createInstance "Widget"
		widget.Count = 4
		widget.ResetPropertyToDefault(widget, "Count")
		expect(widget.Count):toBe(0)
	end)
end)

describe("computed properties, undeclared access and observation", function()
	it("supports computed getters, inheritance, cloning and writable computed properties", function()
		local seen: { Environment.Instance }, hooked: { Environment.Instance } = {}, {}
		local built = bridge {
			ui = {},
			computed = getters {
				["TextLabel.TextBounds"] = function(object: Environment.Instance): unknown
					table.insert(seen, object)
					return Datatypes.Vector2.new(#asString(object.Text) * 8, 16)
				end,
				["TextLabel.TextFits"] = function(): unknown
					return true
				end,
			},
		}
		local conn = built.environment.onClone(function(_src, copy)
			table.insert(hooked, copy)
		end)
		local parent = built.environment.createInstance "Frame"
		local label = built.environment.createInstance("TextLabel", { Text = "abc", Parent = parent })
		assert(record(label.TextBounds).X == 24 and parent.Visible and label.TextFits)
		label.Text = "abcd"
		expect(record(label.TextBounds).X):toBe(32)
		label.Text = "abc"
		local copy = assert(label:Clone())
		assert(copy.TextFits and record(copy.TextBounds).X == 24 and seen[#seen] == copy and hooked[1] == copy)
		local tree = assert(parent:Clone())
		local child = tree:GetChildren()[1]
		assert(
			child ~= label
				and child.TextFits
				and record(child.TextBounds).X == 24
				and seen[#seen] == child
				and #hooked == 3
		)
		conn:Disconnect()

		local answer: unknown = true
		local env = plain {
			computed = getters {
				["Instance.Depth"] = function(object: Environment.Instance): unknown
					local depth, walk = 0, object.Parent
					while walk ~= nil do
						depth += 1
						walk = walk.Parent
					end
					return depth
				end,
				["Widget.Count"] = function(): unknown
					return 1
				end,
				["Folder.OnlyFolder"] = function(): unknown
					return 1
				end,
				["Widget.Fits"] = {
					get = function(): unknown
						return answer
					end,
					writable = true,
				},
			},
		}
		local widget = env.createInstance("Widget", { Parent = env.createInstance "Folder" })
		expect(widget.Depth):toBe(1)
		expectThrow("read-only", pcall(writeMember, widget, "Depth", 3))
		expectThrow("computed", pcall(env.poke, widget, "Depth", 3))
		expect((pcall(widget.GetPropertyChangedSignal, widget, "Depth"))):toBe(true)
		expectThrow("read-only", pcall(writeMember, widget, "Count", 2))
		expectThrow("computed", pcall(env.poke, widget, "Count", 2))
		expectThrow("is not a valid member", pcall(readMember, widget, "OnlyFolder"))

		local fired = 0
		widget:GetPropertyChangedSignal("Fits"):Connect(function()
			fired += 1
		end)
		widget.Fits = false
		assert(fired == 1 and widget.Fits == true and env.propertyOf(widget, "Fits") == false)
		widget.Fits = true
		widget.Fits = false
		widget.Fits = true
		widget.Fits = true
		expect(fired):toBe(4)
		env.poke(widget, "Fits", 7)
		assert(fired == 5 and env.propertyOf(widget, "Fits") == 7)
		answer = nil
		expect(widget.Fits):toBe(7)
		local wCopy = assert(widget:Clone())
		assert(env.propertyOf(wCopy, "Fits") == 7 and wCopy.Fits == 7)
	end)

	it("handles default, undeclaredReads and undeclaredWrites modes cleanly", function()
		local strict = plain()
		local sw = strict.createInstance "Widget"
		expectThrow("is not a valid member", pcall(writeMember, sw, "Extra", 1))
		expectThrow("is not a valid member", pcall(strict.poke, sw, "Extra", 1))
		expectThrow(
			"is not a valid member",
			pcall(readMember, Environment.create({}).createInstance("Folder", { Name = "strict" }), "Missing")
		)

		local relaxed = Environment.create { undeclaredReads = "nil" }
		local parent = relaxed.createInstance("Folder", { Name = "relaxed" })
		local child = relaxed.createInstance("Folder", { Name = "Child", Parent = parent })
		assert(
			parent.Missing == nil and record(parent)[1] == nil and parent.Child == child and parent.Name == "relaxed"
		)
		expectThrow("is not a valid member", pcall(writeMember, parent, "Missing", 1))

		local env = plain { undeclaredWrites = true }
		local widget, fired = env.createInstance "Widget", 0
		widget:GetPropertyChangedSignal("Extra"):Connect(function()
			fired += 1
		end)
		widget.Extra = 1
		assert(widget.Extra == 1 and fired == 1)
		env.poke(widget, "Extra", 2)
		assert(widget.Extra == 2 and fired == 2 and assert(widget:Clone()).Extra == 2)
		expectThrow("is not a valid member", pcall(readMember, widget, "NeverWritten"))
		expectThrow("is not a valid member", pcall(writeMember, widget, "Pinged", 1))
		expectThrow("is not a valid member", pcall(writeMember, widget, "ClassName", "Other"))

		local label = bridge({ undeclaredWrites = true }).environment.createInstance "TextLabel"
		label.Extra = "free"
		assert(label.Extra == "free" and not pcall(writeMember, label, "Text", 5))
	end)

	it("records observer identity, supports filters, tracks clones and keeps injected fault subjects", function()
		local env = plain()
		local events: { Environment.Event }, destroys: { Environment.Event }, counts: { Environment.Event } = {}, {}, {}
		env.observe(function(event)
			table.insert(events, event)
		end)
		env.observe(function(event)
			table.insert(destroys, event)
		end, { operations = { "destroy" } })
		local counting = env.observe(function(event)
			table.insert(counts, event)
		end, { operations = { "setProperty" }, members = { "Count" } })
		local first, second, folder =
			env.createInstance "Widget", env.createInstance "Widget", env.createInstance "Folder"
		first.Count = 1
		first.Name = "Renamed"
		counting:Disconnect()
		first.Count = 2
		second.Count = 5
		first:SetAttribute("mark", "a")
		first:SetAttribute("mark", nil)
		first.Parent = folder
		first:Destroy()

		local writes: { [Environment.Instance]: number } = {}
		for _, event in events do
			assert(event.object ~= nil)
			if event.operation == "setProperty" then
				writes[event.object] = (writes[event.object] or 0) + 1
			end
		end
		assert(writes[first] == 3 and writes[second] == 1)
		assert(events[1].operation == "create" and events[1].object == first and events[1].subject == "Widget")
		assert(events[4].member == "Count" and events[4].value == 1)
		assert(events[8].operation == "setAttribute" and events[8].value == "a" and events[9].value == nil)
		assert(events[10].operation == "setParent" and events[10].value == folder)
		assert(events[11].operation == "destroy" and events[11].object == first)
		assert(
			#counts == 1
				and counts[1].member == "Count"
				and counts[1].value == 1
				and counts[1].subject == 'Widget "Widget"'
		)
		assert(#destroys == 1 and destroys[1].operation == "destroy" and destroys[1].object == first)

		local built = bridge()
		local recorder = built.record()
		local label = built.environment.createInstance("TextLabel", { Text = "x" })
		local copy = label:Clone()
		local created: { Environment.Instance } = {}
		for _, event in recorder.events do
			if event.operation == "create" then
				table.insert(created, event.object)
			end
		end
		assert(created[1] == label and created[2] == copy)
		built.faults.inject("setProperty", 1)
		expect((pcall(writeMember, label, "Text", "y"))):toBe(false)
		local last = recorder.events[#recorder.events]
		assert(last.injected and last.object == label and last.value == "y")
		recorder.stop()
	end)
end)

return nil
