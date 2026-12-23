--!strict

local syntax = require "@std/syntax"
local parser = require "@std/syntax/parser"
local visitor = require "@std/syntax/visitor"

local function scan(source: string, setup: (visitor.Visitor, { number }) -> (), eof: boolean?): { number }
	local parsed, lines: { number }, walk = parser.parse(source), {}, visitor.create()
	setup(walk, lines)
	visitor.visit(parsed.root, walk)
	if eof then
		walk.visitToken(parsed.eof)
	end
	return lines
end

local function explicitAny(source: string): { number }
	return scan(source, function(walk, lines)
		walk.visitTypeReference = function(node)
			if node.prefix == nil and node.name.text == "any" then
				lines[#lines + 1] = node.location.beginLine
			end
			return true
		end
	end)
end

local function casts(source: string): { number }
	return scan(source, function(walk, lines)
		walk.visitExprTypeAssertion = function(node)
			lines[#lines + 1] = node.operator.location.beginLine
			return true
		end
	end)
end

local function nonStrict(source: string): { number }
	return scan(source, function(walk, lines)
		walk.visitToken = function(token: syntax.CstToken): boolean
			for _, trivia in { token.leadingTrivia, token.trailingTrivia } do
				for _, item in trivia do
					if
						string.match(item.text, "^%-%-!nonstrict%s*$") or string.match(item.text, "^%-%-!nocheck%s*$")
					then
						lines[#lines + 1] = item.location.beginLine
					end
				end
			end
			return true
		end
	end, true)
end

return { explicitAny = explicitAny, casts = casts, nonStrict = nonStrict }
