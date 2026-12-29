--!strict

local process = require "@std/process"

local Gate = require "../src/gate"
local GateRuntime = require "../src/lute/gate"

local USAGE =
	"usage: lute run tools/gate.luau [--native] [--only producer]... [--tier name]... [--case id]... [--file spec]... [--name text] [--rerun] [--explain id] [--list]"
local DIRECTORY = ".lute/tmp/verify-gate"
local native = false
local flags: { string } = {}
for index = 2, #process.args do
	if process.args[index] == "--native" then
		native = true
	else
		table.insert(flags, process.args[index])
	end
end

for index = #flags, 2, -1 do
	if flags[index - 1] == "--tier" and flags[index] == "fast" then
		flags[index] = "static"
		table.insert(flags, index + 1, "--tier")
		table.insert(flags, index + 2, "behavior")
	end
end

if #flags == 0 then
	local status = process.run { "git", "status", "--porcelain" }
	if not status.ok or string.match(status.stdout, "%S") ~= nil then
		print "gate: full candidate requires a clean committed HEAD; use focused checks while editing, then commit locally before the full gate and push"
		process.exit(1)
	end
end

local function check(id: string, tier: string, argv: { string }): Gate.ProducerDraft
	return { id = id, kind = "command", argv = argv, tier = tier }
end
local function tool(id: string, program: string, ...: string): Gate.ProducerDraft
	return check(id, "static", { "lute", "run", `tools/{program}.luau`, ... })
end
local function example(program: string, ...: string): Gate.ProducerDraft
	return check("example-" .. program, "behavior", { "lute", "run", `examples/{program}.luau`, ... })
end
local function studio(id: string, ...: string): Gate.ProducerDraft
	return {
		id = id,
		kind = "native",
		argv = { "lute", "run", ... },
		requires = { "native-studio" },
		tier = "native",
	}
end

local specs = require "../tests/manifest"
assert(#specs > 0, "test corpus is empty: tests")
local MEMORY = "tests/memory.lute.verify.luau"
local shared: { string } = {}
for _, locator in specs do
	if locator ~= MEMORY then
		table.insert(shared, locator)
	end
end

local SOURCES = { "src", "tests", "tools", "examples", "lint.config.luau" }
local lsp: { string } = {
	"luau-lsp",
	"analyze",
	"--flag:LuauSolverV2=true",
	"--platform=standard",
	"--base-luaurc=.luaurc",
	"--ignore=**/.lute/**",
	"--ignore=**/build/**",
	"--ignore=**/place-types/**",
}
local placeTypes: { string } = {
	"luau-lsp",
	"analyze",
	"--flag:LuauSolverV2=true",
	"--platform=roblox",
	"--definitions=tests/place-types/engine.definitions",
	"--base-luaurc=.luaurc",
	"tests/place-types/scenario.luau",
}
local format: { string } = { "stylua", "--check" }
for _, source in SOURCES do
	table.insert(lsp, source)
	table.insert(format, source)
end

local producers: { Gate.ProducerDraft } = {
	tool("test-manifest", "check-test-manifest"),
	tool("leakage", "check-leakage"),
	tool("public-surface", "check-public-surface"),
	tool("type-policy", "check-no-any"),
	check("format", "static", format),
	tool("agentic", "check-agentic"),
	tool("bloat", "check-bloat"),
	tool("lint", "lint"),
	check("types", "static", lsp),
	check("place-types", "static", placeTypes),
	check("test-bootstrap", "behavior", { "lute", "run", "tools/check-test-bootstrap.luau" }),
	{
		id = "specs",
		kind = "tests",
		worker = "tests/worker.luau",
		locators = shared,
		workers = 4,
		tier = "behavior",
		why = "the repository's own spec corpus",
		deadlineSeconds = 1800,
	},
	{
		id = "memory",
		kind = "tests",
		worker = "tests/worker.luau",
		locators = { MEMORY },
		isolate = true,
		tier = "behavior",
		why = "heap measurements need a process that no other spec shares",
		deadlineSeconds = 600,
	},
	example "experience",
	example "attachments",
	example "quickstart",
	check("example-evidence", "behavior", { "lute", "run", "examples/evidence-provenance.luau" }),
	example("multiplayer", "simulator"),
	example "benchmark",
	example "gate",
	example "steps",
	example("multiplayer-place", "simulator"),
	example "place-boot",
	example "simulated-players",
	example "studio-scenario",
	tool("consumer-diagnostics", "verify-check", "--ruleset", "roblox", "examples"),
	tool("boundary", "check-boundary"),
	tool("dependencies", "check-dependencies"),
	tool("provenance", "check-provenance"),
	tool("comments", "check-code-comments"),
	studio("native-conformance", "tools/native-conformance.luau"),
	studio("native-multiplayer", "examples/multiplayer.luau"),
	studio("native-multiplayer-place", "examples/multiplayer-place.luau", "studio"),
}

local deferrals: { [string]: string } = {}
local cleanClone: Gate.ProducerDraft = {
	id = "clean-clone",
	kind = "command",
	argv = { "lute", "run", "tools/check-clean-clone.luau" },
	exclusive = true,
	tier = "slow",
	deadlineSeconds = 1800,
	why = "a fresh clone of HEAD passes the portable tiers without working-tree state",
}
table.insert(producers, cleanClone)
if process.env.CI == "true" then
	deferrals["clean-clone"] = "CI already runs the gate in a fresh checkout of HEAD"
end

if not native then
	for _, id in { "native-conformance", "native-multiplayer", "native-multiplayer-place" } do
		deferrals[id] = "the portable gate does not run the reference Studio host; use --native"
	end
end

local exitCode = GateRuntime.cli(
	{
		id = "verify-gate",
		producers = producers,
		policy = { deferrals = deferrals, concurrency = 4, commandDeadlineSeconds = 900, deadlineSeconds = 3600 },
	},
	flags,
	{ usage = USAGE, options = { directory = DIRECTORY, capabilities = if native then { "native-studio" } else {} } }
)
if exitCode ~= 0 then
	process.exit(exitCode)
end
