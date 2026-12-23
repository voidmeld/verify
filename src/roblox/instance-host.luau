--!strict
local Shape = require "../core/shape"
local Operations = require "../core/operations"
local Environment = require "./environment"
local engineGlobals = require "./engine-globals/read"
local Native = require "./experience-host"

export type Node = Environment.Instance
export type Member = { id: string, key: string }
export type Write = { id: string, key: string, value: unknown }
export type Creation = { id: string, className: string, parent: string? }
export type Parent = { id: string, parent: string? }
export type View = { className: string, name: string, children: { string } }
export type Codec = { encode: (unknown) -> unknown, decode: (unknown) -> unknown }
export type Options = { actor: string, createInstance: (string) -> Node, borrowed: { [string]: Node }?, codec: Codec? }
export type Registry = { operations: Native.Registry, close: () -> (), get: (string) -> Node }
export type Host = { host: Operations.Host, registry: Registry }
export type Simulated = Host & { environment: Environment.Environment }

local function rec(v: unknown): { [string]: unknown }
	assert(type(v) == "table", "expected instance operation record")
	return Shape.record(v, "instance operation record")
end
local function str(v: unknown): string
	assert(type(v) == "string" and v ~= "", "expected nonempty string")
	return v
end
local function optStr(v: unknown): string?
	return if v == nil then nil else str(v)
end
local function nothing(v: unknown): nil
	assert(v == nil, "expected no result")
	return nil
end
local function member(v: unknown): Member
	local r = rec(v)
	return { id = str(r.id), key = str(r.key) }
end
local function write(v: unknown): Write
	local r = rec(v)
	return { id = str(r.id), key = str(r.key), value = Operations.snapshot(r.value) }
end
local function snap(v: unknown): unknown
	return Operations.snapshot(v)
end
local DEF_CODEC: Codec = { encode = snap, decode = snap }

local create: Operations.Operation<Creation, nil> = Operations.operation {
	kind = "action",
	name = "instance.create",
	output = nothing,
	input = function(v: unknown): Creation
		local r = rec(v)
		return { id = str(r.id), className = str(r.className), parent = optStr(r.parent) }
	end,
}
local parent: Operations.Operation<Parent, nil> = Operations.operation {
	kind = "action",
	name = "instance.parent",
	output = nothing,
	input = function(v: unknown): Parent
		local r = rec(v)
		return { id = str(r.id), parent = optStr(r.parent) }
	end,
}
local destroy: Operations.Operation<string, nil> =
	Operations.operation<<string, nil>> { kind = "action", name = "instance.destroy", input = str, output = nothing }
