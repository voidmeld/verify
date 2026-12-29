--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Walk = require "./walk"
local Denylist = require "./denylist"
local Policy = require "../lute/type-policy"

export type Selection = {
	root: string?,
	untracked: boolean?,
	suffixes: { string }?,
	exclude: { [string]: boolean }?,
	include: { string }?,
	exempt: { string }?,
}
export type Scan = Selection & { rules: { Denylist.Rule }, allowedLiterals: Denylist.Allowances? }
export type Boundary = {
	root: string,
	rules: { Denylist.Rule },
	exclude: string?,
	allowMissing: boolean?,
	allowEmpty: boolean?,
}

local function under(path: string, prefixes: { string }): boolean
	for _, prefix in prefixes do
		local folder = if string.sub(prefix, -1) == "/" then prefix else prefix .. "/"
		if path == prefix or string.sub(path, 1, #folder) == folder then
			return true
		end
	end
	return false
end

local function selected(config: Selection): { string }
	local suffixes: { string } = config.suffixes or { "" }
	local argv = { "git", "ls-files", "--cached", "-z" }
	if config.untracked then
		argv[#argv + 1] = "--others"
		argv[#argv + 1] = "--exclude-standard"
	end
	local root = config.root or "."
	local listed = process.run(argv, { cwd = root })
	assert(listed.ok, "could not enumerate repository files: " .. listed.stderr)
	local found: { string } = {}
	local seen: { [string]: boolean } = {}
	for path in string.gmatch(listed.stdout, "[^%z]+") do
		if
			seen[path]
			or (config.exclude and config.exclude[path])
			or (config.include and not under(path, config.include))
			or (config.exempt and under(path, config.exempt))
		then
			continue
		end
		seen[path] = true
		for _, suffix in suffixes do
			if suffix == "" or string.sub(path, -#suffix) == suffix then
				if fs.exists(root .. "/" .. path) then
					found[#found + 1] = path
				end
				break
			end
		end
	end
	table.sort(found)
	return found
end

local function eachSource(config: Selection, suffixes: { string }?, visit: (path: string, source: string) -> ())
	local selection = table.clone(config)
	selection.suffixes = suffixes or config.suffixes
	local prefix = (config.root or ".") .. "/"
	for _, path in selected(selection) do
		visit(path, fs.readFileToString(prefix .. path))
	end
end

local function leakage(config: Scan): { string }
	local findings: { string } = {}
	eachSource(config, nil, function(path, source)
		for _, finding in Denylist.scan(path, source, config.rules, config.allowedLiterals) do
			findings[#findings + 1] = finding
		end
	end)
	return findings
end

local function boundary(config: Boundary): { string }
	if not fs.exists(config.root) and config.allowMissing then
		return {}
	end
	local findings: { string } = {}
	local count = 0
	for _, file in Walk.files(config.root, { ".luau" }) do
		if config.exclude ~= nil and string.match(file.path, config.exclude) ~= nil then
			continue
		end
		count += 1
		for _, finding in Denylist.scan(file.path, file.contents, config.rules) do
			findings[#findings + 1] = finding
		end
	end
	if count == 0 and not config.allowEmpty then
		findings[#findings + 1] = config.root .. ": no source files"
	end
	return findings
end

local WEAKENED: { { find: (source: string) -> { number }, why: string } } = {
	{ find = Policy.nonStrict, why = "weakening strict checking is forbidden" },
	{ find = Policy.casts, why = "type casts are forbidden" },
	{ find = Policy.explicitAny, why = "explicit any is forbidden" },
}

local function noAny(config: Selection): { string }
	local findings: { string } = {}
	eachSource(config, { ".luau", ".lua" }, function(path, source)
		if string.match(source, "^%-%-!strict%s") == nil then
			findings[#findings + 1] = path .. ":1: maintained Luau requires --!strict"
		end
		for _, rule in WEAKENED do
			for _, line in rule.find(source) do
				findings[#findings + 1] = ("%s:%d: %s"):format(path, line, rule.why)
			end
		end
	end)
	return findings
end

local SPEC_STYLE: { { pattern: string, why: string } } = {
	{ pattern = "%f[%w_][%w_]+%s*:case%(", why = "registers a case with colon syntax; use it(...)" },
	{ pattern = "%f[%w_][%w_]+%s*:expect%(", why = "expects through a context; use expect(...)" },
	{ pattern = "%f[%w_]Test%.it%(", why = "calls Test.it in a body; declare local it once" },
	{ pattern = "%f[%w_]Test%.expect%(", why = "calls Test.expect in a body; declare local expect once" },
	{ pattern = "%f[%w_]Test%.describe%(", why = "calls Test.describe in a body; declare local describe once" },
}

local function specStyle(config: Selection): { string }
	local findings: { string } = {}
	eachSource(config, { ".verify.luau" }, function(path, source)
		for _, rule in SPEC_STYLE do
			local at = string.find(source, rule.pattern)
			if at ~= nil then
				findings[#findings + 1] = ("%s:%d: %s"):format(path, Walk.lineOf(source, at), rule.why)
			end
		end
	end)
	return findings
end

return { selected = selected, leakage = leakage, boundary = boundary, noAny = noAny, specStyle = specStyle }
