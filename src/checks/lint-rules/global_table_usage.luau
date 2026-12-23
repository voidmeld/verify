--!strict

local path = require "@std/path"
local query = require "@std/syntax/query"
local syntax = require "@std/syntax"
local utils = require "@std/syntax/utils"
local LintFinding = require "../lint-finding"

local NAME = "global_table_usage"
local FLAGGED: { [string]: boolean } = { _G = true, shared = true }

local function isAllowed(sourcepath: path.Path?, context: unknown): boolean
	if
		sourcepath == nil
		or type(context) ~= "table"
		or type(context.options) ~= "table"
		or type(context.options.allow) ~= "table"
	then
		return false
	end
	local actual = string.gsub(tostring(sourcepath), "\\", "/")
	for _, entry in context.options.allow do
		if type(entry) == "string" then
			local wanted = string.gsub(entry, "\\", "/")
			if actual == wanted or string.sub(actual, -(#wanted + 1)) == "/" .. wanted then
				return true
			end
		end
	end
	return false
end

local function lint(cst: syntax.CstStatBlock, sourcepath: path.Path?, context: unknown): { LintFinding.Finding }
	if isAllowed(sourcepath, context) then
		return {}
	end
	return query
		.findAllFromRoot(cst, utils.isExprGlobal)
		:filter(function(node: syntax.CstExprGlobal): boolean
			return FLAGGED[node.name.text] == true
		end)
		:mapToArray(function(node: syntax.CstExprGlobal): LintFinding.Finding
			return LintFinding.make(
				NAME,
				node.location,
				("`%s` is process-wide mutable state: it outlives every owner and is invisible to the inspector. Pass the value, or put it under an owner."):format(
					node.name.text
				),
				"warning",
				sourcepath
			)
		end)
end

return table.freeze { name = NAME, lint = lint }
