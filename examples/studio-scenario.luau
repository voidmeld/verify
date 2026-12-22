--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Record = require "./studio-scenario/record"
local Rehearsal = require "./studio-scenario/rehearsal"

local VISITOR = "examples/studio-scenario/visitor.luau"
local FAULTS: { Lute.Fault } = {
	{
		name = "visitor-jumps",
		file = "visitor.luau",
		find = "STUDS_PER_SECOND * seconds",
		replace = "STUDS_PER_SECOND * seconds + (if position > 20 and position < 24 then 4 else 0)",
		caught = { "visitor_never_jumps" },
	},
	{
		name = "flat-picture",
		file = "visitor.luau",
		find = "(index * 5) % 256",
		replace = "128",
		caught = { "frames_keep_their_contrast" },
	},
}

local root = Files.claimDirectory(Files.temporary "verify-studio-scenario")
local worktree = root .. "/worktree"

local function sweep(prefix: string): Lute.ScenarioSweep
	local studio = Rehearsal.create(root, worktree .. "/visitor.luau")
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
		runPrefix = prefix,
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

local function show(swept: Lute.ScenarioSweep)
	for _, entry in swept.entries do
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
end

local ok, problem: unknown = pcall(function()
	fs.createDirectory(worktree)
	fs.writeStringToFile(worktree .. "/visitor.luau", fs.readFileToString(VISITOR))
	local planted = Lute.faults.run {
		worktree = worktree,
		directory = root .. "/faults",
		faults = FAULTS,
		run = function(fault: Lute.Fault?): { Lute.FaultRun }
			local swept = sweep(if fault ~= nil then fault.name else "clean")
			if fault == nil then
				show(swept)
			end
			return Lute.faults.fromSweep(swept)
		end,
	}
	for _, row in planted.rows do
		print(("planted %-16s %s by %s"):format(row.name, row.status, table.concat(row.failed, ", ")))
	end
	assert(planted.ok, planted.detail or "a planted fault was not caught by its own check")
end)
fs.removeDirectory(root, { recursive = true })
print "rehearsed against a scripted Studio session over the simulated place; it proves no rendering, capture or device behavior"
if not ok then
	print(tostring(problem))
	process.exit(1)
end
