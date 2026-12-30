--!strict

local syntax = require "@std/syntax"
local parser = require "@std/syntax/parser"
local visitor = require "@std/syntax/visitor"
local Chunk = require "./chunk"

export type Found = { explicitAny: { number }, casts: { number }, nonStrict: { number } }

local SIGNS = { "%f[%w_]any%f[^%w_]", "::", "%-%-!nonstrict", "%-%-!nocheck" }

local function suspect(source: string): boolean
	for _, sign in SIGNS do
		if string.find(source, sign) ~= nil then
			return true
		end
	end
	return false
end

local function inspect(source: string): Found
	local found: Found = { explicitAny = {}, casts = {}, nonStrict = {} }
	if not suspect(source) and Chunk.check(source) then
		return found
	end
	local parsed, walk = parser.parse(source), visitor.create()
	walk.visitTypeReference = function(node)
		if node.prefix == nil and node.name.text == "any" then
			table.insert(found.explicitAny, node.location.beginLine)
		end
		return true
	end
	walk.visitExprTypeAssertion = function(node)
		table.insert(found.casts, node.operator.location.beginLine)
		return true
	end
	walk.visitToken = function(token: syntax.CstToken): boolean
		for _, trivia in { token.leadingTrivia, token.trailingTrivia } do
			for _, item in trivia do
				if string.match(item.text, "^%-%-!nonstrict%s*$") or string.match(item.text, "^%-%-!nocheck%s*$") then
					table.insert(found.nonStrict, item.location.beginLine)
				end
			end
		end
		return true
	end
	visitor.visit(parsed.root, walk)
	walk.visitToken(parsed.eof)
	return found
end

local function explicitAny(source: string): { number }
	return inspect(source).explicitAny
end

local function casts(source: string): { number }
	return inspect(source).casts
end

local function nonStrict(source: string): { number }
	return inspect(source).nonStrict
end

return { inspect = inspect, explicitAny = explicitAny, casts = casts, nonStrict = nonStrict }
