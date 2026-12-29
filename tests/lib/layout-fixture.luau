--!strict

local F = require "../lib/ui-fixture"

local Environment = require "../../src/roblox/environment"

local mk = F.mk

local O = F.O

local function box(env: Environment.Environment, parent: Environment.Instance?, w: number, h: number, extra: F.Obj?)
	return mk(env, "Frame", parent, F.merge({ Size = O(w, h) }, extra))
end

return { box = box }
