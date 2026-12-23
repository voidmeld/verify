--!strict
local Shape = require "../core/shape"
local Environment = require "./environment-types"
local Datatypes = require "./datatypes"

export type Request = { kind: string, key: string, id: number?, version: number? }
export type Node = { [string]: unknown }
export type Row = { request: Request, ok: boolean, facts: { Node }?, refusal: string? }
export type Capture = {
	schemaVersion: number,
	engineVersion: string,
	placeId: number,
	placeVersion: number,
	gameId: number,
	rows: { Row },
}

local vectors: { [string]: string } = { size = "Size", meshSize = "MeshSize", scale = "Scale", offset = "Offset" }
local frames: { [string]: string | boolean } = {
	cframe = "CFrame",
	pivot = "WorldPivot",
	pivotOffset = "PivotOffset",
	box = false,
	c0 = "C0",
	c1 = "C1",
	transform = "Transform",
}
local references: { [string]: string } = {
	primaryPart = "PrimaryPart",
	part0 = "Part0",
	part1 = "Part1",
	attachment0 = "Attachment0",
	attachment1 = "Attachment1",
}
local scalars: { [string]: string } = {
	canCollide = "CanCollide",
	canQuery = "CanQuery",
	materialVariant = "MaterialVariant",
	meshId = "MeshId",
	hasSkinnedMesh = "HasSkinnedMesh",
	textureId = "TextureID",
	colorMap = "ColorMap",
	normalMap = "NormalMap",
	metalnessMap = "MetalnessMap",
	roughnessMap = "RoughnessMap",
	loop = "Loop",
	time = "Time",
	weight = "Weight",
}
local scalarTypes: { [string]: string } = {
	time = "number",
	weight = "number",
	canCollide = "boolean",
	canQuery = "boolean",
	loop = "boolean",
	hasSkinnedMesh = "boolean",
}
local maps: { [string]: string } = {
	colorMap = "ColorMapContent",
	normalMap = "NormalMapContent",
	metalnessMap = "MetalnessMapContent",
	roughnessMap = "RoughnessMapContent",
}
local enums: { [string]: { string } } = {
	material = { "Material", "Material" },
	collisionFidelity = { "CollisionFidelity", "CollisionFidelity" },
	alphaMode = { "AlphaMode", "AlphaMode" },
	priority = { "Priority", "AnimationPriority" },
	easingStyle = { "EasingStyle", "PoseEasingStyle" },
	easingDirection = { "EasingDirection", "PoseEasingDirection" },
}
local required: { [string]: { string } } = {
	Model = { "pivot", "box", "size" },
	BasePart = { "cframe", "pivotOffset", "size", "canCollide", "canQuery", "material", "materialVariant" },
	MeshPart = { "meshId", "textureId", "meshSize", "collisionFidelity" },
	SurfaceAppearance = { "colorMap", "normalMap", "metalnessMap", "roughnessMap", "alphaMode" },
	SpecialMesh = { "meshId", "textureId", "scale", "offset" },
	Attachment = { "cframe" },
	Bone = { "transform" },
	Motor6D = { "c0", "c1", "transform" },
	AnimationConstraint = { "transform" },
	KeyframeSequence = { "loop", "priority" },
	Keyframe = { "time" },
	Pose = { "cframe", "weight", "easingStyle", "easingDirection" },
}
local ROOT_CLASS: { [string]: string } = { model = "Model", mesh = "MeshPart", animation = "KeyframeSequence" }
local CHILD_METHODS =
	{ { "KeyframeSequence.GetKeyframes", "Keyframe" }, { "Keyframe.GetPoses", "Pose" }, { "Pose.GetSubPoses", "Pose" } }

local function reqFields(node: Node, fields: { string })
	for _, f in fields do
		assert(node[f] ~= nil, "missing content field: " .. f)
	end
end
local function rec(v: unknown): { [string]: unknown }
	assert(type(v) == "table", "content facts require an object")
	for k in v do
		assert(type(k) == "string", "content facts require string fields")
	end
	return Shape.record(v, "content facts")
