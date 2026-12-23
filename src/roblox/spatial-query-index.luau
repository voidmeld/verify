--!strict
local D = require "./datatypes"
local Environment = require "./environment-types"
local Geometry = require "./query-geometry"

type Inst = Environment.Instance
type Vec = D.Vector3Value
type Shape = Geometry.Shape
type Bounds = { number }
type Node = { bounds: Bounds, part: Inst?, order: number, parent: Node?, left: Node?, right: Node? }
type World = { root: Node?, leaves: { [Inst]: Node }, dirty: { [Inst]: boolean } }
export type Select = (Inst, Shape, Vec) -> { Inst }

local WEAK = { __mode = "ks" }
local INF_BOUNDS: Bounds = { -math.huge, -math.huge, -math.huge, math.huge, math.huge, math.huge }
local OBS_FILTER: Environment.ObserveFilter = { operations = { "setParent", "destroy" } }
local PARENT_KEYS, GEOM_KEYS = { "Parent" }, { "CFrame", "Position", "Size", "Shape" }

local function byOrder(a: Node, b: Node): boolean
	return a.order < b.order
end
local function bounds(s: Shape): Bounds
	local cf, h, r = s.frame, s.half, s.radius or 0
	local p, x, y, z = cf.Position, cf.RightVector, cf.UpVector, cf.ZVector
	local ex = math.max(math.abs(x.X) * h.X + math.abs(y.X) * h.Y + math.abs(z.X) * h.Z, r)
	local ey = math.max(math.abs(x.Y) * h.X + math.abs(y.Y) * h.Y + math.abs(z.Y) * h.Z, r)
	local ez = math.max(math.abs(x.Z) * h.X + math.abs(y.Z) * h.Y + math.abs(z.Z) * h.Z, r)
	local px, py, pz =
		math.abs(p.X) * 1e-6 + (ex + 1) * 1e-3,
		math.abs(p.Y) * 1e-6 + (ey + 1) * 1e-3,
		math.abs(p.Z) * 1e-6 + (ez + 1) * 1e-3
	return { p.X - ex - px, p.Y - ey - py, p.Z - ez - pz, p.X + ex + px, p.Y + ey + py, p.Z + ez + pz }
end
local function union(a: Bounds, b: Bounds): Bounds
	return {
		math.min(a[1], b[1]),
		math.min(a[2], b[2]),
		math.min(a[3], b[3]),
		math.max(a[4], b[4]),
		math.max(a[5], b[5]),
		math.max(a[6], b[6]),
	}
end
local function build(nodes: { Node }): Node?
	if #nodes <= 1 then
		return nodes[1]
	end
	local enc, axis = nodes[1].bounds, 1
	for i = 2, #nodes do
		enc = union(enc, nodes[i].bounds)
	end
	for i = 2, 3 do
		axis = if enc[i + 3] - enc[i] > enc[axis + 3] - enc[axis] then i else axis
	end
	table.sort(nodes, function(a: Node, b: Node): boolean
		local ac, bc = a.bounds[axis] + a.bounds[axis + 3], b.bounds[axis] + b.bounds[axis + 3]
		ac, bc = if ac == ac then ac else 0, if bc == bc then bc else 0
		return if ac == bc then a.order < b.order else ac < bc
	end)
	local mid, first, last = math.floor(#nodes / 2), {}, {}
	for i, n in nodes do
		local dst = if i <= mid then first else last
		dst[#dst + 1] = n
	end
	local l, r = assert(build(first)), assert(build(last))
	local node: Node = { bounds = enc, order = 0, left = l, right = r }
	l.parent, r.parent = node, node
	return node
end
local function touches(t: Bounds, s: Bounds, dx: number, dy: number, dz: number): boolean
	local near, far = 0, 1
	local function slab(lo: number, hi: number, spd: number): boolean
		if spd == 0 then
			return lo <= 0 and hi >= 0
		end
		local a, b = lo / spd, hi / spd
		near, far = math.max(near, math.min(a, b)), math.min(far, math.max(a, b))
		return near <= far
	end
	return slab(t[1] - s[4], t[4] - s[1], dx)
		and slab(t[2] - s[5], t[5] - s[2], dy)
		and slab(t[3] - s[6], t[6] - s[3], dz)
end

local function attach(env: Environment.Environment, shape: (Inst) -> Shape, owningWorld: (Inst) -> Inst?): Select
	local worlds: { [Inst]: World }, moving: { [Inst]: { parent: Inst? } }, observing =
		setmetatable({}, WEAK), setmetatable({}, WEAK), false
	local function invalidate()
		table.clear(worlds)
	end
	local function partBounds(part: Inst): Bounds
		if not part:IsA "Terrain" then
			local ok, v = pcall(shape, part)
			if ok then
				return bounds(v)
			end
		end
		return INF_BOUNDS
	end
	return function(owner: Inst, source: Shape, dir: Vec): { Inst }
		if not observing then
			observing = true
			env.observe(function(ev: Environment.Event)
				local par = ev.object.Parent
				if not ev.injected and (if ev.operation == "destroy" then par ~= nil else ev.value ~= par) then
					moving[ev.object] = { parent = par }
				end
			end, OBS_FILTER)
			env.onMemberWrite(PARENT_KEYS, function(obj: Inst)
				moving[obj] = nil
				invalidate()
			end)
			env.onClone(invalidate)
			env.onMemberWrite(GEOM_KEYS, function(part: Inst)
				for _, w in worlds do
					if w.leaves[part] then
						w.dirty[part] = true
					end
				end
			end)
		end
		for obj, prev in moving do
			if obj.Parent ~= prev.parent then
				prev.parent = obj.Parent
				invalidate()
			end
		end
		local world = worlds[owner]
		if world == nil then
			local leaves: { [Inst]: Node }, nodes: { Node } = {}, {}
			for order, part in owner:GetDescendants() do
				if (part:IsA "BasePart" or part:IsA "Terrain") and owningWorld(part) == owner then
					local n: Node = { bounds = partBounds(part), part = part, order = order }
					leaves[part], nodes[#nodes + 1] = n, n
				end
			end
			world = { root = build(nodes), leaves = leaves, dirty = {} }
			worlds[owner] = world
		end
		for part in world.dirty do
			local leaf = world.leaves[part]
			leaf.bounds = partBounds(part)
			local n = leaf.parent
			while n do
				n.bounds = union(assert(n.left).bounds, assert(n.right).bounds)
				n = n.parent
			end
		end
		table.clear(world.dirty)
		local q, dx, dy, dz, found: { Node } = bounds(source), dir.X, dir.Y, dir.Z, {}
		local function visit(n: Node?)
			if n == nil or not touches(n.bounds, q, dx, dy, dz) then
				return
			elseif n.part then
				found[#found + 1] = n
			else
				visit(n.left)
				visit(n.right)
			end
		end
		visit(world.root)
		table.sort(found, byOrder)
		local parts: { Inst } = {}
		for _, n in found do
			parts[#parts + 1] = assert(n.part)
		end
		return parts
	end
end

return { attach = attach }
