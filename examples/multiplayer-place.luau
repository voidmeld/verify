--!strict

local fs = require "@std/fs"
local process = require "@std/process"

local Core = require "../src/core"
local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Rows = require "./multiplayer-place/rows"
local simulate = require "./multiplayer-place/simulator"

local host = process.args[2] or "simulator"
assert(host == "simulator" or host == "studio", "choose simulator or studio")

local report = simulate()
print(Core.format(report))
assert(report.passed == 1 and report.total == 1, "the simulated run failed")
local simulated =
	Rows.parse(assert(report.results[1].artifacts[1].content, "the simulated run attached no observations"))
if host == "simulator" then
	for _, name in simulated.order do
		print(("  %s: %s"):format(name, simulated.values[name]))
	end
	print(("multiplayer place: %d simulated observations"):format(#simulated.order))
	return
end

local result = Lute.platform.run {
	host = "studio",
	entry = "examples/multiplayer-place/entry.luau",
	serverEntry = "examples/multiplayer-place/world.luau",
	clientEntry = "examples/multiplayer-place/client.luau",
	players = 2,
	deadlineSeconds = 180,
	output = Files.temporary "verify-multiplayer-place",
}
print(Core.format(result.report))
assert(result.report.passed == 1 and result.report.total == 1, "the Studio run failed; see " .. result.directory)
local native = Rows.parse(fs.readFileToString(result.report.results[1].artifacts[1].reference))
local same, different, measured = Rows.compare(simulated, native)
for _, line in measured do
	print("  not modelled, " .. line)
end
for _, line in different do
	print("  DIFFERENT " .. line)
end
print(("multiplayer place parity: %d same, %d different"):format(#same, #different))
if #different > 0 then
	process.exit(1)
end
