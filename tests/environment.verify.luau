--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Roblox = require "../src/roblox"
local Datatypes = require "../src/roblox/datatypes"
local Environment = require "../src/roblox/environment"

local function noop(...: unknown) end

local function const(value: unknown): (...unknown) -> unknown
	return function(...: unknown): unknown
		return value
	end
end

local function constNumber(value: number): (...unknown) -> number
	return function(...: unknown): number
		return value
	end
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
	local view: { Environment.Signal } = setmetatable({}, { __index = const(value) })
	local result = view[1]
	assert(type(result.Connect) == "function" and type(result.Wait) == "function" and type(result.Fire) == "function")
	return result
end

local function expectThrow(needle: string, ok: boolean, message: unknown)
	assert(not ok, "expected the call to raise")
	expect(tostring(message)):toContain(needle)
end

local function readMember(target: unknown, key: string): unknown
	return record(target)[key]
end

local function writeMember(target: unknown, key: string, value: unknown)
	record(target)[key] = value
end

local function push(list: { string }, tag: string): (...unknown) -> ()
	return function()
		table.insert(list, tag)
	end
end

local function expectClean(env: Roblox.Environment)
	assert(env.liveConnections() == 0 and env.scheduler.pending() == 0 and #env.scheduler.failures == 0)
end

local function environment(): Roblox.Environment
	return Roblox.testEnvironment {
		classes = {
			Widget = {
				super = "Instance",
				properties = { Label = "", Count = 0 },
				events = { "Pinged" },
				methods = {
					Ping = true,
					Double = function(self: Environment.Instance, value: number): number
						local count = self.Count
						assert(type(count) == "number")
						return value * 2 + count
					end,
				},
			},
		},
	}
end

describe("roblox test environment", function()
	it("class defaults require declared properties and allocate no instances", function()
		local env = environment()
		local before = env.liveObjects()
		assert(
			env.defaultClassProperty("Widget", "Count") == 0
				and env.defaultClassProperty("Widget", "Archivable") == true
				and env.liveObjects() == before
		)
		assert(
			not pcall(env.defaultClassProperty, "Missing", "Count")
				and not pcall(env.defaultClassProperty, "Widget", "Missing")
		)
	end)

	it("checked instance lookup preserves identity and rejects unregistered values", function()
		local env = environment()
		local widget = env.createInstance "Widget"
		local value: unknown = widget
		assert(rawget(widget, "__state") == nil and select("#", Roblox.assertInstance(value)) == 1)
		local instance = Roblox.assertInstance(value)
		expect(instance):toBe(widget)
		env.poke(instance, "Count", 7)
		expect(widget.Count):toBe(7)
		widget:Destroy()
		expect(Roblox.assertInstance(value)):toBe(widget)
		local invalidValues: { unknown } =
			{ false, 1, "Instance", {}, { ClassName = "Widget" }, Datatypes.Vector2.zero }
		for _, invalid in invalidValues do
			expectThrow("expected a simulated Instance", pcall(Roblox.assertInstance, invalid))
		end
		expectThrow("expected a simulated Instance", pcall(Roblox.assertInstance, nil))
	end)

	it("native signal and connection type identity belongs only to authoritative signals", function()
		local env = environment()
		local sig = env.newSignal()
		local conn = sig:Connect(noop)
		local widget = env.createInstance "Widget"
		assert(Environment.typeName(sig) == "RBXScriptSignal" and Environment.typeName(conn) == "RBXScriptConnection")
		assert(
			Environment.typeName(env.heartbeat) == "RBXScriptSignal"
				and Environment.typeName(widget.Pinged) == "RBXScriptSignal"
		)
		assert(Environment.typeName { Connect = noop, Wait = noop } == "table")
		assert(Environment.typeName { Connect = sig.Connect, Wait = sig.Wait } == "table")
		assert(Environment.typeName { Connected = true, Disconnect = conn.Disconnect } == "table")
		conn:Disconnect()
		widget:Destroy()
		assert(Environment.typeName(conn) == "RBXScriptConnection" and env.liveConnections() == 0)
		assert(Environment.typeName(widget) == "Instance" and Environment.isInstance(widget))
	end)

	it("Studio 0.744 Objects inherit only Object members and use environment-owned cleanup", function()
		local env = Environment.create { classes = { VirtualInput = { super = "Object", creatable = false } } }
		local object = env.createEngineObject "VirtualInput"
		assert(
			object.ClassName == "VirtualInput"
				and object:IsA "VirtualInput"
				and object:IsA "Object"
				and not object:IsA "Instance"
				and not Environment.isInstance(object)
		)
		expectThrow("expected a simulated Instance", pcall(Roblox.assertInstance, object))
		for _, name in { "Name", "Archivable", "Parent", "Destroy", "GetChildren", "ChildAdded", "Destroying" } do
			expectThrow("not a valid member", pcall(readMember, object, name))
		end
		expectThrow("not a valid member", pcall(writeMember, object, "Parent", env.root))
		expectThrow("Unable to create", pcall(env.createInstance, "VirtualInput", nil))
		expectThrow("requires an Instance class", pcall(env.createEngineInstance, "VirtualInput", nil))
		expectThrow("Unable to create", pcall(env.createEngineObject, "Missing", nil))
		expect(Environment.typeName(object)):toBe "Object"
		local changed = object.Changed:Connect(noop)
		expect(object:GetPropertyChangedSignal "ClassName"):toBe(object:GetPropertyChangedSignal "ClassName")
		assert(env.liveConnections() == 1 and env.liveObjects() == 1)
		expectThrow("must belong to this environment", pcall(Environment.create().releaseObject, object))
		env.releaseObject(object)
		env.releaseObject(object)
		assert(
			Environment.typeName(object) == "Object"
				and not Environment.isInstance(object)
				and not changed.Connected
				and env.liveConnections() == 0
				and env.liveObjects() == 0
		)
	end)

	it(
		"scoped method doubles restore predecessors, preserve explicit assignments and keep computed precedence",
		function()
			local env = environment()
			local object = env.createInstance "Folder"
			local baseline = env.fakeOn(object, "Read", constNumber(1))
			local first = env.fakeOn(object, "Read", constNumber(2))
			local second = env.fakeOn(object, "Read", constNumber(3))
			expect(object.Read == object.Read):toBe(true)
			local function read(): unknown
				return (invoke(object.Read, object))
			end
			expect(read()):toEqual(3)
			first()
			expect(read()):toEqual(3)
			second()
			expect(read()):toEqual(1)
			second()
			first()
			expect(read()):toEqual(1)
			baseline()
			expect((pcall(read))):toEqual(false)

			local dblEnv = Environment.create { functionDoubles = true }
			local dblObj = dblEnv.createInstance "Folder"
			dblObj.Read = constNumber(7)
			local dispose = dblEnv.fakeOn(dblObj, "Read", constNumber(9))
			dblObj.Read = constNumber(11)
			dispose()
			expect(invoke(dblObj.Read, dblObj)):toEqual(11)

			local computed: { [string]: Environment.Computed } = {}
			local cEnv = Environment.create { computed = computed }
			local folder = cEnv.createInstance "Folder"
			folder:SetAttribute("Value", 7)
			local method = folder.GetAttribute
			assert(type(method) == "function")
			expect(method(folder, "Value")):toEqual(7)
			local release = cEnv.fakeOn(folder, "GetAttribute", constNumber(11))
			local overridden = folder.GetAttribute
			assert(type(overridden) == "function")
			expect(overridden(folder, "Value")):toEqual(11)
			release()
			expect(folder.GetAttribute):toBe(method)
			computed["Folder.GetAttribute"] = const(13)
			expect(folder.GetAttribute):toEqual(13)
			computed["Folder.GetAttribute"] = nil
			assert(folder.GetAttribute == method and method(folder, "Value") == 7)
		end
	)

	it("yielding signal listeners do not suspend the emitter or other listeners", function()
		local env = environment()
		local sig: Environment.Signal<number> = env.newSignal()
		local waiting: thread?, completed, observed = nil, 0, 0
		sig:Connect(function(value: number)
			env.scheduler.block(function(thread: thread)
				waiting = thread
			end)
			completed = value
		end)
		sig:Connect(function(value: number)
			observed = value
		end)
		sig:Fire(7)
		assert(observed == 7 and completed == 0)
		sig:DisconnectAll()
		env.scheduler.resume(assert(waiting))
		env.scheduler.drain(20)
		assert(completed == 7 and #env.scheduler.failures == 0)
	end)

	it("Signal.Wait delivers tuples with nils, releases on cancel and preserves scheduler contexts", function()
		local env = environment()
		local sig: Environment.Signal = env.newSignal()
		sig:Fire "past"
		local result: { [number]: unknown, n: number }? = nil
		local waiter = env.task.spawn(function()
			result = table.pack(sig:Wait())
		end)
		env.scheduler.drain(20)
		assert(result == nil and env.liveConnections() == 1)
		sig:Fire("next", nil, 3, nil)
		sig:Fire "later"
		expect(env.liveConnections()):toEqual(0)
		env.scheduler.drain(20)
		local v = assert(result)
		assert(
			v.n == 4
				and v[1] == "next"
				and v[2] == nil
				and v[3] == 3
				and v[4] == nil
				and coroutine.status(waiter) == "dead"
				and #env.scheduler.failures == 0
		)

		local resumed = false
		local canceled = env.task.spawn(function()
			sig:Wait()
			resumed = true
		end)
		env.scheduler.drain(20)
		expect(env.liveConnections()):toEqual(1)
		env.task.cancel(canceled)
		expect(env.liveConnections()):toEqual(0)
		sig:Fire(1)
		env.scheduler.drain(20)
		assert(not resumed)
		expectClean(env)

		local results: { string } = {}
		for _, tag in { "first", "second" } do
			env.scheduler.spawnTagged(tag, function()
				local received = sig:Wait()
				table.insert(results, tostring(env.scheduler.context()) .. ":" .. tostring(received))
			end)
		end
		env.scheduler.drain(20)
		sig:Fire(7)
		expect(results):toEqual { "second:7", "first:7" }
		expect(env.liveConnections()):toEqual(0)
	end)

	it("scheduler block cleanup runs once on resume, cancel, sync resume and cleanup failure", function()
		local env = environment()
		local cleanups, completed = 0, false
		local function bump()
			cleanups += 1
		end
		local waiter = env.task.spawn(function()
			env.scheduler.block(function()
				return bump
			end)
			completed = true
		end)
		env.scheduler.resume(waiter)
		expect(cleanups):toBe(1)
		env.step(0)
		expect(completed):toBe(true)
		env.task.cancel(waiter)
		expect(cleanups):toBe(1)

		local canceled = env.task.spawn(function()
			env.scheduler.block(function()
				return bump
			end)
		end)
		env.task.cancel(canceled)
		env.task.cancel(canceled)
		assert(cleanups == 2 and #env.scheduler.failures == 0)

		local syncCompleted = false
		env.task.spawn(function()
			env.scheduler.block(function(thread: thread)
				env.scheduler.resume(thread)
				return bump
			end)
			syncCompleted = true
		end)
		env.step(0)
		assert(syncCompleted and cleanups == 3)

		local broken = env.task.spawn(function()
			env.scheduler.block(function()
				return function()
					error "cleanup fixture failure"
				end
			end)
		end)
		env.task.cancel(broken)
		assert(coroutine.status(broken) == "dead" and #env.scheduler.failures == 1)
		expect(env.scheduler.failures[1]):toContain "cleanup fixture failure"
	end)

	it("cancels and releases delayed tasks from the scheduler", function()
		local env = environment()
		local ran = 0
		local delayed = env.task.delay(5, function()
			ran += 1
		end)
		expect(env.scheduler.pending()):toBe(1)
		env.task.cancel(delayed)
		expect(env.scheduler.pending()):toBe(0)
		env.step(10)
		expect(ran):toBe(0)

		for _ = 1, 200 do
			env.task.delay(1, function()
				ran += 1
			end)
		end
		env.step(1)
		assert(ran == 200 and env.scheduler.pending() == 0)
	end)

	it("propertyOf inspects declared callbacks while instance reads remain forbidden", function()
		local env = environment()
		local access: { [string]: "read" | "write" | "callback" | "none" } = { OnInvoke = "callback" }
		env.defineClass("CallbackFixture", { super = "Instance", properties = { OnInvoke = false }, access = access })
		local object = env.createInstance "CallbackFixture"
		local callback = constNumber(42)
		object.OnInvoke = callback
		expect(env.propertyOf(object, "OnInvoke") == callback):toBe(true)
		expectThrow("you can only set the callback value", pcall(readMember, object, "OnInvoke"))
		env.fakeOn(object, "Handler", callback)
		expect(env.propertyOf(object, "Handler")):toBe(nil)
	end)

	it(
		"computed lookup supports dynamic getters, frozen caching, replacement, removal and inheritance changes",
		function()
			local dynamic: { [string]: Environment.Computed } = {}
			setmetatable(dynamic, {
				__index = function(_: unknown, key: string): Environment.Computed?
					return if key == "Folder.Count" then const(7) else nil
				end,
			})
			expect(Environment.create({ computed = dynamic }).createInstance("Folder").Count):toEqual(7)

			local frozen: { [string]: Environment.Computed } =
				{ ["Folder.Count"] = const(1), ["Basis.Count"] = const(2) }
			local fEnv = Environment.create { computed = table.freeze(frozen) }
			fEnv.defineClass("Basis", { super = "Folder", properties = { Count = 0 } })
			fEnv.defineClass("Probe", { super = "Folder", properties = { Count = 0 } })
			local fProbe = fEnv.createInstance "Probe"
			expect(fProbe.Count):toEqual(1)
			expect(fProbe.Count):toEqual(1)
			fEnv.defineClass("Probe", { super = "Basis", properties = { Count = 0 } }, { replace = true })
			expect(fEnv.createInstance("Probe").Count):toEqual(2)

			local computed: { [string]: Environment.Computed } = {}
			local env = Environment.create { computed = computed }
			env.defineClass("Probe", { super = "Folder", properties = { Count = 0 } })
			local probe = env.createInstance "Probe"
			expect(probe.Count):toEqual(0)
			computed["Folder.Count"] = const(1)
			expect(probe.Count):toEqual(1)
			expectThrow("read-only", pcall(writeMember, probe, "Count", 2))
			local entry: { get: (Environment.Instance) -> unknown, writable: boolean? } =
				{ get = const(nil), writable = true }
			computed["Folder.Count"] = entry
			probe.Count = 2
			expect(probe.Count):toEqual(2)
			entry.writable = false
			expect(probe.Count):toEqual(nil)
			computed["Folder.Count"] = nil
			probe.Count = 3
			expect(probe.Count):toEqual(3)
			computed["Basis.Count"] = const(4)
			env.defineClass("Probe", { super = "Basis", properties = { Count = 0 } }, { replace = true })
			expect(probe.Count):toEqual(4)
		end
	)

	it("retains unobserved property, attribute, event and hierarchy fires and materializes signals mid-fire", function()
		local env = environment()
		local widget = env.createInstance "Widget"
		widget.Count = 1
		widget.Count = 2
		widget:SetAttribute("Probe", 1)
		env.fire(widget, "Pinged", "before")
		local changed = widget:GetPropertyChangedSignal "Count"
		local attribute = widget:GetAttributeChangedSignal "Probe"
		local pinged = signal(widget.Pinged)
		assert(
			env.firesOf(changed) == 2
				and env.firesOf(attribute) == 1
				and env.signalOf(widget, "Pinged").fires() == 1
				and env.liveConnections() == 0
		)
		local calls: { string } = {}
		changed:Connect(push(calls, "property"))
		attribute:Connect(push(calls, "attribute"))
		local connection = pinged:Connect(function(value: unknown)
			table.insert(calls, tostring(value))
		end)
		expect(calls):toEqual {}
		widget.Count = 3
		widget:SetAttribute("Probe", 2)
		env.fire(widget, "Pinged", "after")
		expect(calls):toEqual { "property", "attribute", "after" }
		expect(env.firesOf(changed)):toEqual(3)
		widget:Destroy()
		assert(
			not connection.Connected and env.liveConnections() == 0 and env.signalOf(widget, "Destroying").fires() == 1
		)

		local mid = env.createInstance "Widget"
		mid.Count = 1
		local changes: { string } = {}
		mid.Changed:Connect(function(property: string)
			expect(env.firesOf(mid:GetPropertyChangedSignal "Count")):toEqual(1)
			mid:GetPropertyChangedSignal("Count"):Connect(push(changes, property))
		end)
		mid.Count = 2
		expect(changes):toEqual { "Count" }
		expect(env.firesOf(mid:GetPropertyChangedSignal "Count")):toEqual(2)

		local parent = env.createInstance "Folder"
		local child = env.createInstance("Folder", { Parent = parent })
		child.Parent = nil
		assert(
			env.signalOf(parent, "ChildAdded").fires() == 1
				and env.signalOf(parent, "ChildRemoved").fires() == 1
				and env.signalOf(parent, "DescendantAdded").fires() == 1
				and env.signalOf(parent, "DescendantRemoving").fires() == 1
				and env.signalOf(child, "AncestryChanged").fires() == 2
				and env.firesOf(child:GetPropertyChangedSignal "Parent") == 2
		)
		child:Destroy()
		expect(env.signalOf(child, "Destroying").fires()):toEqual(1)
	end)

	it("lets a class override a builtin with its own method", function()
		local env, calls = environment(), 0
		env.defineClass("Probe", {
			super = "Instance",
			methods = {
				Clone = function(): number
					calls += 1
					return calls
				end,
			},
		})
		local probe = env.createInstance "Probe"
		assert(invoke(probe.Clone, probe) == 1 and calls == 1 and env.createInstance("Folder"):Clone() ~= nil)
	end)

	it("clones archivable trees and remaps only internal instance references", function()
		local env = environment()
		env.defineClass("Link", { super = "Instance", properties = { Target = false } })
		local root = env.createInstance "Model"
		local child = env.createInstance("Link", { Parent = root })
		local external = env.createInstance "Folder"
		local excluded = env.createInstance("Folder", { Parent = root, Archivable = false })
		local sibling = env.createInstance("Link", { Parent = root, Target = external })
		child.Target = sibling
		root.PrimaryPart = child
		child:SetAttribute("Count", 3)
		child:AddTag "selected"
		local clone = assert(root:Clone())
		local children = clone:GetChildren()
		assert(#children == 2 and clone.Parent == nil and clone.PrimaryPart == children[1])
		assert(children[1].Target == children[2] and children[2].Target == external)
		assert(children[1]:GetAttribute "Count" == 3 and children[1]:HasTag "selected")
		children[1]:RemoveTag "selected"
		assert(child:HasTag "selected" and excluded:Clone() == nil)
		clone:Destroy()
		expect(env.isAlive(child)):toEqual(true)
	end)

	it("recursive class lookup and ancestor lookup distinguish inheritance", function()
		local env = environment()
		env.defineClass("Special", { super = "Widget" })
		local parent = env.createInstance("Special", { Parent = env.root })
		local folder = env.createInstance("Folder", { Parent = parent })
		local child = env.createInstance("Special", { Parent = folder })
		assert(parent:FindFirstChildWhichIsA "Widget" == nil and parent:FindFirstChildWhichIsA("Widget", true) == child)
		assert(
			child:FindFirstAncestorWhichIsA "Widget" == parent
				and child:FindFirstAncestorOfClass "Widget" == nil
				and child:FindFirstAncestorOfClass "Special" == parent
		)
	end)

	it("creates declared classes with inherited defaults and resolves child vs member access", function()
		local env = environment()
		local widget = env.createInstance("Widget", { Label = "go" })
		assert(
			widget.ClassName == "Widget"
				and widget.Name == "Widget"
				and widget.Label == "go"
				and widget.Count == 0
				and widget:IsA "Instance"
		)
		expectThrow('Unable to create an Instance of type "Missing"', pcall(env.createInstance, "Missing", nil))
		expectThrow('Unable to create an Instance of type "Instance"', pcall(env.createInstance, "Instance", nil))
		expectThrow('Lable is not a valid member of Widget "Widget"', pcall(writeMember, widget, "Lable", "x"))

		local parent = env.createInstance("Widget", { Label = "own", Parent = env.root })
		local first = env.createInstance("Folder", { Name = "Slot", Parent = parent })
		env.createInstance("Folder", { Name = "Slot", Parent = parent })
		local other = env.createInstance("Folder", { Name = "Other", Parent = parent })
		assert(
			parent.Slot == first
				and parent["Other"] == other
				and parent:FindFirstChild "Slot" == first
				and parent:FindFirstChild "Absent" == nil
				and parent:WaitForChild "Slot" == first
		)
		expectThrow('Absent is not a valid member of Widget "Widget"', pcall(readMember, parent, "Absent"))
		expectThrow(
			'Slot is not a valid member of Widget "Widget"',
			pcall(writeMember, parent, "Slot", env.createInstance "Folder")
		)

		for _, name in { "Label", "Pinged", "Double", "Destroy" } do
			env.createInstance("Folder", { Name = name, Parent = parent })
		end
		assert(
			parent.Label == "own"
				and signal(parent.Pinged).Connect ~= nil
				and invoke(parent.Double, parent, 1) == 2
				and type(parent.Destroy) == "function"
				and parent.ClassName == "Widget"
		)

		local elsewhere = env.createInstance("Widget", { Parent = env.root })
		local child = env.createInstance("Folder", { Name = "Before", Parent = parent })
		expect(parent.Before == child):toEqual(true)
		child.Name = "After"
		expect(parent.After == child):toEqual(true)
		expectThrow("Before is not a valid member", pcall(readMember, parent, "Before"))
		child.Parent = elsewhere
		expectThrow("After is not a valid member", pcall(readMember, parent, "After"))
		expect(elsewhere.After == child):toEqual(true)
		child:Destroy()
		expectThrow("After is not a valid member", pcall(readMember, elsewhere, "After"))
	end)

	it("WaitForChild handles immediate hits, timeout validation, renames, arrival, timeout and cancellation", function()
		local env = environment()
		local parent = env.createInstance "Folder"
		for _, timeout in { 0, -1 } do
			expectThrow(
				"illegal argument #2 (timeOut must be greater than 0)",
				pcall(parent.WaitForChild, parent, "Ready", timeout)
			)
		end
		local existing = env.createInstance("Folder", { Name = "Ready", Parent = parent })
		expect(parent:WaitForChild("Ready", 1) == existing):toBe(true)
		expectThrow(
			"illegal argument #2 (timeOut must be greater than 0)",
			pcall(parent.WaitForChild, parent, "Ready", 0)
		)
		expectClean(env)

		local pRename = env.createInstance "Folder"
		local renamed = env.createInstance("Folder", { Name = "Other", Parent = pRename })
		local got: Environment.Instance?
		env.task.spawn(function()
			got = pRename:WaitForChild("Ready", 2)
		end)
		renamed.Name = "Ready"
		env.step(0)
		expect(got == renamed):toBe(true)
		expectClean(env)

		local pDetach = env.createInstance "Folder"
		got = nil
		env.task.spawn(function()
			got = pDetach:WaitForChild("Ready", 2)
		end)
		local removed = env.createInstance("Folder", { Name = "Other", Parent = pDetach })
		removed.Parent = nil
		removed.Name = "Ready"
		env.step(0)
		expect(got):toBe(nil)
		local added = env.createInstance("Folder", { Name = "Other", Parent = pDetach })
		added.Name = "Ready"
		env.step(0)
		expect(got == added):toBe(true)
		expectClean(env)

		local pDirect, completed = env.createInstance "Folder", false
		got = nil
		env.task.spawn(function()
			got = pDirect:WaitForChild("Ready", 10)
			completed = true
		end)
		local nested = env.createInstance("Folder", { Name = "Other", Parent = pDirect })
		env.createInstance("Folder", { Name = "Ready", Parent = nested })
		env.step(1)
		expect(completed):toBe(false)
		local direct = env.createInstance("Folder", { Name = "Ready", Parent = pDirect })
		env.step(0)
		assert(got == direct and completed)
		expectClean(env)

		local pTimeout = env.createInstance "Folder"
		local timedResult: Environment.Instance?, completions = pTimeout, 0
		env.task.spawn(function()
			timedResult = pTimeout:WaitForChild("Ready", 2)
			completions += 1
		end)
		env.step(1)
		expect(completions):toBe(0)
		env.step(1)
		assert(timedResult == nil and completions == 1)
		env.createInstance("Folder", { Name = "Ready", Parent = pTimeout })
		env.step(10)
		expect(completions):toBe(1)
		expectClean(env)

		local pNil = env.createInstance "Folder"
		got = nil
		env.task.spawn(function()
			got = pNil:WaitForChild("Ready", nil)
		end)
		env.step(20)
		expect(got):toBe(nil)
		local late = env.createInstance("Folder", { Name = "Ready", Parent = pNil })
		env.step(0)
		expect(got == late):toBe(true)
		expectClean(env)

		local timeouts: { number? } = { nil, 1 }
		for _, timeout in timeouts do
			local pCancel, resumed = env.createInstance "Folder", false
			local waiter = env.task.spawn(function()
				if timeout == nil then
					pCancel:WaitForChild "Ready"
				else
					pCancel:WaitForChild("Ready", timeout)
				end
				resumed = true
			end)
			env.task.cancel(waiter)
			expectClean(env)
			if timeout == nil then
				env.createInstance("Folder", { Name = "Ready", Parent = pCancel })
				env.step(0)
			else
				env.step(1)
			end
			expect(resumed):toBe(false)
			expectClean(env)
		end
	end)

	it("a builtin class is redefined only on explicit request", function()
		local env = environment()
		local frameSpec: Environment.ClassSpec = { super = "GuiObject", properties = { Extra = 1 } }
		expectThrow('class "Frame" is already defined', pcall(env.defineClass, "Frame", frameSpec, nil))
		env.defineClass("Frame", { super = "GuiObject", properties = { Extra = 1 } }, { replace = true })
		local frame = env.createInstance "Frame"
		assert(frame.Extra == 1 and frame.Visible == true)
		env.defineClass("Fresh", { super = "Instance" }, { replace = true })
		expect(env.createInstance("Fresh").ClassName):toEqual "Fresh"
	end)

	it("a declared method needs a simulation or a configured fake and never invents a result", function()
		local env = environment()
		local widget = env.createInstance "Widget"
		expect(invoke(widget.Double, widget, 4)):toEqual(8)
		local ping = widget.Ping
		expect(type(ping)):toBe "function"
		expectThrow(
			"unsupported_method: Widget.Ping is declared but has no simulation or configured fake",
			pcall(invoke, ping, widget)
		)
		local restore = env.fakeOn(widget, "Ping", const "local pong")
		expect(invoke(ping, widget)):toEqual "local pong"
		restore()
		expectThrow("unsupported_method: Widget.Ping", pcall(invoke, ping, widget))
		env.fake("Widget.Ping", const "pong")
		assert(invoke(ping, widget) == "pong" and invoke(widget.Ping, widget) == "pong")
		local configured = Roblox.testEnvironment {
			classes = { Widget = { super = "Instance", methods = { Ping = true } } },
			fakes = { ["Widget.Ping"] = const(7) },
		}
		local configuredWidget = configured.createInstance "Widget"
		expect(invoke(configuredWidget.Ping, configuredWidget)):toEqual(7)
	end)

	it("opt-in defaults preserve false and allocate fresh property values per instance", function()
		local env = Roblox.testEnvironment {
			classes = { Record = { super = "Instance", properties = { Data = {} } } },
			defaultProperty = function(_className: string, property: string, fallback: unknown): unknown
				return if property == "Visible" then false elseif property == "Data" then {} else fallback
			end,
		}
		expect(env.createInstance("Frame").Visible):toEqual(false)
		local first, second = env.createInstance "Record", env.createInstance "Record"
		record(first.Data).Key = "first"
		assert(record(second.Data).Key == nil and first.Name == "Record")
	end)

	it("opt-in validation rejects writes before mutation and distinguishes engine-side poke", function()
		local env = Roblox.testEnvironment {
			classes = { Record = { super = "Instance", properties = { Count = 0, Label = "" } } },
			validateProperty = function(
				_className: string,
				property: string,
				value: unknown,
				operation: "set" | "poke"
			)
				if property == "Count" and type(value) ~= "number" then
					error "Count requires a number"
				elseif property == "Label" then
					if type(value) ~= "string" then
						error "Label requires a string"
					elseif operation == "set" then
						error "Label is read-only"
					end
				end
			end,
		}
		local item, changed = env.createInstance "Record", 0
		item.Changed:Connect(function()
			changed += 1
		end)
		expectThrow("Count requires a number", pcall(writeMember, item, "Count", "wrong"))
		expectThrow("Label is read-only", pcall(writeMember, item, "Label", "wrong"))
		assert(item.Count == 0 and item.Label == "" and changed == 0)
		env.poke(item, "Label", "engine")
		expectThrow("Label requires a string", pcall(env.poke, item, "Label", false))
		assert(item.Label == "engine" and changed == 1)
	end)

	it("Parent validation preserves ancestry safety and rejects a move before its events", function()
		local forbidden: Environment.Instance? = nil
		local env = Roblox.testEnvironment {
			validateProperty = function(
				_className: string,
				property: string,
				value: unknown,
				_operation: "set" | "poke"
			)
				if property == "Parent" and value == forbidden then
					error "destination refused"
				end
			end,
		}
		local previous = env.createInstance "Folder"
		forbidden = env.createInstance "Folder"
		local branch, events = env.createInstance("Folder", { Parent = previous }), 0
		local function bump()
			events += 1
		end
		previous.DescendantRemoving:Connect(bump)
		branch.AncestryChanged:Connect(bump)
		expectThrow("destination refused", pcall(writeMember, branch, "Parent", forbidden))
		expectThrow("own ancestor", pcall(writeMember, branch, "Parent", branch))
		assert(branch.Parent == previous and events == 0)
	end)

	it("explicit fixture methods supply measurement, focus and style behavior", function()
		local env = environment()
		env.defineClass("TextService", { super = "Instance", methods = { GetTextSize = true } })
		env.fake(
			"TextService.GetTextSize",
			function(_self: Environment.Instance, text: string, size: number): Datatypes.Vector2Value
				return Roblox.datatypes.Vector2.new(#text * size, size)
			end
		)
		env.defineClass("FixtureControl", {
			super = "Widget",
			properties = { CanFocus = true, HasFocus = false, Style = "plain" },
			methods = {
				CaptureFocus = function(self: Environment.Instance)
					if not self.CanFocus then
						error "focus is disabled"
					end
					self.HasFocus = true
				end,
				ApplyStyle = function(self: Environment.Instance, style: string)
					self.Style = style
				end,
			},
		})
		local service = env.createInstance "TextService"
		expect(invoke(service.GetTextSize, service, "abc", 2) == Roblox.datatypes.Vector2.new(6, 2)):toEqual(true)
		local control = env.createInstance("FixtureControl", { Label = "source", CanFocus = false })
		expectThrow("focus is disabled", pcall(invoke, control.CaptureFocus, control))
		control.CanFocus = true
		invoke(control.CaptureFocus, control)
		invoke(control.ApplyStyle, control, "accent")
		local copy = assert(control:Clone())
		assert(
			control.HasFocus == true
				and copy ~= control
				and copy.Parent == nil
				and copy.Label == "source"
				and copy.Style == "accent"
		)
		copy.Label = "copy"
		expect(control.Label):toEqual "source"
	end)

	it("signals fire LIFO, honor mid-fire disconnect, isolate errors, DisconnectAll and track counts", function()
		local env = environment()
		local sig, order: { string } = env.newSignal(), {}
		local second: Roblox.Connection
		sig:Connect(push(order, "first"))
		second = sig:Connect(push(order, "second"))
		sig:Connect(function()
			table.insert(order, "third")
			second:Disconnect()
		end)
		sig:Fire()
		expect(order):toEqual { "third", "first" }
		assert(not second.Connected and env.liveConnections() == 2)

		local reached, errSig = false, env.newSignal()
		errSig:Connect(function()
			error "handler broke"
		end)
		errSig:Connect(function()
			reached = true
		end)
		errSig:Fire()
		expect(reached):toEqual(true)
		expect(env.errors[1]):toContain "handler broke"

		local dSig, fired = env.newSignal(), 0
		local conn = dSig:Connect(function()
			fired += 1
		end)
		dSig:DisconnectAll()
		dSig:DisconnectAll()
		conn:Disconnect()
		dSig:Fire()
		assert(not conn.Connected and fired == 0)
		sig:DisconnectAll()
		errSig:DisconnectAll()
		expect(env.liveConnections()):toEqual(0)

		local widget = env.createInstance "Widget"
		local handle = env.signalOf(widget, "Pinged")
		expect(handle.connections()):toBe(0)
		local calls = 0
		local wConn = signal(widget.Pinged):Connect(function()
			calls += 1
		end)
		handle.fire()
		handle.fire()
		assert(calls == 2 and handle.connections() == 1 and handle.fires() == 2)
		wConn:Disconnect()
		expect(handle.connections()):toBe(0)
		expectThrow("not a valid member", pcall(env.signalOf, widget, "Missing"))
	end)

	it("reparenting reports child events and Destroy locks, disconnects and cascades", function()
		local env = environment()
		local parent, seen: { string } = env.createInstance("Folder", { Parent = env.root }), {}
		parent.ChildAdded:Connect(function(child: Environment.Instance)
			table.insert(seen, "added " .. tostring(child.Name))
		end)
		parent.ChildRemoved:Connect(function(child: Environment.Instance)
			table.insert(seen, "removed " .. tostring(child.Name))
		end)
		local child = env.createInstance("Widget", { Name = "w", Parent = parent })
		local grandchild = env.createInstance("Folder", { Name = "g", Parent = child })
		local destroyed = 0
		child.Destroying:Connect(function()
			destroyed += 1
		end)
		expect(env.liveObjects()).never:toEqual(0)
		child:Destroy()
		expect(seen):toEqual { "added w", "removed w" }
		assert(destroyed == 1 and not env.isAlive(child) and not env.isAlive(grandchild) and child.Parent == nil)
		expectThrow("locked", pcall(writeMember, child, "Parent", parent))
		child:Destroy()
		expect(#parent:GetChildren()):toEqual(0)
	end)

	it("subtree parenting notifies every gained ancestor after the final parent is visible", function()
		local env = environment()
		local destination = env.createInstance("Folder", { Parent = env.root })
		local branch = env.createInstance "Folder"
		local child = env.createInstance("Folder", { Parent = branch })
		local leaf = env.createInstance("Folder", { Parent = child })
		local added: { Environment.Instance }, rootAdded: { Environment.Instance } = {}, {}
		local ancestry: { { object: Environment.Instance, moved: Environment.Instance, parent: Environment.Instance? } } =
			{}
		destination.DescendantAdded:Connect(function(object: Environment.Instance)
			assert(branch.Parent == destination and object:IsDescendantOf(destination))
			table.insert(added, object)
		end)
		env.root.DescendantAdded:Connect(function(object: Environment.Instance)
			table.insert(rootAdded, object)
		end)
		for _, object in { branch, child, leaf } do
			object.AncestryChanged:Connect(function(moved: Environment.Instance, parent: Environment.Instance?)
				assert(branch.Parent == parent)
				table.insert(ancestry, { object = object, moved = moved, parent = parent })
			end)
		end
		branch.Parent = destination
		assert(#added == 3 and #rootAdded == 3 and #ancestry == 3)
		for _, object in { branch, child, leaf } do
			assert(table.find(added, object) ~= nil and table.find(rootAdded, object) ~= nil)
		end
		for _, entry in ancestry do
			assert(entry.moved == branch and entry.parent == destination)
		end
		branch.Parent = destination
		assert(#ancestry == 3 and #env.errors == 0)
	end)

	it("reparenting removes the subtree before mutation and notifies only lost or gained ancestors", function()
		local env = environment()
		local common = env.createInstance("Folder", { Parent = env.root })
		local previous = env.createInstance("Folder", { Parent = common })
		local destination = env.createInstance("Folder", { Parent = common })
		local branch = env.createInstance("Folder", { Parent = previous })
		local child = env.createInstance("Folder", { Parent = branch })
		local removals: { Environment.Instance }, additions: { Environment.Instance }, events: { string }, shared =
			{}, {}, {}, 0
		previous.DescendantRemoving:Connect(function(object: Environment.Instance)
			assert(branch.Parent == previous and child.Parent == branch and object:IsDescendantOf(previous))
			table.insert(removals, object)
			table.insert(events, "removing")
			expectThrow("locked", pcall(writeMember, object, "Parent", env.root))
		end)
		previous.ChildRemoved:Connect(function(object: Environment.Instance)
			assert(
				object == branch
					and object.Parent == destination
					and previous:FindFirstChild(tostring(branch.Name)) == nil
			)
			table.insert(events, "removed")
		end)
		destination.ChildAdded:Connect(function(object: Environment.Instance)
			assert(object == branch and object.Parent == destination)
		end)
		destination.DescendantAdded:Connect(function(object: Environment.Instance)
			table.insert(additions, object)
		end)
		local function bumpShared()
			shared += 1
		end
		for _, ancestor in { common, env.root } do
			ancestor.DescendantRemoving:Connect(bumpShared)
			ancestor.DescendantAdded:Connect(bumpShared)
		end
		branch.Parent = destination
		assert(
			removals[1] == branch
				and removals[2] == child
				and #removals == 2
				and #additions == 2
				and shared == 0
				and #env.errors == 0
		)
		expect(events):toEqual { "removing", "removing", "removed" }
	end)

	it("a removal handler cannot redirect the move and unparenting preserves descendants", function()
		local env = environment()
		local previous, destination = env.createInstance "Folder", env.createInstance "Folder"
		local branch, reached = env.createInstance("Folder", { Parent = previous }), 0
		previous.DescendantRemoving:Connect(function(object: Environment.Instance)
			object.Parent = env.root
		end)
		previous.DescendantRemoving:Connect(function(object: Environment.Instance)
			assert(object == branch and object.Parent == previous)
			reached += 1
		end)
		branch.Parent = destination
		assert(branch.Parent == destination and reached == 1 and #env.errors == 1)
		expect(env.errors[1]):toContain "locked"

		local uEnv = environment()
		local uBranch = uEnv.createInstance("Folder", { Parent = uEnv.root })
		local uChild, count = uEnv.createInstance("Folder", { Parent = uBranch }), 0
		uChild.AncestryChanged:Connect(function(moved: Environment.Instance, parent: Environment.Instance?)
			assert(moved == uBranch and parent == nil and uBranch.Parent == nil and uChild.Parent == uBranch)
			count += 1
		end)
		uBranch.Parent = nil
		uBranch.Parent = nil
		assert(count == 1 and uEnv.isAlive(uChild) and #uEnv.errors == 0)
	end)

	it("destroy and ClearAllChildren remove subtrees cleanly and track live objects and connections", function()
		local env = environment()
		local branch = env.createInstance("Folder", { Parent = env.root })
		local child = env.createInstance("Folder", { Parent = branch })
		local leaf = env.createInstance("Folder", { Parent = child })
		local removed: { Environment.Instance }, destroying = {}, 0
		local connection = branch.Destroying:Connect(function()
			assert(branch.Parent == env.root)
			destroying += 1
			branch:Destroy()
		end)
		local childConnection = child.AncestryChanged:Connect(noop)
		local rootConnection = env.root.DescendantRemoving:Connect(function(object: Environment.Instance)
			assert(branch.Parent == env.root and object:IsDescendantOf(env.root))
			table.insert(removed, object)
		end)
		local removedConnection = env.root.ChildRemoved:Connect(function(object: Environment.Instance)
			assert(object == branch and object.Parent == nil and #removed == 3)
		end)
		branch:Destroy()
		branch:Destroy()
		assert(
			#removed == 3
				and removed[1] == branch
				and table.find(removed, child) ~= nil
				and table.find(removed, leaf) ~= nil
		)
		assert(
			destroying == 1
				and not connection.Connected
				and not childConnection.Connected
				and env.liveObjects() == 0
				and env.liveConnections() == 2
		)
		connection:Disconnect()
		childConnection:Disconnect()
		rootConnection:Disconnect()
		removedConnection:Disconnect()
		assert(env.liveConnections() == 0 and #env.errors == 0)

		local parent = env.createInstance "Folder"
		local first = env.createInstance("Folder", { Parent = parent })
		local cLeaf = env.createInstance("Folder", { Parent = first })
		local second = env.createInstance("Folder", { Parent = parent })
		local cleared: { Environment.Instance } = {}
		local cConn = cLeaf.Destroying:Connect(noop)
		parent.DescendantRemoving:Connect(function(object: Environment.Instance)
			assert(object:IsDescendantOf(parent))
			table.insert(cleared, object)
		end)
		parent:ClearAllChildren()
		parent:ClearAllChildren()
		assert(#cleared == 3 and assert(table.find(cleared, first)) < assert(table.find(cleared, cLeaf)))
		assert(not env.isAlive(first) and not env.isAlive(second) and not env.isAlive(cLeaf) and not cConn.Connected)
		assert(
			env.liveObjects() == 1 and env.liveConnections() == 1 and #parent:GetChildren() == 0 and #env.errors == 0
		)
		parent:Destroy()

		local before = env.liveObjects()
		local widget = env.createInstance("Widget", { Parent = env.root })
		signal(widget.Pinged):Connect(noop)
		widget:GetPropertyChangedSignal("Label"):Connect(noop)
		assert(env.liveObjects() == before + 1 and env.liveConnections() == 2)
		widget:Destroy()
		assert(env.liveObjects() == before and env.liveConnections() == 0)
	end)

	it("property changes and engine-side poke fire only on change", function()
		local env = environment()
		local widget, fired: { string } = env.createInstance "Widget", {}
		widget:GetPropertyChangedSignal("Count"):Connect(push(fired, "count"))
		widget.Changed:Connect(function(property: string)
			table.insert(fired, property)
		end)
		widget.Count = 1
		widget.Count = 1
		widget.Count = 2
		expect(fired):toEqual { "Count", "count", "Count", "count" }

		local frame, poked = env.createInstance "Frame", 0
		frame:GetPropertyChangedSignal("Visible"):Connect(function()
			poked += 1
		end)
		env.poke(frame, "Visible", false)
		env.poke(frame, "Visible", false)
		env.poke(frame, "Visible", true)
		expect(poked):toEqual(2)
	end)

	it("attributes validate names, limits and supported value types", function()
		local env = Roblox.testEnvironment { limits = { attributeNameLength = 8, attributeStringLength = 50 } }
		local folder = env.createInstance "Folder"
		folder:SetAttribute("Short", "ok")
		expect(folder:GetAttribute "Short"):toEqual "ok"
		local invalidAttrs: { { name: string, value: unknown, needle: string } } = {
			{ name = "ThisNameIsTooLong", value = 1, needle = "longer than 8 characters" },
			{ name = "Long", value = string.rep("x", 51), needle = "longer than 50 characters" },
			{ name = "Bad", value = {}, needle = "cannot hold a table" },
			{ name = "bad name", value = 1, needle = "alphanumeric" },
		}
		for _, case in invalidAttrs do
			expectThrow(case.needle, pcall(folder.SetAttribute, folder, case.name, case.value))
		end
		local changes: { string } = {}
		folder:GetAttributeChangedSignal("Short"):Connect(function()
			table.insert(changes, tostring(folder:GetAttribute "Short"))
		end)
		folder:SetAttribute("Short", "two")
		folder:SetAttribute("Short", "two")
		expect(changes):toEqual { "two" }

		local tEnv = Roblox.testEnvironment()
		local target = tEnv.createInstance "Folder"
		local valid: { [string]: unknown } = {
			Position = Datatypes.Vector3.new(1, 2, 3),
			Range = Datatypes.NumberRange.new(1, 2),
			Frame = Datatypes.CFrame.new(0, 1, 2),
			Size = Datatypes.UDim2.new(0, 1, 0, 2),
			Info = Datatypes.TweenInfo.new(1),
			Item = Datatypes.Enum.Material.Plastic,
			Other = tEnv.createInstance "Folder",
		}
		for name, value in valid do
			target:SetAttribute(name, value)
		end
		target:SetAttribute("Cleared", nil)
		assert(
			target:GetAttribute "Position" == Datatypes.Vector3.new(1, 2, 3)
				and Datatypes.typeName(target:GetAttribute "Info") == "TweenInfo"
				and Datatypes.typeName(target:GetAttribute "Range") == "NumberRange"
		)
		local badTypes: { { value: unknown, needle: string } } = {
			{ value = {}, needle = "cannot hold a table" },
			{ value = noop, needle = "cannot hold a function" },
			{ value = buffer.create(1), needle = "cannot hold a buffer" },
		}
		for _, bad in badTypes do
			expectThrow(bad.needle, pcall(target.SetAttribute, target, "Bad", bad.value))
		end
		expect(target:GetAttribute "Bad"):toBe(nil)
	end)

	it("create hooks, virtual time, defer depth, heartbeat and fault injection work deterministically", function()
		local env, seen: { string } = environment(), {}
		local connection = env.onCreate(function(object)
			table.insert(seen, object.ClassName)
		end)
		local widget = env.createInstance("Widget", { env.createInstance "Folder" })
		widget:Clone()
		connection:Disconnect()
		env.createInstance "Folder"
		expect(seen):toEqual { "Folder", "Widget", "Widget", "Folder" }

		local tEnv = environment()
		local order: { string }, deltas: { number } = {}, {}
		tEnv.heartbeat:Connect(function(delta: number)
			table.insert(deltas, delta)
		end)
		tEnv.task.delay(2, push(order, "delay2"))
		tEnv.task.delay(1, push(order, "delay1"))
		tEnv.task.defer(push(order, "defer"))
		tEnv.task.spawn(function()
			table.insert(order, "spawn")
			tEnv.task.wait(1.5)
			table.insert(order, "waited")
		end)
		table.insert(order, "sync")
		tEnv.step(0)
		tEnv.step(1)
		tEnv.step(1)
		expect(order):toEqual { "spawn", "sync", "defer", "delay1", "waited", "delay2" }
		expect(deltas):toEqual { 0, 1, 1 }
		expect(tEnv.now()):toEqual(2)

		local ran = false
		local pending = tEnv.task.delay(1, function()
			ran = true
		end)
		tEnv.task.cancel(pending)
		tEnv.step(2)
		expect(ran):toEqual(false)
		tEnv.task.defer(function()
			error "deferred broke"
		end)
		tEnv.step(0)
		expect(#tEnv.scheduler.failures):toEqual(1)
		expect(tEnv.scheduler.failures[1]):toContain "deferred broke"

		local dEnv, reached = environment(), 0
		local function chain(level: number)
			reached = level
			dEnv.task.defer(chain, level + 1)
		end
		dEnv.task.defer(chain, 1)
		dEnv.step(0)
		assert(reached == 80 and #dEnv.scheduler.failures == 1)
		expect(dEnv.scheduler.failures[1]):toContain "Maximum re-entrancy depth (80) exceeded calling task.defer"
		local later = false
		dEnv.task.defer(function()
			later = true
		end)
		dEnv.step(0)
		expect(later):toEqual(true)

		local fEnv = environment()
		fEnv.failNext "setParent"
		expectThrow("injected failure in setParent", pcall(fEnv.createInstance, "Folder", { Parent = fEnv.root }))
		expect(fEnv.createInstance("Folder", { Parent = fEnv.root }).Parent):toEqual(fEnv.root)
		fEnv.failNext("create", 2)
		fEnv.clearFailures()
		fEnv.createInstance "Folder"
	end)

	it("finds, names, relates and snapshots instances with children in array part", function()
		local env = environment()
		local a = env.createInstance("Folder", { Name = "a", Parent = env.root })
		local b = env.createInstance("Part", { Name = "b", Parent = a })
		assert(
			a:FindFirstChild "b" == b
				and env.root:FindFirstChild("b", true) == b
				and b:GetFullName() == "a.b"
				and b:IsDescendantOf(env.root)
		)
		assert(
			b:FindFirstAncestor "a" == a
				and a:FindFirstChildWhichIsA "BasePart" == b
				and a:FindFirstChildOfClass "BasePart" == nil
				and #env.root:GetDescendants() == 2
		)
		expectThrow("own ancestor", pcall(writeMember, a, "Parent", b))

		local p1, p2 =
			env.createInstance("Part", { Name = "a", Anchored = true }), env.createInstance("Part", { Name = "b" })
		local model = env.createInstance("Model", { Name = "m", p1, p2, Parent = env.root })
		model:SetAttribute("Tag", "x")
		local view = env.snapshot(model)
		assert(
			#model:GetChildren() == 2
				and p1.Parent == model
				and model.Parent == env.root
				and Roblox.isInstance(model)
				and not Roblox.isInstance {}
		)
		assert(
			view.className == "Model" and view.children[1].name == "a" and view.children[1].properties.Anchored == true
		)
		expect(view.attributes):toEqual { Tag = "x" }
	end)

	it("datatypes compare by value and report their type name and CFrame components", function()
		local types = Roblox.datatypes
		local frame = types.CFrame.new(1, 2, 3) * types.CFrame.Angles(0, math.pi / 2, 0)
		local size = types.UDim2.new(0.5, 3, 1, 4)
		local _, _, _, turnedRotation = types.readCFrame(types.CFrame.new(1, 2, 3, 0, 0, 1, 0, 1, 0, -1, 0, 0))
		local x, y, z, rotation = types.readCFrame(frame)
		assert(
			types.Vector2.new(1, 2) == types.Vector2.new(1, 2)
				and types.Vector3.new(1, 2, 3) ~= types.Vector3.new(1, 2, 4)
		)
		assert(
			types.Color3.new(0.5, 0, 1) == types.Color3.new(0.5, 0, 1) and types.UDim.new(1, 2) == types.UDim.new(1, 2)
		)
		assert(
			types.UDim2.fromOffset(3, 4) == types.UDim2.new(0, 3, 0, 4)
				and types.UDim2.fromScale(1, 1) ~= types.UDim2.fromOffset(1, 1)
		)
		assert(
			frame == types.CFrame.new(1, 2, 3) * types.CFrame.Angles(0, math.pi / 2, 0)
				and types.typeName(types.UDim2.new()) == "UDim2"
		)
		assert(size.X == types.UDim.new(0.5, 3) and size.Width == size.X and size.Height == size.Y)
		assert(types.UDim2.new(types.UDim.new(0.5, 3), types.UDim.new(1, 4)) == size)
		assert(size.Y.Offset == 4)
		assert(turnedRotation[3] == 1 and turnedRotation[7] == -1)
		assert(
			types.typeName(frame) == "CFrame"
				and types.typeName(5) == nil
				and x == 1
				and y == 2
				and z == 3
				and #rotation == 9
		)
		assert(select("#", frame:GetComponents()) == 12 and Roblox.typeName(types.Vector3.new()) == "Vector3")
	end)

	it("builtin gui classes, Animator tracks and plain function literal methods work", function()
		local env = Roblox.testEnvironment {
			classes = {
				Gadget = {
					super = "Instance",
					methods = {
						Twice = function(_self: Environment.Instance, value: number): number
							return value * 2
						end,
						Missing = true,
					},
				},
			},
		}
		local frame = env.createInstance "Frame"
		frame.Size = Roblox.datatypes.UDim2.fromOffset(10, 20)
		frame.BackgroundColor3 = Roblox.datatypes.Color3.new(1, 0, 0)
		expect(frame.Position == Roblox.datatypes.UDim2.new()):toEqual(true)
		for _, name in { "UIListLayout", "ScrollingFrame", "TextBox", "CanvasGroup" } do
			expect(env.createInstance(name).ClassName):toEqual(name)
		end
		expect(env.createInstance("ScrollingFrame").CanvasPosition == Roblox.datatypes.Vector2.new()):toEqual(true)

		local animator = env.createInstance "Animator"
		local animation = env.createInstance("Animation", { AnimationId = "rbxassetid://1" })
		local track = Roblox.assertInstance(invoke(animator.LoadAnimation, animator, animation))
		local seen: { string } = {}
		signal(track.Stopped):Connect(push(seen, "stopped"))
		signal(track.Ended):Connect(push(seen, "ended"))
		invoke(track.Play, track)
		invoke(track.AdjustSpeed, track, 2)
		assert(track.IsPlaying == true and track.Speed == 2)
		invoke(track.Stop, track)
		invoke(track.Stop, track)
		expect(track.IsPlaying):toEqual(false)
		expect(seen):toEqual { "stopped", "ended" }

		local gadget = env.createInstance "Gadget"
		expect(invoke(gadget.Twice, gadget, 4)):toEqual(8)
	end)
end)

it("descendant registration order survives moves within an ancestor and advances after reentry", function()
	local env = Environment.create()
	local root = env.createInstance "Folder"
	local first = env.createInstance("Folder", { Parent = root })
	local second = env.createInstance("Folder", { Parent = root })
	local child = env.createInstance("Folder", { Parent = first })
	local peer = env.createInstance("Folder", { Parent = second })
	local registered = assert(env.descendantOrderOf(root, child))
	assert(registered < assert(env.descendantOrderOf(root, peer)))
	child.Parent = second
	assert(env.descendantOrderOf(root, child) == registered and env.descendantOrderOf(first, child) == nil)
	assert(assert(env.descendantOrderOf(second, child)) > assert(env.descendantOrderOf(second, peer)))
	env.failNext "setParent"
	expect(function()
		child.Parent = first
	end):toThrow()
	assert(env.descendantOrderOf(root, child) == registered)
	second.Parent = nil
	expect(env.descendantOrderOf(root, child)):toBe(nil)
	second.Parent = root
	assert(assert(env.descendantOrderOf(root, child)) > registered)
	child:Destroy()
	expect(env.descendantOrderOf(root, child)):toBe(nil)
	root:Destroy()
end)

return nil
