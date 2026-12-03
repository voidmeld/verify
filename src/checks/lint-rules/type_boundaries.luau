--!strict

local path = require "@std/path"
local syntax = require "@std/syntax"
local visitor = require "@std/syntax/visitor"

local ERROR: "error" = "error"

type Finding = {
	lintname: string,
	location: syntax.Span,
	message: string,
	severity: "error",
	sourcepath: path.Path?,
}

local function lint(root: syntax.CstStatBlock, sourcepath: path.Path?): { Finding }
	local findings: { Finding } = {}
	local function report(location: syntax.Span, message: string)
		table.insert(findings, {
			lintname = "type_boundaries",
			location = location,
			message = message,
			severity = ERROR,
			sourcepath = sourcepath,
		})
	end
	local walk = visitor.create()
	walk.visitExprTypeAssertion = function(node)
		report(node.location, "Narrow the value or correct its declared type instead of asserting a type.")
		return true
	end
	walk.visitTypeReference = function(node)
		if node.prefix == nil and node.name.text == "any" then
			report(node.location, "Give the value a specific type or narrow unknown at the boundary.")
		end
		return true
	end
	visitor.visit(root, walk)
	return findings
end

return table.freeze { name = "type_boundaries", lint = lint }
