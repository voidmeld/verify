--!strict

local fs = require "@std/fs"

export type File = { path: string, contents: string }
export type Skip = (relative: string, kind: string) -> boolean

local function collectPaths(root: string, relRoot: string, suffixes: { string }, skip: Skip?, found: { string })
	local names: { string } = {}
	local kinds: { [string]: string } = {}
	for _, entry in fs.listDirectory(root) do
		names[#names + 1] = entry.name
		kinds[entry.name] = entry.type
	end
	table.sort(names)
	for _, name in names do
		local child = root .. "/" .. name
		local relative = if relRoot == "" then name else relRoot .. "/" .. name
		local kind = kinds[name]
		if skip ~= nil and skip(relative, kind) then
			continue
		elseif kind == "dir" then
			collectPaths(child, relative, suffixes, skip, found)
		else
			for _, suffix in suffixes do
				if suffix == "" or string.sub(name, -#suffix) == suffix then
					found[#found + 1] = child
					break
				end
			end
		end
	end
end

local function paths(root: string, suffixes: { string }, found: { string }?): { string }
	local collected = found or {}
	if fs.exists(root) then
		collectPaths(root, "", suffixes, nil, collected)
	end
	return collected
end

local function pathsSkipping(root: string, suffixes: { string }, skip: Skip): { string }
	local collected: { string } = {}
	if fs.exists(root) then
		collectPaths(root, "", suffixes, skip, collected)
	end
	return collected
end

local function readAll(list: { string }): { File }
	local collected: { File } = {}
	for i, path in list do
		collected[i] = { path = path, contents = fs.readFileToString(path) }
	end
	return collected
end

local function files(root: string, suffixes: { string }): { File }
	return readAll(paths(root, suffixes))
end

local function filesSkipping(root: string, suffixes: { string }, skip: Skip): { File }
	return readAll(pathsSkipping(root, suffixes, skip))
end

local function lineOf(contents: string, offset: number): number
	local line, cursor = 1, 1
	while cursor < offset do
		local found = string.find(contents, "\n", cursor, true)
		if found == nil or found >= offset then
			break
		end
		line += 1
		cursor = found + 1
	end
	return line
end

return { paths = paths, pathsSkipping = pathsSkipping, files = files, filesSkipping = filesSkipping, lineOf = lineOf }
