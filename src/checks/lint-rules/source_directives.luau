--!strict

local fs = require "@std/fs"
local path = require "@std/path"
local syntax = require "@std/syntax"
local parser = require "@std/syntax/parser"
local visitor = require "@std/syntax/visitor"

local ERROR: "error" = "error"

type Finding = { lintname: string, location: syntax.Span, message: string, sourcepath: path.Path?, severity: "error" }

local function inspect(source: string, file: path.Path?): { Finding }
	local parsed = parser.parse(source)
	local findings: { Finding } = {}
	local function report(location: syntax.Span, message: string)
		table.insert(findings, {
			lintname = "source_directives",
			location = location,
			message = message,
			sourcepath = file,
			severity = ERROR,
		})
	end
	if not source:match "^%-%-!strict%s" and source ~= "--!strict" then
		report(parsed.root.location, "Start maintained Luau with --!strict.")
	end
	local walk = visitor.create()
	walk.visitToken = function(token: syntax.CstToken): boolean
		for _, trivia in { token.leadingTrivia, token.trailingTrivia } do
			for _, item in trivia do
				if item.tag == "whitespace" then
					continue
				end
				local text = item.text
				if text:match "^%-%-!nocheck%f[%W]" or text:match "^%-%-!nonstrict%f[%W]" then
					report(item.location, "Remove the directive that weakens strict type checking.")
				elseif
					not (
						text:match "^%-%-!%a+"
						or text:match "^%-%-%s*lute%-lint%-"
						or text:match "^%-%-#%s*selene"
						or (text:find("Copyright", 1, true) and text:find("Permission is hereby granted", 1, true))
					)
				then
					report(
						item.location,
						"Remove the explanatory source comment. Keep tool directives and required license notices."
					)
				end
			end
		end
		return true
	end
	visitor.visit(parsed.root, walk)
	walk.visitToken(parsed.eof)
	return findings
end

local function lint(_root: syntax.CstStatBlock, file: path.Path?): { Finding }
	if file == nil then
		return {}
	end
	return inspect(fs.readFileToString(tostring(file)), file)
end

return table.freeze { name = "source_directives", lint = lint, inspect = inspect }
