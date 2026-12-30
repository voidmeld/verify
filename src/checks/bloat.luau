--!strict

local fs = require "@std/fs"
local luau = require "@lute/luau"
local process = require "@std/process"
local Shape = require "../core/shape"

local Bloat = {}

export type Config = { policy: string }
export type Rule = { match: string, lines: number }
export type Literals = { match: { string }, minLines: number, share: number, exempt: { string } }
export type Dates = { match: { string }, exempt: { string } }
export type Policy = {
	exclude: { string },
	files: { Rule },
	ratchets: { [string]: number },
	trees: { [string]: number },
	literals: Literals?,
	dates: Dates?,
}
export type Finding = { path: string, line: number, rule: string, detail: string }
export type Tree = { path: string, lines: number, ceiling: number }
export type Report = { findings: { Finding }, trees: { Tree }, files: number, lines: number }
export type CachedFile = { key: string, binary: boolean, lines: number, findings: { Finding } }
export type Cache = { policy: string, entries: { [string]: CachedFile } }

local MAGIC = "[%^%$%(%)%%%.%[%]%+%-%?]"
local DATE = "%f[%d](%d%d%d%d%-(%d%d)%-(%d%d))%f[%D]"

type Segment = { text: string, pattern: string? }
local compiled: { [string]: { Segment } } = {}

local function compile(glob: string): { Segment }
	local segments: { Segment } = compiled[glob] or {}
	if #segments == 0 then
		for index, text in (if glob:sub(-1) == "/" then glob .. "**" else glob):split "/" do
			local pattern = "^" .. text:gsub(MAGIC, "%%%0"):gsub("%*+", ".*") .. "$"
			segments[index] = { text = text, pattern = if text:find("*", 1, true) then pattern else nil }
		end
		compiled[glob] = segments
	end
	return segments
end

local function matchSegments(glob: { Segment }, path: { string }, g: number, p: number): boolean
	local segment = glob[g]
	if segment == nil then
		return path[p] == nil
	elseif segment.text == "**" then
		return matchSegments(glob, path, g + 1, p) or (path[p] ~= nil and matchSegments(glob, path, g, p + 1))
	elseif path[p] == nil then
		return false
	end
	local same = if segment.pattern then path[p]:match(segment.pattern) ~= nil else path[p] == segment.text
	return same and matchSegments(glob, path, g + 1, p + 1)
end

function Bloat.matches(path: string, glob: string): boolean
	return matchSegments(compile(glob), path:split "/", 1, 1)
end

local function matchesOne(path: string, globs: { string }): boolean
	for _, glob in globs do
		if Bloat.matches(path, glob) then
			return true
		end
	end
	return false
end

local function sourceLines(text: string): { string }
	local lines = text:gsub("\r\n", "\n"):split "\n"
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

local function isLiteral(value: string): boolean
	if value == "true" or value == "false" or value == "nil" then
		return true
	elseif value:match "^%-?%.?%d" then
		return tonumber((value:gsub("_", ""))) ~= nil
	end
	local plain = value:gsub("\\.", "")
	return plain:match '^"[^"]*"$' ~= nil or plain:match "^'[^']*'$" ~= nil or plain:match "^`[^`{]*`$" ~= nil
end

local function isExpanded(line: string): boolean
	local body = line:match "^%s*(.-)[,;]?%s*$" or ""
	if body == "{" or body == "}" then
		return true
	end
	local value = body:match "^[%a_][%w_]*%s*=%s*(.+)$" or body:match "^%[[^%]]+%]%s*=%s*(.+)$"
	return value ~= nil and isLiteral(value)
end

function Bloat.literalShare(text: string): number
	local expanded, total = 0, 0
	for _, line in sourceLines(text) do
		if line:find "%S" then
			total += 1
			expanded += if isExpanded(line) then 1 else 0
		end
	end
	return if total == 0 then 0 else expanded / total
end

local function datedLines(lines: { string }): { [number]: string }
	local found: { [number]: string } = {}
	local fence: string? = nil
	for index, line in lines do
		local marker = line:match "^%s*(```)" or line:match "^%s*(~~~)"
		if marker and (fence == nil or fence == marker) then
			fence = if fence then nil else marker
		elseif fence == nil then
			local prose = line:gsub("`[^`]*`", "")
			for date, month, day in prose:gmatch(DATE) do
				local m, d = tonumber(month) or 0, tonumber(day) or 0
				if m >= 1 and m <= 12 and d >= 1 and d <= 31 then
					found[index] = date
					break
				end
			end
		end
	end
	return found
end

local function encode(value: unknown, out: { string })
	if type(value) ~= "table" then
		local text = if type(value) == "number" then ("%.17g"):format(value) else tostring(value)
		table.insert(out, `{type(value)}{#text}:{text}`)
		return
	end
	local keys: { string }, entries: { [string]: unknown } = {}, {}
	for key, entry in value do
		local name = `{type(key)}:{key}`
		table.insert(keys, name)
		entries[name] = entry
	end
	table.sort(keys)
	table.insert(out, `table{#keys}:`)
	for _, name in keys do
		table.insert(out, `{#name}:{name}=`)
		encode(entries[name], out)
	end
