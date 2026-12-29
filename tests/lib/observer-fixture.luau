--!strict

local Scripted = require "../scripted-studio"

local Checkpoints = require "../../src/lute/studio-checkpoints"

local function obs(
	name: string,
	read: string | (number, number) -> string,
	install: string?,
	ctx: ("Client" | "Server")?,
	when: string?
): Checkpoints.Observer
	return { name = name, read = read, install = install, context = ctx, at = when }
end

local function drive(
	self: Scripted.Fake,
	root: string,
	observers: { Checkpoints.Observer },
	change: ((Checkpoints.Options) -> ())?
): Checkpoints.Outcome
	local options = Scripted.options(self, root, nil)
	options.observers = observers
	if change ~= nil then
		change(options)
	end
	return Checkpoints.drive(Scripted.session(self), options)
end

local function found(outcome: Checkpoints.Outcome, name: string): Checkpoints.Observation
	for _, rec in outcome.observations do
		if rec.name == name then
			return rec
		end
	end
	error("no observation named " .. name, 0)
end

return { obs = obs, drive = drive, found = found }
