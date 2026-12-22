--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Record = require "./studio-scenario/record"
local Rehearsal = require "./studio-scenario/rehearsal"

local PLANTED: { { fault: Rehearsal.Fault, check: string } } = {
	{ fault = "jump", check = "visitor_never_jumps" },
	{ fault = "mute", check = "frames_keep_their_contrast" },
}

local root = Files.claimDirectory(Files.temporary "verify-studio-scenario")

local function sweep(prefix: string, fault: Rehearsal.Fault?): Lute.ScenarioSweep
	local studio = Rehearsal.create(root, fault)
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

local function failedChecks(swept: Lute.ScenarioSweep): string
	local names: { [string]: boolean } = {}
	for _, entry in swept.entries do
		for _, row in if entry.receipt then entry.receipt.checks or {} else {} do
			names[row.name] = names[row.name] or not row.ok
		end
	end
	local failed: { string } = {}
	for name, broken in names do
		if broken then
			table.insert(failed, name)
		end
	end
	table.sort(failed)
	return table.concat(failed, ", ")
end

local ok, problem: unknown = pcall(function()
	local clean = sweep("clean", nil)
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
	local planted: { [Rehearsal.Fault]: string } = { jump = "visitor_never_jumps", mute = "frames_keep_their_contrast" }
	for fault, check in planted do
		local caught = failedChecks(sweep(fault, fault))
		print(("planted %-16s failed %s"):format(fault, caught))
		assert(caught == check, ("the fault %s should fail only %s"):format(fault, check))
	end
end)
fs.removeDirectory(root, { recursive = true })
print "rehearsed against a scripted Studio session over the simulated place; it proves no rendering, capture or device behavior"
if not ok then
	print(tostring(problem))
	process.exit(1)
end
