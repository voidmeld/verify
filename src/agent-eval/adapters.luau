--!strict

local Schema = require "./schema"
local Services = require "./services"

export type Request = {
	workspace: string,
	instructions: string?,
	allowedTools: { string }?,
	disallowedTools: { string }?,
	model: string?,
	options: { [string]: unknown },
}
export type McpServer = { name: string, command: string?, args: { string }?, env: { [string]: string }?, url: string? }

local ESCAPES: { [string]: string } =
	{ ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\t"] = "\\t", ["\n"] = "\\n", ["\f"] = "\\f", ["\r"] = "\\r" }
local function quote(text: string): string
	return '"'
		.. string.gsub(text, '[%c"\\]', function(ch: string): string
			return ESCAPES[ch] or ("\\u%04X"):format(string.byte(ch))
		end)
		.. '"'
end
local function parseMcp(text: string, decode: (text: string) -> unknown, prefix: string): { McpServer }
	local label = "MCP configuration"
	local servers = Schema.record(Schema.record(decode(text), label).mcpServers, label .. ".mcpServers")
	local result: { McpServer } = {}
	for _, name in Schema.sortedKeys(servers) do
		local server = Schema.record(servers[name], ("%s.mcpServers.%s"):format(label, name))
		Schema.expect(
			string.match(name, "^[%w_%-]+$") ~= nil,
			label,
			("the server name %q is not a bare configuration key"):format(name)
		)
		local scope = prefix .. name
		local command, url =
			Schema.optionalText(server.command, scope .. ".command"), Schema.optionalText(server.url, scope .. ".url")
		if command ~= nil then
			table.insert(result, {
				name = name,
				command = command,
				args = Schema.optionalTexts(server.args, scope .. ".args"),
				env = if server.env ~= nil then Schema.dictionary(server.env, scope .. ".env") else nil,
			})
		elseif url ~= nil then
			table.insert(result, { name = name, url = url })
		else
			Schema.fail(label, ("the server %s has neither command nor url"):format(name))
		end
	end
	return result
end
local function pushAll(target: { string }, values: { string }?)
	if values ~= nil then
		for _, v in values do
			table.insert(target, v)
		end
	end
end
local function pushFlag(target: { string }, flag: string, value: string?)
	if value ~= nil then
		table.insert(target, flag)
		table.insert(target, value)
	end
end
local function parseStamped(text: string): { Services.Line }
	local result: { Services.Line } = {}
	for line in string.gmatch(text, "[^\n]+") do
		local stamp, rest = string.match(line, "^(%d+%.?%d*)\t(.*)$")
		table.insert(result, {
			at = if stamp ~= nil then tonumber(stamp) else nil,
			text = (string.gsub(if stamp ~= nil then assert(rest) else line, "\r$", "")),
		})
	end
	return result
end

return { parseStamped = parseStamped, quote = quote, parseMcp = parseMcp, pushAll = pushAll, pushFlag = pushFlag }
