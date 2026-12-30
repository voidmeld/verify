--!strict
local D = require "./datatypes"
local Float = require "./datatypes/float"

export type Half = { X: number, Y: number, Z: number }
export type Solid = { number }

local f32 = Float.f32

local function dot(a1: number, b1: number, a2: number, b2: number, a3: number, b3: number): number
	return f32(f32(f32(a1 * b1) + f32(a2 * b2)) + f32(a3 * b3))
end
local function create(frame: D.CFrameValue): Solid
	return { frame:GetComponents() }
end
local function turnToWorld(s: Solid, x: number, y: number, z: number): (number, number, number)
	return dot(s[4], x, s[5], y, s[6], z), dot(s[7], x, s[8], y, s[9], z), dot(s[10], x, s[11], y, s[12], z)
end
local function turnToLocal(s: Solid, x: number, y: number, z: number): (number, number, number)
	return dot(s[4], x, s[7], y, s[10], z), dot(s[5], x, s[8], y, s[11], z), dot(s[6], x, s[9], y, s[12], z)
end
local function toWorld(s: Solid, x: number, y: number, z: number): (number, number, number)
	local dx, dy, dz = turnToWorld(s, x, y, z)
	return f32(s[1] + dx), f32(s[2] + dy), f32(s[3] + dz)
end
local function toLocal(s: Solid, x: number, y: number, z: number): (number, number, number)
	return turnToLocal(s, f32(x - s[1]), f32(y - s[2]), f32(z - s[3]))
end
local function closest(s: Solid, h: Half, x: number, y: number, z: number): (number, number, number)
	local px, py, pz = toLocal(s, x, y, z)
	return toWorld(s, math.clamp(px, -h.X, h.X), math.clamp(py, -h.Y, h.Y), math.clamp(pz, -h.Z, h.Z))
end
local function distance(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local x, y, z = f32(ax - bx), f32(ay - by), f32(az - bz)
	return f32(math.sqrt(x * x + y * y + z * z))
end

return {
	create = create,
	turnToWorld = turnToWorld,
	turnToLocal = turnToLocal,
	toWorld = toWorld,
	toLocal = toLocal,
	closest = closest,
	distance = distance,
}
