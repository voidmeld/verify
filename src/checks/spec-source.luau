--!strict

local fs = require "@std/fs"
local Walk = require "./walk"

export type Hit = { rule: string, detail: string }
type Baseline = { read read: (string) -> { [string]: number }, read write: (string, { [string]: number }) -> () }

local function scan(path: string, source: string): { Hit }
	local asserted = string.gsub(source, 'luau%.compile%(%s*fs%.readFileToString%(%s*"[^"\n]+%.luau"%s*%)%s*%)', "")
	if
		string.find(asserted, 'readFileToString%(%s*"[^"\n]+%.luau"') ~= nil
		or string.find(asserted, '_PATH = "[^"\n]+%.luau"') ~= nil
	then
		return { { rule = "source-text", detail = "a specification reads Luau source as text" } }
	end
	return {}
end

local function skipDirs(relative: string, kind: string): boolean
	if kind ~= "dir" then
		return false
	end
	local name = string.match(relative, "([^/]+)$") or relative
	return name == ".lute" or name == "node_modules"
end

local function count(roots: { string }): ({ [string]: number }, { [string]: { Hit } })
	local files: { string } = {}
	for _, root in roots do
		if not fs.exists(root) then
			continue
		elseif fs.metadata(root).type == "file" then
			if string.sub(root, -12) == ".verify.luau" then
				files[#files + 1] = root
			end
		else
			for _, path in Walk.pathsSkipping(root, { ".verify.luau" }, skipDirs) do
				files[#files + 1] = path
			end
		end
	end
	local counts: { [string]: number } = {}
	local details: { [string]: { Hit } } = {}
	for _, path in files do
		local hits = scan(path, fs.readFileToString(path))
		if #hits > 0 then
			counts[path], details[path] = #hits, hits
		end
	end
	return counts, details
end

local function compare(counts: { [string]: number }, baseline: { [string]: number }): { string }
	local failures: { string } = {}
	for path, found in counts do
		local allowed = baseline[path] or 0
		if found > allowed then
			failures[#failures + 1] = ("%s: %d low-value pattern(s), allowed %d"):format(path, found, allowed)
		end
	end
	table.sort(failures)
	return failures
end

local function check(
	args: { string },
	defaults: { string },
	path: string,
	store: Baseline,
	report: (string) -> ()
): number
	local roots: { string } = {}
	for _, arg in args do
		if arg ~= "--write-baseline" then
			assert(fs.exists(arg), "spec-source: missing path " .. arg)
			roots[#roots + 1] = arg
		end
	end
	assert(args[1] ~= "--write-baseline" or #roots == 0, "baseline requires the complete spec corpus")
	local counts, details = count(if #roots > 0 then roots else defaults)
	local baseline = store.read(path)
	local failures = compare(counts, baseline)
	if args[1] == "--write-baseline" then
		if #failures > 0 and fs.exists(path) then
			report "spec-source: refusing to raise the allowance"
			for _, failure in failures do
				report("  " .. failure)
			end
			return 1
		end
		store.write(path, counts)
		return 0
	elseif #failures > 0 then
		report(("spec-source: %d specification(s) use a banned pattern"):format(#failures))
		for _, failure in failures do
			report("  " .. failure)
		end
		for file, hits in details do
			if (baseline[file] or 0) < #hits then
				for _, hit in hits do
					report(("    %s [%s] %s"):format(file, hit.rule, hit.detail))
				end
			end
		end
		return 1
	end
	report "spec-source: clean"
	return 0
end

return { scan = scan, count = count, compare = compare, check = check }
