--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Record = require "./studio-scenario/record"
local Rehearsal = require "./studio-scenario/rehearsal"

local root = Files.claimDirectory(Files.temporary "verify-studio-scenario")

local function sweep(): Lute.ScenarioSweep
	local studio = Rehearsal.create(root)
	local options: Record.Options = {
		attach = {
			studioId = "rehearsal",
			transport = studio.transport,
			authorize = function(): Lute.StudioAuthorization
				return { ok = true }
			end,
		},
		place = studio.place,
		root = root,
		runPrefix = "clean",
		build = { commit = "example", tree = "example", clean = true, digest = "example-build" },
		now = studio.now,
		wait = studio.wait,
	}
	local ok, swept = pcall(Record, options)
	studio.close()
	if not ok then
		error(swept, 0)
	end
	return swept
end

local ok, problem: unknown = pcall(function()
	local clean = sweep()
	for _, entry in clean.entries do
		local receipt = assert(entry.receipt, entry.detail)
		print(
			("%-24s %s checks=%d frames=%d clips=%d %s"):format(
				entry.case.name,
				if entry.ok then "passed" else "failed",
				#(receipt.checks or {}),
				#receipt.outcome.checkpoints,
				#receipt.outcome.clips,
				entry.detail or ""
			)
		)
	end
	assert(clean.ok, "the clean sweep failed: " .. table.concat(clean.failed, ", "))
end)
fs.removeDirectory(root, { recursive = true })
print "rehearsed against a scripted Studio session over the simulated place; it proves no rendering, capture or device behavior"
if not ok then
	print(tostring(problem))
	process.exit(1)
end
