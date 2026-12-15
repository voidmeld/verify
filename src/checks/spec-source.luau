--!strict
local fs = require "@std/fs"
export type Hit = { rule: string, detail: string }

local function scan(path: string, source: string): { Hit }
	local hits: { Hit } = {}
	local assertedSource =
		string.gsub(source, 'luau%.compile%(%s*fs%.readFileToString%(%s*"[^"\n]+%.luau"%s*%)%s*%)', "")
	if
		string.find(assertedSource, 'readFileToString%(%s*"[^"\n]+%.luau"') ~= nil
		or string.find(assertedSource, '_PATH = "[^"\n]+%.luau"') ~= nil
	then
		table.insert(hits, { rule = "source-text", detail = "a specification reads Luau source as text" })
	end
	return hits
end

local function isSpec(path: string): boolean
	return string.sub(path, -12) == ".verify.luau"
end

local function walk(path: string, found: { string })
	if fs.metadata(path).type == "file" then
		if isSpec(path) then
			table.insert(found, path)
		end
		return
	end
	for _, child in fs.listDirectory(path) do
		local full = path .. "/" .. child.name
		if child.type == "dir" then
			if child.name ~= ".lute" and child.name ~= "node_modules" then
				walk(full, found)
			end
		elseif isSpec(full) then
			table.insert(found, full)
		end
	end
end

local function count(roots: { string }): ({ [string]: number }, { [string]: { Hit } })
	local files: { string } = {}
	for _, root in roots do
		if fs.exists(root) then
			walk(root, files)
		end
	end
	local counts: { [string]: number } = {}
	local details: { [string]: { Hit } } = {}
	for _, path in files do
		local hits = scan(path, fs.readFileToString(path))
		if #hits > 0 then
			counts[path] = #hits
			details[path] = hits
		end
	end
	return counts, details
end

local function compare(counts: { [string]: number }, baseline: { [string]: number }): { string }
	local failures: { string } = {}
	for path, found in counts do
		local allowed = baseline[path] or 0
		if found > allowed then
			table.insert(failures, ("%s: %d low-value pattern(s), allowed %d"):format(path, found, allowed))
		end
	end
	table.sort(failures)
	return failures
end

type Baseline = { read read: (string) -> { [string]: number }, read write: (string, { [string]: number }) -> () }
local function check(
	args: { string },
	defaults: { string },
	path: string,
	store: Baseline,
	report: (string) -> ()
): number
	local roots: { string } = {}
	for index = 1, #args do
		if args[index] ~= "--write-baseline" then
			assert(fs.exists(args[index]), "spec-source: missing path " .. args[index])
			table.insert(roots, args[index])
		end
	end
	assert(args[1] ~= "--write-baseline" or #roots == 0, "baseline requires the complete spec corpus")
	local counts, details = count(if #roots > 0 then roots else defaults)
	local baseline = store.read(path)
	if args[1] == "--write-baseline" then
		local failures = compare(counts, baseline)
		if #failures > 0 and fs.exists(path) then
			report "spec-source: refusing to raise the allowance"
			for _, failure in failures do
				report("  " .. failure)
			end
			return 1
		end
		store.write(path, counts)
		return 0
	end
	local failures = compare(counts, baseline)
	if #failures > 0 then
		report(("spec-source: %d specification(s) use a banned pattern"):format(#failures))
		for _, failure in failures do
			report("  " .. failure)
		end
		for path, hits in details do
			if (baseline[path] or 0) < #hits then
				for _, hit in hits do
					report(("    %s [%s] %s"):format(path, hit.rule, hit.detail))
				end
			end
		end
		return 1
	end
	report "spec-source: clean"
	return 0
end
return { scan = scan, count = count, compare = compare, check = check }
