--!strict
local T = require "./datatypes"
local F = require "./datatypes/cframe"
local V = require "./datatypes/vector"
local Seq = require "./datatypes/sequence"
local E = require "./datatypes/enum"
local Env = require "./environment-types"
local Hidden = require "./hidden-state"

type Inst = Env.Instance
type CF = T.CFrameValue
type Cached = { original: unknown, written: unknown }
type Write = { object: Inst, property: string, value: unknown, original: unknown }

local WEAK = { __mode = "ks" }
local fields: { [string]: { string } } = {
	BasePart = { "Size", "PivotOffset" },
	Attachment = { "CFrame" },
	JointInstance = { "C0", "C1" },
	DataModelMesh = { "Offset" },
	Sound = { "RollOffMinDistance", "RollOffMaxDistance" },
	ParticleEmitter = { "Size", "Speed", "Acceleration" },
	Beam = { "Width0", "Width1", "CurveSize0", "CurveSize1" },
	Trail = { "MinLength", "MaxLength" },
	Humanoid = { "HipHeight", "WalkSpeed", "JumpHeight" },
	RopeConstraint = { "Length", "Thickness" },
	AnimationConstraint = { "Transform" },
}
local function scaled(val: unknown, ratio: number): unknown
	if type(val) == "number" then
		return val * ratio
	end
	local kind = T.typeName(val)
	if kind == "Vector3" then
		return V.expect3(val, 1) * ratio
	elseif kind == "CFrame" then
		local f = F.expect(val, 1)
		return T.CFrame.new(f.Position * ratio) * f.Rotation
	elseif kind == "NumberRange" then
		local r = Seq.rangeValue(val)
		return T.NumberRange.new(r.Min * ratio, r.Max * ratio)
	elseif kind == "NumberSequence" then
		local pts: { T.NumberSequenceKeypointValue } = {}
		for _, pt in Seq.numberSequenceValue(val).Keypoints do
			pts[#pts + 1] = T.NumberSequenceKeypoint.new(pt.Time, pt.Value * ratio, pt.Envelope * ratio)
		end
		return T.NumberSequence.new(pts)
	end
	error("unsupported_model_scale_value: " .. tostring(kind))
end
local attachScales = Hidden.registry<<number>>("model scale", function(s: number): number
	return s
end)

local function attach(env: Env.Environment, pivot: (Inst) -> CF)
	local scales = attachScales(env)
	local originals: { [Inst]: { [Inst]: { [string]: Cached } } } = setmetatable({}, WEAK)
	env.fake("Model.GetScale", function(m: Inst): number
		return scales[m] or 1
	end)
	env.fake("Model.ScaleTo", function(model: Inst, scale: number)
		assert(type(scale) == "number" and scale > 0 and scale < math.huge, "ScaleTo requires a positive finite scale")
		local prev = scales[model] or 1
		if scale == prev then
			return
		end
		local ratio, origin = scale / prev, pivot(model)
		local mc: { [Inst]: { [string]: Cached } } = originals[model] or setmetatable({}, WEAK)
		originals[model] = mc
		local writes: { Write }, models = {}, { model }
		local function enq(obj: Inst, prop: string, val: unknown, orig: unknown?)
			writes[#writes + 1] = { object = obj, property = prop, value = val, original = orig }
		end
		local function resize(obj: Inst, prop: string, exp: number?)
			local val = env.propertyOf(obj, prop)
			if val == nil then
				return
			end
			local p, c = exp or 1, mc[obj]
			local entry = if c then c[prop] else nil
			local orig = if entry and entry.written == val then entry.original else scaled(val, prev ^ -p)
			enq(obj, prop, scaled(orig, scale ^ p), orig)
		end
		local function shift(f: CF): CF
			return T.CFrame.new(origin.Position + (f.Position - origin.Position) * ratio) * f.Rotation
		end
		for _, obj in model:GetDescendants() do
			if obj:IsA "Constraint" and not obj:IsA "RopeConstraint" and not obj:IsA "AnimationConstraint" then
				error("unsupported_model_scale_constraint: " .. obj.ClassName)
			end
			if obj:IsA "BasePart" then
				enq(obj, "CFrame", shift(F.expect(env.propertyOf(obj, "CFrame"), 1)))
			elseif obj:IsA "Model" then
				models[#models + 1] = obj
				enq(obj, "WorldPivot", shift(pivot(obj)))
			end
			for class, props in fields do
				if obj:IsA(class) then
					for _, prop in props do
						resize(obj, prop)
					end
				end
			end
			if obj:IsA "Humanoid" then
				resize(obj, "JumpPower", 0.5)
			elseif obj:IsA "AnimationConstraint" then
				resize(obj, "MaxForce", 3)
				resize(obj, "MaxTorque", 3)
			elseif obj:IsA "SpecialMesh" and E.itemValue(env.propertyOf(obj, "MeshType")).Name == "FileMesh" then
				resize(obj, "Scale")
			end
		end
		for _, w in writes do
			w.object[w.property] = w.value
			if w.original ~= nil then
				local c = mc[w.object] or {}
				mc[w.object], c[w.property] = c, { original = w.original, written = w.value }
			end
		end
		for _, obj in models do
			scales[obj] = (scales[obj] or 1) * ratio
			env.hiddenChanged(obj, "model scale")
		end
		model.WorldPivot = origin
	end)
	env.onClone(function(src: Inst, copy: Inst)
		scales[copy] = scales[src]
	end)
end

return { attach = attach }
