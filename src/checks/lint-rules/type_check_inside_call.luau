--!strict

local path = require "@std/path"
local query = require "@std/syntax/query"
local syntax = require "@std/syntax"
local utils = require "@std/syntax/utils"
local LintFinding = require "../lint-finding"

local NAME = "type_check_inside_call"
local CHECKERS: { [string]: boolean } = { type = true, typeof = true }
local COMPARISONS: { [string]: boolean } =
	{ ["=="] = true, ["~="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }

local function lint(cst: syntax.CstStatBlock, sourcepath: path.Path?, _context: unknown): { LintFinding.Finding }
	return query
		.findAllFromRoot(cst, utils.isExprCall)
		:mapToArray(function(call: syntax.CstExprCall): LintFinding.Finding?
			local func = utils.isExprGlobal(call.func)
			if func == nil or not CHECKERS[func.name.text] then
				return nil
			end
			local only: syntax.CstExpr?, seen = nil, 0
			for _, argument in call.arguments do
				seen += 1
				if seen > 1 then
					return nil
				end
				only = argument
			end
			if only == nil then
				return nil
			end
			local current: syntax.CstExpr = only
			while true do
				local group = utils.isExprGroup(current)
				if group == nil then
					break
				end
				current = group.expression
			end
			local binary = utils.isExprBinary(current)
			if binary == nil or not COMPARISONS[binary.operator.text] then
				return nil
			end
			local name, op = func.name.text, binary.operator.text
			return LintFinding.make(
				NAME,
				call.location,
				('`%s(a %s b)` always answers "boolean". The comparison belongs outside the call: `%s(a) %s b`.'):format(
					name,
					op,
					name,
					op
				),
				"warning",
				sourcepath
			)
		end)
end

return table.freeze { name = NAME, lint = lint }
