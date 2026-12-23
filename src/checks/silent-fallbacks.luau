--!strict

local SourceScan = require "./source-scan"

export type Hit = { path: string, line: number, rule: string, snippet: string }
export type Entry = { path: string, rule: string, snippet: string, disposition: "authored" | "pending", reason: string }
export type Config = {
	label: string,
	displayFields: { string },
	bestEffortWords: { string },
	skipPaths: { string },
	teardownPaths: { string },
}
export type File = { path: string, contents: string }
export type Input = {
	config: Config,
	roots: { string },
	selected: boolean,
	entries: { Entry },
	paths: { string },
	read: (path: string) -> string,
}

local CONTINUATION_TAILS = { "=", ",", "(", "{", "and", "or", "not", "return", "then", "..", "==" }

local function normalize(text: string): string
	return SourceScan.normalize(text, 160)
end

local function matchesAny(path: string, patterns: { string }): boolean
	for _, pattern in patterns do
		if string.match(path, pattern) ~= nil then
			return true
		end
	end
	return false
end

local function lookupOrLiteral(text: string): boolean
	local from = 1
	while true do
		local start, stop, index = string.find(text, '%[([^%[%]]*)%]%s*or%s*"', from)
		if start == nil or stop == nil or index == nil then
			return false
		end
		from = stop + 1
		local key = string.match(index, "^%s*(.-)%s*$") or ""
		if
			key ~= ""
			and string.match(key, "^%d+$") == nil
			and string.match(string.sub(text, math.max(1, start - 16), start - 1), "args$") == nil
		then
			return true
		end
	end
end