end
local function int(v: unknown, min: number): number
	assert(
		type(v) == "number" and v >= min and v <= 9007199254740991 and v % 1 == 0,
		"content facts require a safe integer"
	)
	return v
end
local function text(v: unknown): string
	assert(type(v) == "string" and v ~= "", "content facts require nonempty text")
	return v
end
local function arr(v: unknown): { unknown }
	assert(type(v) == "table", "content facts require an array")
	local out: { unknown }, n = {}, 0
	for k, it in v do
		out[int(k, 1)], n = it, n + 1
	end
	assert(n == #out, "content facts require a dense array")
	return out
end
local function nums(v: unknown, n: number): { number }
	local vals = arr(v)
	assert(#vals == n, "content facts have the wrong component count")
	local out: { number } = {}
	for _, c in vals do
		assert(type(c) == "number" and c * 0 == 0, "content facts require finite components")
		out[#out + 1] = c
	end
	return out
end
local function parseReq(entry: unknown, seen: { [string]: boolean }): Request
	local r = rec(entry)
	local k, key = text(r.kind), text(r.key)
	assert(ROOT_CLASS[k] ~= nil, "unknown content capture kind")
	assert(not seen[key], "duplicate content capture key")
	seen[key] = true
	local num = int(if k == "model" then r.version else r.id, 1)
	assert(if k == "model" then r.id == nil else r.version == nil, "content request has the wrong ID field")
	for f in r do
		assert(f == "kind" or f == "key" or f == "id" or f == "version", "unknown content request field")
	end
	return { kind = k, key = key, id = if k ~= "model" then num else nil, version = if k == "model" then num else nil }
end
local function requests(v: unknown): { Request }
	local rows = arr(v)
	assert(#rows > 0, "content capture requires requests")
	local seen: { [string]: boolean }, out: { Request } = {}, {}
	for _, e in rows do
		out[#out + 1] = parseReq(e, seen)
	end
	return out
end

local function validate(v: unknown): Capture
	local cap = rec(v)
	assert(cap.schemaVersion == 1, "unsupported content capture schema")
	local ver, pid, pver, gid, rows =
		text(cap.engineVersion), int(cap.placeId, 0), int(cap.placeVersion, 0), int(cap.gameId, 0), arr(cap.rows)
	assert(#rows > 0, "content capture requires requests")
	local seen: { [string]: boolean }, out: { Row } = {}, {}
	for _, e in rows do
		local r = rec(e)
		local req, facts: { Node }?, ref: string? = parseReq(r.request, seen), nil, nil
		assert(type(r.ok) == "boolean", "content capture requires a load result")
		if r.ok then
			assert(r.refusal == nil, "successful content capture has a refusal")
			local nodes = arr(r.facts)
			assert(#nodes > 0, "content capture has no root")
			assert(rec(nodes[1]).className == ROOT_CLASS[req.kind], "content capture has the wrong root class")
			facts = {}
			for i, node in nodes do
				local f = rec(node)
				facts[#facts + 1] = f
				local need = required[text(f.className)]
				if need then
					reqFields(f, need)
				end
				assert(type(f.name) == "string", "content node requires a name")
				if i == 1 then
					assert(f.parent == nil, "content root must be unparented")
				else
					assert(int(f.parent, 1) < i, "content parent must precede its child")
				end
				for k, it in f do
					if vectors[k] then
						nums(it, 3)
					elseif frames[k] ~= nil then
						nums(it, 12)
					elseif references[k] then
						assert(int(it, 1) <= #nodes, "content reference is out of range")
					elseif enums[k] then
						text(it)
					elseif scalars[k] then
						local exp = scalarTypes[k] or "string"
						assert(type(it) == exp, "invalid content field: " .. k)
						assert(
							exp ~= "number" or (type(it) == "number" and it * 0 == 0),
							"content facts require finite components"
						)
					else
						assert(k == "name" or k == "className" or k == "parent", "unknown content field: " .. k)
					end
				end
			end
		else
			assert(r.facts == nil, "refused content capture has facts")
			ref = text(r.refusal)
		end
		out[#out + 1] = { request = req, ok = r.ok, facts = facts, refusal = ref }
	end
	return { schemaVersion = 1, engineVersion = ver, placeId = pid, placeVersion = pver, gameId = gid, rows = out }
end

local function attach(env: Environment.Environment, value: unknown, library: Datatypes.Library?)
	local cap, types, idx: { [string]: Row | string } = validate(value), library or Datatypes, {}
	for _, r in cap.rows do
		local k = r.request.kind .. ":" .. tostring(r.request.version or r.request.id)
		idx[k] = if idx[k] ~= nil then "ambiguous" else r
	end
	local function load(kind: string, id: number): Environment.Instance
		local e = idx[kind .. ":" .. tostring(id)]
		assert(e ~= "ambiguous", "ambiguous content capture ID")
		assert(type(e) == "table", "unsupported_content: no captured " .. kind .. " ID " .. tostring(id))
		assert(e.ok, "content refused: " .. tostring(e.refusal))
		local nodes, objs: { Environment.Instance } = assert(e.facts), {}
		local ok, err = pcall(function()
			for i, n in nodes do
				local obj = env.createEngineInstance(text(n.className))
				objs[i] = obj
				for cls, fs in required do
					if obj:IsA(cls) then
						reqFields(n, fs)
					end
				end
				obj.Name = n.name
				for k, it in n do
					if k == "size" and obj:IsA "Model" then
						continue
					elseif vectors[k] then
						env.poke(obj, vectors[k], types.Vector3.new(table.unpack(nums(it, 3))))
					elseif frames[k] then
						env.poke(obj, text(frames[k]), types.CFrame.new(table.unpack(nums(it, 12))))
					elseif scalars[k] then
						if maps[k] then
							env.poke(
								obj,
								maps[k],
								if it == "" then types.Content.none else types.Content.fromUri(text(it))
							)
						else
							env.poke(
								obj,
								if k == "textureId" and n.className == "SpecialMesh" then "TextureId" else scalars[k],
								it
							)
						end
					elseif enums[k] then
						env.poke(obj, enums[k][1], types.Enum[enums[k][2]][text(it)])
					end
				end
				if obj:IsA "BaseScript" then
					env.poke(obj, "Disabled", true)
				end
			end
			for i, n in nodes do
				local obj = objs[i]
				for k, prop in references do
					if n[k] then
						env.poke(obj, prop, objs[int(n[k], 1)])
					end
				end
				if n.parent then
					obj.Parent = objs[int(n.parent, 1)]
				end
			end
		end)
		if not ok then
			for _, o in objs do
				if env.isAlive(o) then
					o:Destroy()
				end
			end
			error(err, 0)
		end
		return objs[1]
	end
	env.fake("InsertService.LoadAssetVersion", function(svc: Environment.Instance, id: number)
		local m = load("model", int(id, 1))
		local ok, err = pcall(function()
			m.Parent = svc
		end)
		if not ok then
			m:Destroy()
			error(err, 0)
		end
		return m
	end)
	env.fake(
		"AssetService.CreateMeshPartAsync",
		function(_: Environment.Instance, content: Datatypes.ContentValue, opts: unknown)
			assert(
				opts == nil or (type(opts) == "table" and next(opts) == nil),
				"unsupported_content: mesh options change captured geometry"
			)
			assert(type(content.Uri) == "string", "mesh capture requires URI content")
			return load("mesh", int(tonumber(string.match(content.Uri, "^rbxassetid://(%d+)$")), 1))
		end
	)
	env.fake("KeyframeSequenceProvider.GetKeyframeSequenceAsync", function(_: Environment.Instance, uri: string)
		return load("animation", int(tonumber(string.match(uri, "^rbxassetid://(%d+)$")), 1))
	end)
	for _, spec in CHILD_METHODS do
		env.fake(spec[1], function(obj: Environment.Instance)
			local out = {}
			for _, ch in obj:GetChildren() do
				if ch:IsA(spec[2]) then
					out[#out + 1] = ch
				end
			end
			return out
		end)
	end
end

return { requests = requests, validate = validate, attach = attach }
