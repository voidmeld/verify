--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Record = require "./studio-scenario/record"
local rehearse = require "./studio-scenario/rehearsal"

local root = Files.claimDirectory(Files.temporary "verify-studio-scenario")
local studio = rehearse(root)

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
	runPrefix = "tour",
	build = { commit = "example", tree = "example", clean = true, digest = "example-build" },
	profiles = { "desktop", "phone_portrait", "console" },
	now = studio.now,
	wait = studio.wait,
}
local ok, swept = pcall(Record, options)
studio.close()

local failed = not ok
if ok then
	for _, entry in swept.entries do
		local receipt = entry.receipt
		local frames = if receipt then #receipt.outcome.checkpoints else 0
		local clips = if receipt then #receipt.outcome.clips else 0
		print(
			("%-16s %s frames=%d clips=%d %s"):format(
				entry.viewport,
				if entry.ok then "passed" else "failed",
				frames,
				clips,
				entry.detail or ""
			)
		)
	end
	failed = not swept.ok
else
	print(tostring(swept))
end
fs.removeDirectory(root, { recursive = true })
print "rehearsed against a scripted Studio session over the simulated place; it proves no rendering, capture or device behavior"
if failed then
	process.exit(1)
end