local function discardedPcall(text: string, previous: string, words: { string }): boolean
	if string.sub(text, 1, 6) ~= "pcall(" then
		return false
	end
	for _, tail in CONTINUATION_TAILS do
		if string.sub(previous, -#tail) == tail then
			return false
		end
	end
	local lowered = string.lower(string.match(text, "^pcall%(([^,%)]*)") or "")
	for _, word in words do
		if string.find(lowered, word, 1, true) ~= nil then
			return false
		end
	end
	return true
end

local function displayEmptyFallback(text: string, fields: { [string]: boolean }): boolean
	if string.find(text, '""', 1, true) == nil then
		return false
	end
	for field in string.gmatch(text, '([%a][%w]*)%s*=%s*[^=]-%s+or%s*""') do
		if fields[field] then
			return true
		end
	end
	return false
end

local function lintFile(path: string, contents: string, config: Config): { Hit }
	local hits: { Hit } = {}
	if matchesAny(path, config.skipPaths) then
		return hits
	end
	local fields: { [string]: boolean } = {}
	for _, field in config.displayFields do
		fields[field] = true
	end
	local teardown, inBlock, lineNumber, previous = matchesAny(path, config.teardownPaths), false, 0, ""
	for raw in (contents .. "\n"):gmatch "([^\n]*)\n" do
		lineNumber += 1
		local text = string.match(raw, "^%s*(.-)%s*$") or ""
		if inBlock then
			if string.find(text, "]]", 1, true) ~= nil then
				inBlock = false
			end
		elseif string.sub(text, 1, 4) == "--[[" then
			if string.find(text, "]]", 5, true) == nil then
				inBlock = true
			end
		elseif string.sub(text, 1, 2) ~= "--" and text ~= "" then
			local snippet: string? = nil
			local function add(rule: string)
				snippet = snippet or normalize(text)
				hits[#hits + 1] = { path = path, line = lineNumber, rule = rule, snippet = assert(snippet) }
			end
			if lookupOrLiteral(text) then
				add "lookup-or-literal"
			end
			if not teardown and discardedPcall(text, previous, config.bestEffortWords) then
				add "discarded-pcall"
			end
			if displayEmptyFallback(text, fields) then
				add "display-empty-fallback"
			end
			previous = text
		end
	end
	return hits
end

local function keyOf(item: { path: string, rule: string, snippet: string }): string
	return item.path .. "\0" .. item.rule .. "\0" .. item.snippet
end

local function lint(files: { File }, entries: { Entry }, config: Config): ({ Hit }, { Entry })
	local found: { Hit } = {}
	for _, file in files do
		for _, hit in lintFile(file.path, file.contents, config) do
			found[#found + 1] = hit
		end
	end
	local reconciled = SourceScan.reconcile(found, entries, keyOf, keyOf)
	table.sort(reconciled.hits, function(a: Hit, b: Hit): boolean
		return if a.path ~= b.path then a.path < b.path elseif a.line ~= b.line then a.line < b.line else a.rule < b.rule
	end)
	return reconciled.hits, reconciled.stale
end

local function filterEntries(entries: { Entry }, keep: (Entry) -> boolean): { Entry }
	local out: { Entry } = {}
	for _, entry in entries do
		if keep(entry) then
			out[#out + 1] = entry
		end
	end
	return out
end

local function unreasoned(entries: { Entry }): { Entry }
	return filterEntries(entries, function(e)
		return #(string.match(e.reason, "^%s*(.-)%s*$") or "") < 20
			or (e.disposition ~= "authored" and e.disposition ~= "pending")
	end)
end

local function pending(entries: { Entry }): { Entry }
	return filterEntries(entries, function(e)
		return e.disposition == "pending"
	end)
end

local function selectEntries(entries: { Entry }, roots: { string }, selected: boolean): { Entry }
	return if not selected
		then entries
		else filterEntries(entries, function(e)
			return SourceScan.inRoots(e.path, roots)
		end)
end

local function check(input: Input, report: (line: string) -> ()): number
	local label = input.config.label
	local entries = selectEntries(input.entries, input.roots, input.selected)
	local function reportEntries(header: string, list: { Entry }): number
		report(header)
		for _, e in list do
			report(("  %s [%s] %s"):format(e.path, e.rule, e.snippet))
		end
		return 1
	end
	local missing = unreasoned(entries)
	if #missing > 0 then
		return reportEntries(
			("%s: %d allowlist entry(s) carry no disposition or reason"):format(label, #missing),
			missing
		)
	end
	local files: { File } = {}
	for i, path in input.paths do
		files[i] = { path = path, contents = input.read(path) }
	end
	local hits, stale = lint(files, entries, input.config)
	if #stale > 0 then
		return reportEntries(("%s: %d allowlist entry(s) match nothing"):format(label, #stale), stale)
	elseif #hits > 0 then
		report(("%s: %d silent fallback(s)"):format(label, #hits))
		for _, hit in hits do
			report(("  %s:%d [%s] %s"):format(hit.path, hit.line, hit.rule, hit.snippet))
		end
		return 1
	end
	local open = pending(entries)
	for _, e in open do
		report(("%s: pending %s [%s] %s -- %s"):format(label, e.path, e.rule, e.snippet, e.reason))
	end
	report(("%s: clean (%d root(s), %d authored, %d pending)"):format(label, #input.roots, #entries - #open, #open))
	return 0
end

local function checkRoots(
	selection: { string },
	policy: { roots: { string }, config: Config, entries: { Entry } },
	host: SourceScan.Host,
	read: (string) -> string,
	report: (string) -> ()
): number
	local roots: { string } = {}
	for i, root in selection do
		roots[i] = (root:gsub("/+$", ""))
	end
	local selected = #roots > 0
	return check({
		config = policy.config,
		roots = if selected then roots else policy.roots,
		selected = selected,
		entries = policy.entries,
		paths = SourceScan.collect(if selected then roots else policy.roots, host, "%.luau$"),
		read = read,
	}, report)
end

return {
	normalize = normalize,
	lintFile = lintFile,
	lint = lint,
	unreasoned = unreasoned,
	pending = pending,
	selectEntries = selectEntries,
	check = check,
	checkRoots = checkRoots,
}
