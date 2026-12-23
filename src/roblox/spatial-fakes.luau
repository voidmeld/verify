--!strict
local D = require "./datatypes"
local F = require "./datatypes/cframe"
local V = require "./datatypes/vector"
local Env = require "./environment-types"
local ModelScale = require "./model-scale-fakes"

type Inst = Env.Instance
type CF = D.CFrameValue
type V3 = D.Vector3Value

local function attach(env: Env.Environment, hasPivot: (Inst) -> boolean)
	local function frame(obj: Inst, prop: string): CF
		local v = env.propertyOf(obj, prop)
		assert(D.typeName(v) == "CFrame", prop .. " must be a CFrame")
		return F.expect(v, 1)
	end
	local function bounds(model: Inst, basis: CF): (CF, V3)
		local min = D.Vector3.new(math.huge, math.huge, math.huge)
		local max, count = -min, 0
		local inv = basis:Inverse()
		for _, obj in model:GetDescendants() do
			if not obj:IsA "BasePart" then
				continue
			end
			count += 1
			local lf, h = inv * frame(obj, "CFrame"), V.expect3(env.propertyOf(obj, "Size"), 1) / 2
			for x = -1, 1, 2 do
				for y = -1, 1, 2 do
					for z = -1, 1, 2 do
						local c = lf * D.Vector3.new(x * h.X, y * h.Y, z * h.Z)
						min = min:Min(c)
						max = max:Max(c)
					end
				end
			end
		end
		if count == 0 then
			return basis, D.Vector3.zero
		end
		return basis * D.CFrame.new((min + max) / 2), max - min
	end
	local function pivot(obj: Inst): CF
		if obj:IsA "BasePart" then
			return frame(obj, "CFrame") * frame(obj, "PivotOffset")
		end
		local primary = env.propertyOf(obj, "PrimaryPart")
		if primary then
			return pivot(env.assertInstance(primary))
		elseif hasPivot(obj) then
			return frame(obj, "WorldPivot")
		end
		local basis, vol = D.CFrame.identity, -1
		for _, child in obj:GetDescendants() do
			if child:IsA "BasePart" then
				local sz = V.expect3(env.propertyOf(child, "Size"), 1)
				local v = sz.X * sz.Y * sz.Z
				if v > vol then
					basis, vol = frame(child, "CFrame").Rotation, v
				end
			end
		end
		return (bounds(obj, basis))
	end
	env.fake("PVInstance.GetPivot", pivot)
	env.fake("PVInstance.PivotTo", function(obj: Inst, target: CF)
		assert(D.typeName(target) == "CFrame", "PivotTo requires a CFrame")
		if obj:IsA "BasePart" then
			obj.CFrame = (target * frame(obj, "PivotOffset"):Inverse()):Orthonormalize()
			return
		end
		local delta = target * pivot(obj):Inverse()
		for _, child in obj:GetDescendants() do
			if child:IsA "BasePart" then
				child.CFrame = (delta * frame(child, "CFrame")):Orthonormalize()
			elseif child:IsA "Model" and hasPivot(child) then
				child.WorldPivot = (delta * frame(child, "WorldPivot")):Orthonormalize()
			end
		end
		obj.WorldPivot = target
	end)
	env.fake("Model.GetBoundingBox", function(obj: Inst): (CF, V3)
		return bounds(obj, pivot(obj).Rotation)
	end)
	env.fake("Model.GetExtentsSize", function(obj: Inst): V3
		local _, size = bounds(obj, pivot(obj).Rotation)
		return size
	end)
	local function lens(cam: Inst): (CF, number, number, number)
		local vp, fov = V.expect2(env.propertyOf(cam, "ViewportSize"), 1), env.propertyOf(cam, "FieldOfView")
		assert(vp.X > 0 and vp.Y > 0, "Camera.ViewportSize must be positive")
		assert(type(fov) == "number" and fov > 0 and fov < 180, "Camera.FieldOfView must be in (0, 180)")
		return frame(cam, "CFrame"), vp.X, vp.Y, math.tan(math.rad(fov) / 2)
	end
	local function inset(cam: Inst): (number, number)
		local root = cam:FindFirstAncestorWhichIsA "DataModel"
		local svc = root and root:FindFirstChildOfClass "GuiService"
		if svc == nil then
			return 0, 0
		end
		local ok, tl = pcall(function(): unknown
			return (env.method(svc, "GetGuiInset")(svc))
		end)
		if not ok then
			return 0, 0
		end
		local c = V.expect2(tl, 1)
		return c.X, c.Y
	end
	local function project(cam: Inst, pt: V3): (V3, boolean)
		assert(D.typeName(pt) == "Vector3", "WorldToViewportPoint requires a Vector3")
		local basis, w, h, tan = lens(cam)
		local rel = basis:PointToObjectSpace(pt)
		local depth = -rel.Z
		local x = (rel.X / (math.abs(depth) * tan * w / h) + 1) / 2 * w
		local y = (1 - rel.Y / (math.abs(depth) * tan)) / 2 * h
		return D.Vector3.new(x, y, depth), depth > 0 and x >= 0 and x <= w and y >= 0 and y <= h
	end
	local function cast(cam: Inst, x: number, y: number, depth: number?): unknown
		assert(type(x) == "number" and type(y) == "number", "a viewport point needs numeric x and y")
		local basis, w, h, tan = lens(cam)
		local reach = basis:VectorToWorldSpace(D.Vector3.new((2 * x / w - 1) * tan * w / h, (1 - 2 * y / h) * tan, -1))
		local dir = reach.Unit
		return D.Ray.new(basis.Position + reach * 0.1 + dir * (depth or 0), dir)
	end
	env.fake("Camera.WorldToViewportPoint", project)
	env.fake("Camera.WorldToScreenPoint", function(cam: Inst, pt: V3): (V3, boolean)
		local vp, vis = project(cam, pt)
		local l, t = inset(cam)
		return D.Vector3.new(vp.X - l, vp.Y - t, vp.Z), vis
	end)
	env.fake("Camera.ViewportPointToRay", cast)
	env.fake("Camera.ScreenPointToRay", function(cam: Inst, x: number, y: number, depth: number?): unknown
		local l, t = inset(cam)
		return cast(cam, x + l, y + t, depth)
	end)
	ModelScale.attach(env, pivot)
end

return { attach = attach }
