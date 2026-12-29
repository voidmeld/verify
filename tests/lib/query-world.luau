--!strict

local F = require "./place-fixture"
local Lute = require "../../src/lute"
local D = require "../../src/roblox/datatypes"
local E = require "../../src/roblox/environment-types"

export type Probe = {
	source: E.Instance,
	frame: D.CFrameValue,
	size: D.Vector3Value,
	radius: number,
	direction: D.Vector3Value?,
}

local CASTS = { "Raycast", "Blockcast", "Spherecast", "Shapecast" }
local OVERLAPS = { "GetPartBoundsInBox", "GetPartBoundsInRadius", "GetPartsInPart" }
local METHODS = table.move(OVERLAPS, 1, #OVERLAPS, #CASTS + 1, table.clone(CASTS))

local function isCast(method: string): boolean
	return table.find(CASTS, method) ~= nil
end

local function arguments(method: string, probe: Probe, params: unknown): ...unknown
	if method == "Raycast" then
		return probe.frame.Position, probe.direction, params
	elseif method == "Blockcast" then
		return probe.frame, probe.size, probe.direction, params
	elseif method == "Spherecast" then
		return probe.frame.Position, probe.radius, probe.direction, params
	elseif method == "Shapecast" then
		return probe.source, probe.direction, params
	elseif method == "GetPartBoundsInBox" then
		return probe.frame, probe.size, params
	elseif method == "GetPartBoundsInRadius" then
		return probe.frame.Position, probe.radius, params
	end
	assert(method == "GetPartsInPart", method)
	return probe.source, params
end

local function open()
	local engine = Lute.fixture.bridge().placeEngine()
	local env, world = engine.environment, engine.service "Workspace"
	return {
		engine = engine,
		env = env,
		world = world,
		part = function(size: D.Vector3Value, frame: D.CFrameValue?, parent: E.Instance?): E.Instance
			local part = engine.newInstance "Part"
			part.Size, part.CFrame, part.Parent = size, frame or D.CFrame.identity, parent or world
			return part
		end,
		cast = function(method: string, ...: unknown): F.Hit?
			return F.cast(env, world, method)(world, ...)
		end,
		overlap = function(method: string, ...: unknown): { E.Instance }
			return F.overlap(env, world, method)(world, ...)
		end,
		registerGroups = function(): (string, string, boolean) -> ...unknown
			local physics = engine.service "PhysicsService"
			local register = env.method(physics, "RegisterCollisionGroup")
			local collide = env.method(physics, "CollisionGroupSetCollidable")
			register(physics, "Sensor")
			register(physics, "Hidden")
			collide(physics, "Sensor", "Hidden", false)
			return function(first: string, second: string, collidable: boolean): ...unknown
				return collide(physics, first, second, collidable)
			end
		end,
	}
end

return {
	CASTS = CASTS,
	OVERLAPS = OVERLAPS,
	METHODS = METHODS,
	isCast = isCast,
	arguments = arguments,
	open = open,
}
