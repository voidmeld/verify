--!strict

local fs = require "@std/fs"
local path = require "@std/path"
local syntax = require "@std/syntax"
local utils = require "@std/syntax/utils"
local visitor = require "@std/syntax/visitor"
local Consumer = require "../consumer"

local ERROR: "error" = "error"
type Finding = { lintname: string, location: syntax.Span, message: string, sourcepath: path.Path?, severity: "error" }
local helpers: { [string]: boolean } = { it = true, describe = true, expect = true }

return function(ruleset: Consumer.Ruleset, compact: boolean)
	local function lint(root: syntax.CstStatBlock, file: path.Path?): { Finding }
		local findings: { Finding } = {}
		if not file or not tostring(file):match "%.verify%.luau$" then
			return findings
		end
		local function report(location: syntax.Span, message: string)
			table.insert(findings, {
				lintname = "specification_policy",
				location = location,
				message = message,
				sourcepath = file,
				severity = ERROR,
			})
		end
		local source = fs.readFileToString(tostring(file))
		for _, finding in Consumer.scan(source, tostring(file), ruleset) do
			local before = source:sub(1, finding.offset - 1)
			local _, breaks = before:gsub("\n", "")
			local column = #assert(before:match "[^\n]*$") + 1
			report(
				syntax.span.create {
					beginLine = breaks + 1,
					endLine = breaks + 1,
					beginColumn = column,
					endColumn = column + 1,
				},
				finding.why .. ". " .. finding.fix
			)
		end
		if compact then
			local walk = visitor.create()
			walk.visitExprCall = function(call)
				local member = utils.isExprIndexName(call.func)
				if member then
					local name = member.index.text
					local receiver = utils.isExprLocal(member.expression)
					if member.accessor.text == ":" and (name == "case" or name == "expect") then
						report(member.location, "Use the locally bound it and expect helpers.")
					elseif receiver and receiver.token.text == "Test" and helpers[name] then
						report(member.location, "Bind " .. name .. " locally and call it directly.")
					end
				end
				return true
			end
			visitor.visit(root, walk)
		end
		return findings
	end
	return table.freeze { name = "specification_policy", lint = lint }
end
