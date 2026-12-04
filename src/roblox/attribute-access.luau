--!strict
local CallScanner = require "../checks/call-scanner"
local SourceScan = require "../checks/source-scan"
export type Hit = {
	path: string,
	line: number,
	rule: string,
	snippet: string,
}

export type Entry = {
	path: string,
	snippet: string,
	reason: string,
}

export type Carried = { names: { [string]: boolean }, constants: { [string]: boolean } }
export type Policy = {
	stringLimit: number,
	boundedCalls: { string },
	protectedReceivers: { string },
	protectedNames: { [string]: boolean },
	excludedPaths: { [string]: boolean },
}
local function configure(policy: Policy)
	local function normalize(text: string): string
		return SourceScan.normalize(text, 160)
	end

	local function mixesKinds(top: string): boolean
		return string.find(top, "%f[%w_]if%f[^%w_]") ~= nil
			or string.find(top, "%f[%w_]and%f[^%w_]") ~= nil
			or string.find(top, "%f[%w_]or%f[^%w_]") ~= nil
			or string.find(top, "..", 1, true) ~= nil
	end

	local function isProvablyBounded(expression: string): boolean
		local text = string.match(expression, "^%s*(.-)%s*$") or ""
		if text == "nil" or text == "true" or text == "false" then
			return true
		end
		if string.match(text, "^%-?%d[%d%._]*$") ~= nil or string.match(text, "^0[xX]%x+$") ~= nil then
			return true
		end
		local quoted = string.match(text, '^"(.*)"$') or string.match(text, "^'(.*)'$")
		if quoted ~= nil and string.find(quoted, '[^\\]"') == nil and string.find(text, "^'") == nil then
			return CallScanner.literalBytes(quoted) <= policy.stringLimit
		end
		if quoted ~= nil and CallScanner.skipQuoted(text, 1) == #text + 1 then
			return CallScanner.literalBytes(quoted) <= policy.stringLimit
		end
		for _, callee in policy.boundedCalls do
			if CallScanner.wholeCall(text, callee) ~= nil then
				return true
			end
		end
		local sub = CallScanner.wholeCall(text, "string.sub(")
		if sub ~= nil and #sub == 3 then
			local first = string.match(sub[2], "^%s*(.-)%s*$")
			local last = tonumber(string.match(sub[3], "^%s*(.-)%s*$") or "")
			if first == "1" and last ~= nil and last >= 0 and last <= policy.stringLimit then
				return true
			end
		end
		local mathCall = string.match(text, "^math%.%a+%(")
		if mathCall ~= nil and CallScanner.wholeCall(text, mathCall) ~= nil then
			return true
		end
		local top = CallScanner.topLevel(text)
		if mixesKinds(top) then
			return false
		end
		if string.sub(text, 1, 1) == "#" or string.match(text, "^not%s") ~= nil then
			return true
		end
		if string.find(top, "[=~<>]=") ~= nil or string.find(top, "[<>]") ~= nil then
			return true
		end
		if string.find(top, "[%+%-%*/%%%^]") ~= nil then
			return true
		end
		return false
	end

	local function receiverOf(source: string, position: number): string
		local before = string.sub(source, math.max(1, position - 80), position - 1)
		return string.match(before, "([%w_%.%[%]]+)%s*$") or ""
	end

	local function playerReceiver(receiver: string): boolean
		local last = string.lower(string.match(receiver, "([%w_]+)[%]%[]*$") or "")
		for _, word in policy.protectedReceivers do
			if string.find(last, word, 1, true) ~= nil then
				return true
			end
		end
		return false
	end

	local function carriedArgument(argument: string, carried: Carried, localConstants: { [string]: boolean }): boolean
		local text = string.match(argument, "^%s*(.-)%s*$") or ""
		local literal = string.match(text, '^"([^"]*)"$') or string.match(text, "^'([^']*)'$")
		if literal ~= nil then
			return carried.names[literal] == true
		end
		if string.match(text, "^[%w_]+$") ~= nil then
			return localConstants[text] == true
		end
		local field = string.match(text, "^[%w_]+%.([%w_]+)$")
		return field ~= nil and string.find(field, "_", 1, true) ~= nil and carried.constants[field] == true
	end

	local function carriedConstants(sources: { string }): { [string]: boolean }
		local out: { [string]: boolean } = {}
		for _, source in sources do
			for name, value in string.gmatch(source, '%f[%w_]([%w_]+)%s*=%s*"([^"\n]*)"') do
				if value ~= nil and name ~= nil and policy.protectedNames[value] then
					out[name] = true
				end
			end
		end
		return out
	end

	local function lintFile(path: string, contents: string, carried: Carried?): { Hit }
		local hits: { Hit } = {}
		if policy.excludedPaths[path] or string.match(path, "%.verify%.luau$") ~= nil then
			return hits
		end
		local readers = carried or { names = policy.protectedNames, constants = {} }
		local localConstants = carriedConstants { contents }
		for _, needle in { ":GetAttribute(", ":GetAttributeChangedSignal(" } do
			for _, call in CallScanner.findCalls(contents, needle) do
				if #call.args == 1 and carriedArgument(call.args[1], readers, localConstants) then
					table.insert(hits, {
						path = path,
						line = CallScanner.lineOf(contents, call.start),
						rule = "raw-carried-read",
						snippet = normalize(string.sub(contents, call.start, call.stop)),
					})
				end
			end
		end
		for _, call in CallScanner.findCalls(contents, ":SetAttribute(") do
			local snippet = normalize(string.sub(contents, call.start, call.stop))
			if playerReceiver(receiverOf(contents, call.start)) then
				table.insert(hits, {
					path = path,
					line = CallScanner.lineOf(contents, call.start),
					rule = "raw-player-attribute-write",
					snippet = snippet,
				})
			elseif #call.args ~= 2 then
				table.insert(hits, {
					path = path,
					line = CallScanner.lineOf(contents, call.start),
					rule = "attribute-write-shape",
					snippet = snippet,
				})
			elseif not isProvablyBounded(call.args[2]) then
				table.insert(hits, {
					path = path,
					line = CallScanner.lineOf(contents, call.start),
					rule = "unbounded-attribute-write",
					snippet = snippet,
				})
			end
		end
		for _, position in CallScanner.findReferences(contents, "SetAttribute") do
			local stop = string.find(contents, "\n", position, true) or #contents
			table.insert(hits, {
				path = path,
				line = CallScanner.lineOf(contents, position),
				rule = "raw-attribute-reference",
				snippet = normalize(string.sub(contents, position, stop)),
			})
		end
		return hits
	end

	local function hitKey(hit: Hit): string
		return hit.path .. "\0" .. hit.snippet
	end

	local function entryKey(entry: Entry): string
		return entry.path .. "\0" .. entry.snippet
	end

	local function lint(files: { string }, entries: { Entry }, read: (string) -> string): ({ Hit }, { Entry })
		local sources: { string } = {}
		for _, path in files do
			table.insert(sources, read(path))
		end
		local carried: Carried = { names = policy.protectedNames, constants = carriedConstants(sources) }
		local found: { Hit } = {}
		for index, path in files do
			for _, hit in lintFile(path, sources[index], carried) do
				table.insert(found, hit)
			end
		end
		local reconciled = SourceScan.reconcile(found, entries, hitKey, entryKey)
		local hits = reconciled.hits
		table.sort(hits, function(left: Hit, right: Hit): boolean
			if left.path ~= right.path then
				return left.path < right.path
			end
			return left.line < right.line
		end)
		return hits, reconciled.stale
	end

	local function unreasoned(entries: { Entry }): { Entry }
		local out: { Entry } = {}
		for _, entry in entries do
			local reason = string.match(entry.reason, "^%s*(.-)%s*$") or ""
			if #reason < 20 then
				table.insert(out, entry)
			end
		end
		return out
	end

	local function check(
		paths: { string },
		entries: { Entry },
		read: (string) -> string,
		report: (string) -> ()
	): number
		local missing = unreasoned(entries)
		if #missing > 0 then
			report(("check-attribute-writes: %d allowlist entry(s) carry no reason"):format(#missing))
			for _, entry in missing do
				report(("  %s %s"):format(entry.path, entry.snippet))
			end
			return 1
		end
		local hits, stale = lint(paths, entries, read)
		if #stale > 0 then
			report(("check-attribute-writes: %d allowlist entry(s) match nothing"):format(#stale))
			for _, entry in stale do
				report(("  %s %s"):format(entry.path, entry.snippet))
			end
			return 1
		end
		if #hits > 0 then
			report(("check-attribute-writes: %d attribute write(s) outside the safe writer"):format(#hits))
			for _, hit in hits do
				report(("  %s:%d [%s] %s"):format(hit.path, hit.line, hit.rule, hit.snippet))
			end
			return 1
		end
		report(("check-attribute-writes: clean (%d file(s), %d allowlisted)"):format(#paths, #entries))
		return 0
	end
	return {
		lintFile = lintFile,
		check = check,
		lint = lint,
		unreasoned = unreasoned,
		isProvablyBounded = isProvablyBounded,
		carriedConstants = carriedConstants,
	}
end
return { configure = configure }
