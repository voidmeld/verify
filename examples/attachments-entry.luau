--!strict

local Core = require "../src/core"
local Roblox = require "../src/roblox"

local SPECS: { { id: string, items: { { string } } } } = {
	{
		id = "attach-ok",
		items = {
			{ "logs/run.txt", "text/plain", "line one\nline two\n" },
			{ "summary.json", "application/json", '{"lines":2}' },
		},
	},
	{ id = "attach-large", items = { { "large.txt", "text/plain", string.rep("0123456789abcdef", 19200) } } },
	{ id = "attach-too-large", items = { { "huge.txt", "text/plain", string.rep("x", 1048577) } } },
	{ id = "attach-duplicate", items = { { "same.txt", "text/plain", "a" }, { "same.txt", "text/plain", "b" } } },
	{ id = "attach-unsafe", items = { { "../escape.txt", "text/plain", "a" } } },
	{ id = "attach-binary", items = { { "blob.txt", "text/plain", "ok\255\254" } } },
}

local cases: { Core.NamedCase } = {}
for _, spec in SPECS do
	table.insert(cases, {
		id = spec.id,
		name = spec.id,
		run = function(context: Core.Context)
			for _, item in spec.items do
				context:attach(item[1], item[2], item[3])
			end
		end,
	})
end

return function(host: Roblox.CaseHostName): Roblox.CaseEntry
	return {
		cases = cases,
		now = os.clock,
		options = {
			executor = host,
			capabilities = {},
			environment = { runtime = host },
			bind = function(_context: Core.Context): Core.CaseHost
				return Roblox.instanceHost.simulated("server").host
			end,
		},
	}
end