end

function Bloat.fingerprint(policy: Policy): string
	local out: { string } = { "v1:" }
	encode(policy, out)
	return table.concat(out, ";")
end

local function sizeFinding(policy: Policy, path: string, count: number): (string?, string)
	local ceiling: number? = nil
	for _, rule in policy.files do
		if Bloat.matches(path, rule.match) then
			ceiling = rule.lines
			break
		end
	end
	local ratchet = policy.ratchets[path]
	if ratchet == nil then
		if ceiling and count > ceiling then
			return "file-ceiling", `{count} lines exceed {ceiling}; split or shorten the file`
		end
	elseif count > ratchet then
		return "ratchet-growth", `{count} lines exceed the recorded {ratchet}; remove {count - ratchet}`
	elseif ceiling and count <= ceiling then
		return "ratchet-stale", `{count} lines fit the ceiling of {ceiling}; delete the ratchet`
	elseif count < ratchet then
		return "ratchet-stale", `{count} lines are below the recorded {ratchet}; record {count}`
	end
	return nil, ""
end

local function auditFile(policy: Policy, path: string, text: string, key: string): CachedFile
	local file: CachedFile = { key = key, binary = text:find("\0", 1, true) ~= nil, lines = 0, findings = {} }
	if file.binary then
		return file
	end
	local function flag(line: number, rule: string, detail: string)
		table.insert(file.findings, { path = path, line = line, rule = rule, detail = detail })
	end
	local lines = sourceLines(text)
	file.lines = #lines
	local rule, detail = sizeFinding(policy, path, #lines)
	if rule then
		flag(1, rule, detail)
	end
	local literals, dates = policy.literals, policy.dates
	if
		literals
		and #lines >= literals.minLines
		and matchesOne(path, literals.match)
		and not matchesOne(path, literals.exempt)
	then
		local share = Bloat.literalShare(text)
		if share > literals.share then
			local measured =
				`{math.round(share * 100)}% of lines spell out table literals, over {literals.share * 100}%`
			flag(1, "literal-share", measured .. "; build rows with a typed positional constructor or codec")
		end
	end
	if dates and matchesOne(path, dates.match) and not matchesOne(path, dates.exempt) then
		local dated = datedLines(lines)
		for index = 1, #lines do
			if dated[index] then
				flag(index, "dated-entry", `{dated[index]}; state current behaviour and move history out`)
			end
		end
	end
	return file
end

function Bloat.auditCached(
	policy: Policy,
	paths: { string },
	read: (path: string) -> string,
	keyOf: ((path: string) -> string?)?,
	cache: Cache?
): (Report, Cache)
	local report: Report = { findings = {}, trees = {}, files = 0, lines = 0 }
	local function flag(path: string, line: number, rule: string, detail: string)
		table.insert(report.findings, { path = path, line = line, rule = rule, detail = detail })
	end
	local fingerprint = Bloat.fingerprint(policy)
	local prior: { [string]: CachedFile } = if cache and cache.policy == fingerprint then cache.entries else {}
	local entries: { [string]: CachedFile } = {}
	local sorted = table.clone(paths)
	table.sort(sorted)
	local counts: { [string]: number }, seen: { [string]: boolean } = {}, {}
	for _, path in sorted do
		if seen[path] or matchesOne(path, policy.exclude) then
			continue
		end
		seen[path] = true
		local key = if keyOf then keyOf(path) else nil
		local hit: CachedFile? = if key then prior[path] else nil
		local file = if hit and hit.key == key then hit else auditFile(policy, path, read(path), key or "")
		if key then
			entries[path] = file
		end
		if not file.binary then
			counts[path] = file.lines
			report.files += 1
			report.lines += file.lines
			for _, finding in file.findings do
				table.insert(report.findings, table.clone(finding))
			end
		end
	end
	for _, path in Shape.sortedKeys(policy.ratchets) do
		if counts[path] == nil then
			flag(path, 1, "ratchet-stale", "no checked file has this path; delete the ratchet")
		end
	end
	for _, prefix in Shape.sortedKeys(policy.trees) do
		local ceiling, total, members = policy.trees[prefix], 0, 0
		local folder = prefix:gsub("/+$", "") .. "/"
		for path, count in counts do
			if folder == "./" or path:sub(1, #folder) == folder then
				total += count
				members += 1
			end
		end
		table.insert(report.trees, { path = prefix, lines = total, ceiling = ceiling })
		if members == 0 then
			flag(prefix, 1, "tree-empty", "no checked file is under this tree; correct or delete the ceiling")
		elseif total > ceiling then
			flag(prefix, 1, "tree-ceiling", `{total} lines exceed {ceiling}; remove {total - ceiling} from the tree`)
		end
	end
	return report, { policy = fingerprint, entries = entries }
end

function Bloat.audit(policy: Policy, paths: { string }, read: (path: string) -> string): Report
	return (Bloat.auditCached(policy, paths, read))
end

local function fields(value: unknown, name: string, allowed: { string }): { [string]: unknown }
	assert(type(value) == "table", name .. " must be a table")
	local found: { [string]: unknown } = {}
	for key, entry in value do
		if type(key) ~= "string" or table.find(allowed, key) == nil then
			error(`{name} has unknown field {tostring(key)}; use {table.concat(allowed, ", ")}`, 0)
		end
		found[key] = entry
	end
	return found
end

local function count(value: unknown, name: string): number
	if type(value) ~= "number" or value < 0 or value % 1 ~= 0 then
		error(name .. " must be a whole number of lines", 0)
	end
	return value
end

local function list(value: unknown, name: string): { unknown }
	local found: { unknown } = {}
	if value == nil then
		return found
	elseif type(value) ~= "table" then
		error(name .. " must be a list", 0)
	end
	for key, entry in value do
		if key ~= #found + 1 then
			error(name .. " must be a list", 0)
		end
		table.insert(found, entry)
	end
	return found
end

local function globs(value: unknown, name: string): { string }
	local found: { string } = {}
	for index, entry in list(value, name) do
		if type(entry) ~= "string" or entry == "" then
			error(`{name}[{index}] must be a path or glob`, 0)
		end
		table.insert(found, entry)
	end
	return found
end

local function counts(value: unknown, name: string): { [string]: number }
	local found: { [string]: number } = {}
	if value == nil then
		return found
	elseif type(value) ~= "table" then
		error(name .. " must map paths to line counts", 0)
	end
	for path, entry in value do
		if type(path) ~= "string" or path == "" then
			error(name .. " must map paths to line counts", 0)
		end
		found[path] = count(entry, `{name}["{path}"]`)
	end
	return found
end

local function required(value: unknown, name: string): { string }
	local found = globs(value, name)
	if #found == 0 then
		error(name .. " needs at least one path or glob", 0)
	end
	return found
end

function Bloat.policy(value: unknown): Policy
	local root = fields(value, "policy", { "exclude", "files", "ratchets", "trees", "literals", "dates" })
	local policy: Policy = {
		exclude = globs(root.exclude, "exclude"),
		files = {},
		ratchets = counts(root.ratchets, "ratchets"),
		trees = counts(root.trees, "trees"),
	}
	for index, entry in list(root.files, "files") do
		local name = `files[{index}]`
		local rule = fields(entry, name, { "match", "lines" })
		if type(rule.match) ~= "string" or rule.match == "" then
			error(name .. ".match must be a path or glob", 0)
		end
		table.insert(policy.files, { match = rule.match, lines = count(rule.lines, name .. ".lines") })
	end
	if root.literals ~= nil then
		local literals = fields(root.literals, "literals", { "match", "minLines", "share", "exempt" })
		local share = literals.share
		if type(share) ~= "number" or not (share > 0 and share < 1) then
			error("literals.share must be a fraction between 0 and 1", 0)
		end
		policy.literals = {
			match = required(literals.match, "literals.match"),
			minLines = count(literals.minLines, "literals.minLines"),
			share = share,
			exempt = globs(literals.exempt, "literals.exempt"),
		}
	end
	if root.dates ~= nil then
		local dates = fields(root.dates, "dates", { "match", "exempt" })
		policy.dates = { match = required(dates.match, "dates.match"), exempt = globs(dates.exempt, "dates.exempt") }
	end
	if #policy.files == 0 and next(policy.ratchets) == nil and next(policy.trees) == nil then
		if policy.literals == nil and policy.dates == nil then
			error("policy checks nothing; set files, ratchets, trees, literals or dates", 0)
		end
	end
	return policy
end

local function load(path: string): Policy
	assert(fs.exists(path), "missing policy file")
	local value: unknown = luau.load(luau.compile(fs.readFileToString(path)), "@" .. path, {})()
	return Bloat.policy(value)
end

local function repositoryFiles(): { string }
	local listed = process.run { "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard" }
	assert(listed.ok, "could not enumerate repository files: " .. listed.stderr)
	local paths: { string } = {}
	for path in listed.stdout:gmatch "[^%z]+" do
		if fs.exists(path) and fs.type(path) == "file" then
			table.insert(paths, path)
		end
	end
	return paths
end

function Bloat.check(config: Config): ({ string }, Report?)
	local loaded, policy = pcall(load, config.policy)
	if not loaded then
		return { `{config.policy}:1: policy {tostring(policy)}` }, nil
	end
	local report = Bloat.audit(policy, repositoryFiles(), fs.readFileToString)
	local diagnostics: { string } = {}
	for _, finding in report.findings do
		table.insert(diagnostics, `{finding.path}:{finding.line}: {finding.rule} {finding.detail}`)
	end
	return diagnostics, report
end

return table.freeze(Bloat)
