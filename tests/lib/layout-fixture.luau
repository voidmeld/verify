--!strict

local F = require "../lib/ui-fixture"

local Environment = require "../../src/roblox/environment"

local mk = F.mk

local O = F.O

local function box(env: Environment.Environment, parent: Environment.Instance?, w: number, h: number, extra: F.Obj?)
	return mk(env, "Frame", parent, F.merge({ Size = O(w, h) }, extra))
end

local function root(w: number, h: number, extra: F.Obj?)
	local env = F.layoutEnv()
	return env, box(env, nil, w, h, extra)
end

local function pad(
	env: Environment.Environment,
	parent: Environment.Instance,
	left: number,
	right: number,
	top: number,
	bottom: number
)
	mk(env, "UIPadding", parent, {
		PaddingLeft = F.U(0, left),
		PaddingRight = F.U(0, right),
		PaddingTop = F.U(0, top),
		PaddingBottom = F.U(0, bottom),
	})
end

return { box = box, root = root, pad = pad }
