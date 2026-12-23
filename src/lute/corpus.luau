--!strict

local fs = require "@std/fs"
local Types = require "../core/types"

export type DirEntry = fs.DirectoryEntry
export type ListDir = (path: string) -> { DirEntry }
export type Order = "sorted" | "walk"
export type Compare = (left: string, right: string) -> boolean
export type ReadFile = (path: string) -> string
export type Rule = { root: string, pattern: string, exclude: string? }
export type Discovery = { listDir: ListDir, rules: { Rule }, order: Order?, compare: Compare? }
export type Query = { root: string?, pattern: string?, name: string? }
export type LockField = { name: string, value: number | string }
export type LockSection = { name: string, fields: { LockField } }

local function literal(text: string): string
	return (string.gsub(text, "([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

local function ascending(left: string, right: string): boolean
	return left < right
end

local function walk(root: string, rule: Rule, listDir: ListDir, compare: Compare, into: { string })
	local entries: { DirEntry } = table.clone(listDir(root))
	table.sort(entries, function(l: DirEntry, r: DirEntry)
		return compare(l.name, r.name)
	end)
	for _, entry in entries do
		local child = root .. "/" .. entry.name
		if entry.type == "dir" then
			walk(child, rule, listDir, compare, into)
		elseif
			entry.type == "file"
			and string.match(entry.name, rule.pattern)
			and (not rule.exclude or not string.match(entry.name, rule.exclude))
		then
			into[#into + 1] = child
		end
	end
end

local function discover(spec: Discovery): { string }
	assert(
		type(spec) == "table" and type(spec.listDir) == "function" and type(spec.rules) == "table",
		"corpus discovery needs a listDir and a rule list"
	)
	assert(spec.order == nil or spec.order == "sorted" or spec.order == "walk", "corpus order must be sorted or walk")
	assert(spec.compare == nil or type(spec.compare) == "function", "corpus compare must be a function")
	local compare: Compare = spec.compare or ascending
	local seen: { [string]: boolean }, files: { string } = {}, {}
	for index, rule in spec.rules do
		assert(type(rule.root) == "string" and rule.root ~= "", ("corpus rule %d has no root"):format(index))
		assert(type(rule.pattern) == "string" and rule.pattern ~= "", ("corpus rule %d has no pattern"):format(index))
		local found: { string } = {}
		walk(rule.root, rule, spec.listDir, compare, found)
		for _, path in found do
			if not seen[path] then
				seen[path] = true
				files[#files + 1] = path
			end
		end
	end
	if spec.order ~= "walk" then
		table.sort(files, compare)
	end
	return files
end

local function groupByRequire(files: { string }, readFile: ReadFile, aliasPattern: string): { { string } }
	assert(type(aliasPattern) == "string" and aliasPattern ~= "", "grouping needs the consumer's require pattern")
	local indexOf: { [string]: number } = {}
	local parent = table.create<<number>>(#files)
	for i, file in files do
		indexOf[file], parent[i] = i, i
	end
	local function find(node: number): number
		while parent[node] ~= node do
			parent[node] = parent[parent[node]]
			node = parent[node]
		end
		return node
	end
	local function link(i: number, target: number?)
		if target ~= nil then
			local a, b = find(i), find(target)
			if a ~= b then
				parent[a] = b
			end
		end
	end
	for i, file in files do
		local read, source = pcall(readFile, file)
		if read then
			for capture in string.gmatch(source, aliasPattern) do
				link(i, indexOf[capture])
				link(i, indexOf[capture .. ".luau"])
				link(i, indexOf[capture .. "/init.luau"])
			end
		end
	end
	local byRoot: { [number]: { string } } = {}
	for i, file in files do
		local root = find(i)
		local group = byRoot[root]
		if group == nil then
			group = {}
			byRoot[root] = group
		end
		group[#group + 1] = file
	end
	local groups: { { string } } = {}
	for _, group in byRoot do
		table.sort(group)
		groups[#groups + 1] = group
	end
	table.sort(groups, function(l: { string }, r: { string })
		return l[1] < r[1]
	end)
	return groups
end

local function workers(threadCount: number, override: number?, fileCount: number, margin: number, cap: number): number
	return math.min(math.max(1, override or threadCount - margin), cap, math.max(1, fileCount))
end

local function selection(files: { string }, query: Query?): Types.PlanSelection
	local asked: Query = query or {}
	assert(asked.pattern == nil or asked.name == nil, "a corpus query names a pattern or a literal name, never both")
	local pattern = if asked.name ~= nil then literal(asked.name) else asked.pattern
	local root = asked.root
	local matched: { [string]: boolean } = {}
	for _, file in files do
		if root and root ~= "" and file ~= root and string.sub(file, 1, #root + 1) ~= root .. "/" then
			continue
		end
		if pattern and pattern ~= "" then
			local name = string.match(file, "([^/]+)$")
			if not name or not string.match(name, pattern) then
				continue
			end
		end
		matched[file] = true
	end
	return {
		predicate = function(subject: Types.SelectionSubject): boolean
			return matched[subject.id] == true
		end,
	}
end

local function lockText(sections: { LockSection }): string
	local lines: { string } = { "--!strict", "", "return table.freeze({", "\tschemaVersion = 1," }
	for _, section in sections do
		assert(type(section.name) == "string" and section.name ~= "", "every lock section needs a name")
		lines[#lines + 1] = ("\t%s = table.freeze({"):format(section.name)
		for _, field in section.fields do
			assert(
				type(field.name) == "string" and field.name ~= "",
				("lock section %s has an unnamed field"):format(section.name)
			)
			if type(field.value) == "number" then
				lines[#lines + 1] = ("\t\t%s = %d,"):format(field.name, field.value)
			elseif type(field.value) == "string" then
				lines[#lines + 1] = ("\t\t%s = %q,"):format(field.name, field.value)
			else
				error(("lock field %s.%s is neither a number nor a string"):format(section.name, field.name), 2)
			end
		end
		lines[#lines + 1] = "\t}),"
	end
	lines[#lines + 1] = "})\n"
	return table.concat(lines, "\n")
end

return {
	discover = discover,
	groupByRequire = groupByRequire,
	workers = workers,
	literal = literal,
	selection = selection,
	lockText = lockText,
}
