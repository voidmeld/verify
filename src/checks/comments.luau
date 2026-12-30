--!strict

local fs = require "@std/fs"
local parser = require "@std/syntax/parser"
local visitor = require "@std/syntax/visitor"
local syntax = require "@std/syntax"
local Walk = require "./walk"
local Text = require "./comment-text"
local Repository = require "./repository"
local SourceScan = require "./source-scan"
local Chunk = require "../lute/chunk"

type Removal = { start: number, finish: number }
export type Config = {
	roots: { string }?,
	files: { string }?,
	configFiles: { string }?,
	selection: Repository.Selection?,
	allowed: { string }?,
	lineDirectives: boolean?,
	licenseFragments: { string }?,
	write: boolean?,
}

local function onlyAllowed(source: string, patterns: { string }): boolean
	local cursor = 1
	while true do
		local at = string.find(source, "--", cursor, true)
		if at == nil then
			return (Chunk.check(source))
		end
		local finish = (string.find(source, "\n", at, true) or #source + 1) - 1
		local comment = string.sub(source, at, finish)
		if
			at > 1 and string.byte(source, at - 1) ~= 10
			or string.sub(comment, 3, 3) == "["
			or not SourceScan.matchesAny(comment, patterns)
		then
			return false
		end
		cursor = finish + 1
	end
end

local function check(config: Config): { string }
	local patterns: { string } = config.allowed or {}
	local findings: { string } = {}
	local seen: { [string]: boolean } = {}
	local function source(path: string)
		if seen[path] or not fs.exists(path) then
			return
		end
		seen[path] = true
		local text = fs.readFileToString(path)
		if onlyAllowed(text, patterns) then
			return
		end
		local parsed, walk = parser.parse(text), visitor.create()
		local removals: { Removal } = {}
		local offsets: { [number]: boolean } = {}
		local lineStarts = { 1 }
		local function lineStartOf(line: number): number
			while #lineStarts < line do
				local ending = assert((string.find(text, "\n", lineStarts[#lineStarts], true)))
				lineStarts[#lineStarts + 1] = ending + 1
			end
			return lineStarts[line]
		end
		walk.visitToken = function(token: syntax.CstToken): boolean
			for _, trivia in { token.leadingTrivia, token.trailingTrivia } do
				for _, item in trivia do
					if item.tag == "whitespace" then
						continue
					end
					local lineStart = lineStartOf(item.location.beginLine)
					local start = lineStart + item.location.beginColumn - 1
					local finish = start + #item.text - 1
					assert(string.sub(text, start, finish) == item.text, "could not locate comment trivia")
					local alone = string.match(string.sub(text, lineStart, start - 1), "^[ \t]*$") ~= nil
					local allowed = (alone or not config.lineDirectives) and SourceScan.matchesAny(item.text, patterns)
					local fragments = config.licenseFragments
					if not allowed and fragments ~= nil then
						local license = true
						for _, fragment in fragments do
							if string.find(item.text, fragment, 1, true) == nil then
								license = false
								break
							end
						end
						allowed = license
					end
					if allowed or offsets[start] then
						continue
					end
					offsets[start] = true
					removals[#removals + 1] = { start = start, finish = finish }
					findings[#findings + 1] = ("%s:%d: prohibited comment"):format(path, item.location.beginLine)
				end
			end
			return true
		end
		visitor.visit(parsed.root, walk)
		walk.visitToken(parsed.eof)
		if config.write then
			table.sort(removals, function(a: Removal, b: Removal): boolean
				return a.start > b.start
			end)
			for _, r in removals do
				text = string.sub(text, 1, r.start - 1)
					.. string.gsub(string.sub(text, r.start, r.finish), "[^\n]", " ")
					.. string.sub(text, r.finish + 1)
			end
			fs.writeStringToFile(path, text)
		end
	end
	for _, root in config.roots or {} do
		for _, path in Walk.paths(root, { ".luau" }) do
			source(path)
		end
	end
	for _, path in config.files or {} do
		source(path)
	end
	if config.selection ~= nil then
		local prefix = (config.selection.root or ".") .. "/"
		for _, path in Repository.selected(config.selection) do
			source(prefix .. path)
		end
	end
	for _, path in config.configFiles or {} do
		if not fs.exists(path) then
			continue
		end
		local text = fs.readFileToString(path)
		local starts = Text.hashComments(text)
		for _, start in starts do
			findings[#findings + 1] = ("%s:%d: prohibited config comment"):format(path, Walk.lineOf(text, start))
		end
		if config.write then
			fs.writeStringToFile(path, Text.withoutHashComments(text, starts))
		end
	end
	if config.write then
		return {}
	end
	table.sort(findings)
	return findings
end

return check
