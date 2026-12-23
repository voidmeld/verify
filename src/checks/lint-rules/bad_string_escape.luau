--!strict

local path = require "@std/path"
local query = require "@std/syntax/query"
local syntax = require "@std/syntax"
local utils = require "@std/syntax/utils"
local LintFinding = require "../lint-finding"

local NAME = "bad_string_escape"
local VALID = "abfnrtvzxu\\\"'`\n\r0123456789"

local function badEscapes(text: string, interpolated: boolean): { string }
	local found: { string } = {}
	local seen: { [string]: boolean } = {}
	local index, limit = 1, #text
	while index <= limit do
		if string.byte(text, index) == 92 then
			local escaped = string.sub(text, index + 1, index + 1)
			if
				escaped ~= ""
				and string.find(VALID, escaped, 1, true) == nil
				and not (interpolated and escaped == "{")
				and not seen[escaped]
			then
				seen[escaped] = true
				found[#found + 1] = ("`\\%s`"):format(escaped)
			end
			index += 2
		else
			index += 1
		end
	end
	return found
end

local function lint(cst: syntax.CstStatBlock, sourcepath: path.Path?, _context: unknown): { LintFinding.Finding }
	local violations: { LintFinding.Finding } = {}
	local function report(location: syntax.Span, text: string, interpolated: boolean)
		local escapes = badEscapes(text, interpolated)
		if #escapes > 0 then
			local msg = ("%s is not a Luau escape sequence; the backslash is dropped and the string is not what it reads as."):format(
				table.concat(escapes, ", ")
			)
			violations[#violations + 1] = LintFinding.make(NAME, location, msg, "warning", sourcepath)
		end
	end
	query.findAllFromRoot(cst, utils.isExprConstantString):forEach(function(node: syntax.CstExprConstantString)
		if node.quoteStyle ~= "block" then
			report(node.location, node.value.text, false)
		end
	end)
	query.findAllFromRoot(cst, utils.isExprInterpString):forEach(function(node: syntax.CstExprInterpString)
		for _, segment in node.strings do
			report(segment.location, segment.text, true)
		end
	end)
	return violations
end

return table.freeze { name = NAME, lint = lint }