local setProperty: Operations.Operation<Write, nil> = Operations.operation<<Write, nil>> {
	kind = "action",
	name = "instance.setProperty",
	input = write,
	output = nothing,
}
local setAttribute: Operations.Operation<Write, nil> = Operations.operation<<Write, nil>> {
	kind = "action",
	name = "instance.setAttribute",
	input = write,
	output = nothing,
}
local inspect: Operations.Operation<string, View> = Operations.operation {
	kind = "query",
	name = "instance.inspect",
	input = str,
	output = function(v: unknown): View
		local r, kids: { string } = rec(v), {}
		assert(type(r.children) == "table", "expected child names")
		for i, ch in r.children do
			assert(i == #kids + 1, "expected dense child names")
			kids[#kids + 1] = str(ch)
		end
		return { className = str(r.className), name = str(r.name), children = kids }
	end,
}
local function property<T>(decode: (unknown) -> T): Operations.Operation<Member, T>
	local def: Operations.Operation<Member, T> =
		{ kind = "query", name = "instance.property", input = member, output = decode }
	return Operations.operation(def)
end
local function attribute<T>(decode: (unknown) -> T): Operations.Operation<Member, T>
	local def: Operations.Operation<Member, T> =
		{ kind = "query", name = "instance.attribute", input = member, output = decode }
	return Operations.operation(def)
end
local getProperty, getAttribute = property(snap), attribute(snap)

local function registry(opts: Options): Registry
	assert(opts.actor ~= "", "instance registry needs actor")
	local nodes: { [string]: Node } = table.clone(opts.borrowed or {})
	local borrowed: { { node: Node, parent: Node? } }, owned: { Node }, ownedIds: { [string]: boolean } = {}, {}, {}
	for _, n in nodes do
		borrowed[#borrowed + 1] = { node = n, parent = n.Parent }
	end
	local closed, codec: Codec = false, opts.codec or DEF_CODEC
	local function get(id: string): Node
		assert(not closed, "instance registry is closed")
		return assert(nodes[id], "unknown instance id: " .. id)
	end
	local function ep<I, O>(op: Operations.Operation<I, O>, body: (I) -> O): Operations.Endpoint
		return Operations.bind(op, function(inp: I, req: Operations.Request): O
			assert(not closed and req.actor == opts.actor, "wrong or closed instance actor")
			return body(inp)
		end)
	end
	local ops: Native.Registry = {
		actions = {
			[create.name] = ep(create, function(i: Creation): nil
				assert(nodes[i.id] == nil, "instance id already bound")
				local dest, n = if i.parent then get(i.parent) else nil, opts.createInstance(i.className)
				owned[#owned + 1], nodes[i.id], ownedIds[i.id], n.Name, n.Parent = n, n, true, i.id, dest
				return nil
			end),
			[parent.name] = ep(parent, function(i: Parent): nil
				get(i.id).Parent = if i.parent then get(i.parent) else nil
				return nil
			end),
			[destroy.name] = ep(destroy, function(id: string): nil
				assert(ownedIds[id], "cannot destroy a borrowed instance")
				local tgt = get(id)
				for _, item in borrowed do
					assert(not item.node:IsDescendantOf(tgt), "cannot destroy a borrowed descendant")
				end
				tgt:Destroy()
				nodes[id], ownedIds[id] = nil, nil
				return nil
			end),
			[setProperty.name] = ep(setProperty, function(i: Write): nil
				assert(i.key ~= "Parent", "use instance.parent for references")
				get(i.id)[i.key] = codec.decode(i.value)
				return nil
			end),
			[setAttribute.name] = ep(setAttribute, function(i: Write): nil
				get(i.id):SetAttribute(i.key, codec.decode(i.value))
				return nil
			end),
		},
		queries = {
			[getProperty.name] = ep(getProperty, function(i: Member): unknown
				assert(i.key ~= "Parent", "inspect hierarchy through instance operations")
				return codec.encode(get(i.id)[i.key])
			end),
			[getAttribute.name] = ep(getAttribute, function(i: Member): unknown
				return codec.encode(get(i.id):GetAttribute(i.key))
			end),
			[inspect.name] = ep(inspect, function(id: string): View
				local n, kids: { string } = get(id), {}
				for _, ch in n:GetChildren() do
					kids[#kids + 1] = str(ch.Name)
				end
				table.sort(kids)
				return { name = str(n.Name), className = n.ClassName, children = kids }
			end),
		},
	}
	return {
		operations = ops,
		get = get,
		close = function()
			if closed then
				return
			end
			closed = true
			local fails: { string } = {}
			for _, item in borrowed do
				for _, owner in owned do
					if item.node:IsDescendantOf(owner) then
						local ok, err = pcall(function()
							item.node.Parent = item.parent
						end)
						if not ok then
							fails[#fails + 1] = tostring(err)
						end
						break
					end
				end
			end
			for i = #owned, 1, -1 do
				local ok, err = pcall(function()
					for _, item in borrowed do
						assert(not item.node:IsDescendantOf(owned[i]), "borrowed instance could not be restored")
					end
					owned[i]:Destroy()
				end)
				if not ok then
					fails[#fails + 1] = tostring(err)
				end
			end
			table.clear(nodes)
			table.clear(owned)
			assert(#fails == 0, table.concat(fails, "; "))
		end,
	}
end

local function simulated(actor: string, environment: Environment.Environment?): Simulated
	local env = environment or Environment.create()
	local bound = registry {
		actor = actor,
		createInstance = function(cls: string): Node
			return env.createInstance(cls)
		end,
	}
	local caps: { string } = { "roblox-simulated" }
	for name in bound.operations.actions do
		caps[#caps + 1] = "action:" .. name
	end
	for name in bound.operations.queries do
		caps[#caps + 1] = "query:" .. name
	end
	local host: Operations.Host = {
		name = "roblox-simulated",
		capabilities = caps,
		environment = { runtime = "simulation" },
		now = env.now,
		sleep = env.step,
		close = bound.close,
		invoke = function(req): unknown
			assert(req.actor == actor, "unknown simulated actor")
			assert(env.now() < req.deadline, "operation deadline exceeded")
			local e = assert(
				(if req.kind == "action" then bound.operations.actions else bound.operations.queries)[req.name],
				"unknown instance operation"
			)
			return e.run(req.payload, req)
		end,
	}
	return { host = host, registry = bound, environment = env }
end

type NativeGlobals = { Instance: { new: (string) -> Node }, task: { wait: (number) -> number } }
local function native(actor: string, borrowed: { [string]: Node }?, codec: Codec?): Host
	local eng, g: NativeGlobals = Native.nativeEngine(), engineGlobals()
	local bound = registry { actor = actor, createInstance = g.Instance.new, borrowed = borrowed, codec = codec }
	local host = Native.create {
		engine = eng,
		actor = actor,
		actors = { [actor] = eng.context },
		registry = bound.operations,
		sleep = function(s)
			g.task.wait(s)
		end,
	}
	local close = host.close
	host.close = function()
		bound.close()
		if close then
			close()
		end
	end
	return { host = host, registry = bound }
end

return {
	create = create,
	parent = parent,
	destroy = destroy,
	setProperty = setProperty,
	setAttribute = setAttribute,
	inspect = inspect,
	property = property,
	attribute = attribute,
	registry = registry,
	simulated = simulated,
	native = native,
}
