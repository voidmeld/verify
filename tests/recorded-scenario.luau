--!strict

local fs = require "@std/fs"
local Test = require "./harness"
local temporary = require "./temporary"
local Core = require "../src/core"
local Checkpoints = require "../src/lute/studio-checkpoints"
local Lute = require "../src/lute"
local Scenario = require "../src/lute/studio-scenario"
local Scripted = require "./scripted-studio"
local Wire = require "../src/lute/wire"

local expect = Test.expect
local EXPECTED = table.freeze { "entry" }
local PLACE = table.freeze { placeId = "12", localFile = "gallery.rbxl" }
local BUILD = { commit = "abc", tree = "def", clean = true, digest = "build-id" }

local function settings(self: Scripted.Fake, root: string): Scenario.RecordOptions
	return {
		attach = {
			studioId = "studio-a",
			transport = self.transport,
			authorize = function()
				return { ok = true }
			end,
		},
		place = PLACE,
		root = root,
		runId = "sample-1",
		scenarioId = "visit",
		prepare = function(_, directory)
			local drive = Scripted.options(self, directory, nil)
			drive.expected = EXPECTED
			return drive, BUILD
		end,
		judge = function()
			return { ok = true }
		end,
	}
end

local function prepared(
	context: Core.Context,
	name: string,
	states: { string }?
): (Scenario.RecordOptions, string, Scripted.Fake)
	local root = temporary(context, name)
	local self = Scripted.fake(root, states or { Scripted.held "entry", Scripted.DONE })
	return settings(self, root), root, self
end

local function readRun(path: string): { [string]: unknown }
	return Wire.record(Wire.parse(fs.readFileToString(path)))
end

local function refusedRun(config: Scenario.RecordOptions): ({ [string]: unknown }, string)
	local ok, reason: unknown = pcall(Scenario.record, config)
	expect(ok):toBe(false)
	local path = config.root .. "/" .. config.runId .. "/run.json"
	expect(tostring(reason)):toContain(path)
	return readRun(path), tostring(reason)
end

local function driving(config: Scenario.RecordOptions, change: (Checkpoints.Options) -> ())
	local base = config.prepare
	config.prepare = function(session, directory)
		local drive, build = base(session, directory)
		change(drive)
		return drive, build
	end
end

local function recordLoosely(config: Scenario.RecordOptions, judgment: string): { [string]: unknown }
	Lute.chunk.load("config.judge = function() return " .. judgment .. " end; record(config)", {
		environment = { config = config, record = Scenario.record, math = math },
	})()
	return readRun(config.root .. "/" .. config.runId .. "/run.json")
end

return {
	settings = settings,
	prepared = prepared,
	readRun = readRun,
	refusedRun = refusedRun,
	driving = driving,
	recordLoosely = recordLoosely,
}
