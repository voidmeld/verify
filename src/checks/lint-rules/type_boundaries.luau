--!strict

local path = require "@std/path"
local syntax = require "@std/syntax"
local visitor = require "@std/syntax/visitor"
local LintFinding = require "../lint-finding"

local NAME = "type_boundaries"

local function lint(root: syntax.CstStatBlock, sourcepath: path.Path?): { LintFinding.Finding }
	local findings: { LintFinding.Finding } = {}
	local walk = visitor.create()
	walk.visitExprTypeAssertion = function(node)
		findings[#findings + 1] = LintFinding.make(
			NAME,
			node.location,
			"Narrow the value or correct its declared type instead of asserting a type.",
			"error",
			sourcepath
		)
		return true
	end
	walk.visitTypeReference = function(node)
		if node.prefix == nil and node.name.text == "any" then
			findings[#findings + 1] = LintFinding.make(
				NAME,
				node.location,
				"Give the value a specific type or narrow unknown at the boundary.",
				"error",
				sourcepath
			)
		end
		return true
	end
	visitor.visit(root, walk)
	return findings
end

return table.freeze { name = NAME, lint = lint }
