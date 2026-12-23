--!strict
local CS = require "../checks/call-scanner"
local SS = require "../checks/source-scan"

export type Hit = { path: string, line: number, rule: string, snippet: string }
export type Entry = { path: string, snippet: string, reason: string }
export type Carried = { names: { [string]: boolean }, constants: { [string]: boolean } }
export type Policy = {
	stringLimit: number,
	boundedCalls: { string },
	protectedReceivers: { string },
	protectedNames: { [string]: boolean },
	excludedPaths: { [string]: boolean },
}

local READ_NEEDLES = { ":GetAttribute(", ":GetAttributeChangedSignal(" }
local LITERALS: { [string]: boolean } = { ["nil"] = true, ["true"] = true, ["false"] = true }
local MIXED = { "%f[%w_]if%f[^%w_]", "%f[%w_]and%f[^%w_]", "%f[%w_]or%f[^%w_]" }
local function keyOf(x: { path: string, snippet: string }): string
	return x.path .. "\0" .. x.snippet
end
local function byPathLine(a: Hit, b: Hit): boolean
	return if a.path ~= b.path then a.path < b.path else a.line < b.line
end
local function trim(s: string): string
	return s:match "^%s*(.-)%s*$" or ""
end

local function configure(policy: Policy)
	local function isProvablyBounded(expr: string): boolean
		local t = trim(expr)
		if LITERALS[t] or t:match "^%-?%d[%d%._]*$" or t:match "^0[xX]%x+$" then
			return true
		end
		local q = t:match '^"(.*)"$' or t:match "^'(.*)'$"
		if q and ((not q:find '[^\\]"' and not t:find "^'") or CS.skipQuoted(t, 1) == #t + 1) then
			return CS.literalBytes(q) <= policy.stringLimit
		end
		for _, callee in policy.boundedCalls do
			if CS.wholeCall(t, callee) then
				return true
			end
		end
		local sub = CS.wholeCall(t, "string.sub(")
		if sub and #sub == 3 then
			local last = tonumber(trim(sub[3]))
			if trim(sub[2]) == "1" and last and last >= 0 and last <= policy.stringLimit then
				return true
			end
		end
		local mc = t:match "^math%.%a+%("
		if mc and CS.wholeCall(t, mc) then
			return true
		end
		local top = CS.topLevel(t)
		if top:find("..", 1, true) then
			return false
		end
		for _, pat in MIXED do
			if top:find(pat) then
				return false
			end
		end
		return t:sub(1, 1) == "#"
			or t:match "^not%s" ~= nil
			or top:find "[=~<>]=" ~= nil
			or top:find "[<>]" ~= nil
			or top:find "[%+%-%*/%%%^]" ~= nil
	end
	local function playerReceiver(src: string, pos: number): boolean
		local recv = src:sub(math.max(1, pos - 80), pos - 1):match "([%w_%.%[%]]+)%s*$" or ""
		local last = (recv:match "([%w_]+)[%]%[]*$" or ""):lower()
		for _, word in policy.protectedReceivers do
			if last:find(word, 1, true) then
				return true
			end
		end
		return false
	end
	local function carriedArgument(arg: string, carried: Carried, locals: { [string]: boolean }): boolean
		local t = trim(arg)
		local lit = t:match '^"([^"]*)"$' or t:match "^'([^']*)'$"
		if lit then
			return carried.names[lit] == true
		elseif t:match "^[%w_]+$" then
			return locals[t] == true
		end
		local field = t:match "^[%w_]+%.([%w_]+)$"
		return field ~= nil and field:find("_", 1, true) ~= nil and carried.constants[field] == true
	end
	local function carriedConstants(sources: { string }): { [string]: boolean }
		local out: { [string]: boolean } = {}
		for _, src in sources do
			for name, val in src:gmatch '%f[%w_]([%w_]+)%s*=%s*"([^"\n]*)"' do
				if val and name and policy.protectedNames[val] then
					out[name] = true
				end
			end
		end
		return out
	end
	local function lintFile(path: string, contents: string, carried: Carried?): { Hit }
		local hits: { Hit } = {}
		if policy.excludedPaths[path] or path:match "%.verify%.luau$" then
			return hits
		end
		local function add(pos: number, stop: number, rule: string)
			hits[#hits + 1] = {
				path = path,
				line = CS.lineOf(contents, pos),
				rule = rule,
				snippet = SS.normalize(contents:sub(pos, stop), 160),
			}
		end
		local readers, locals =
			carried or { names = policy.protectedNames, constants = {} }, carriedConstants { contents }
		for _, needle in READ_NEEDLES do
			for _, c in CS.findCalls(contents, needle) do
				if #c.args == 1 and carriedArgument(c.args[1], readers, locals) then
					add(c.start, c.stop, "raw-carried-read")
				end
			end
		end
		for _, c in CS.findCalls(contents, ":SetAttribute(") do
			local rule = if playerReceiver(contents, c.start)
				then "raw-player-attribute-write"
				elseif #c.args ~= 2 then "attribute-write-shape"
				elseif not isProvablyBounded(c.args[2]) then "unbounded-attribute-write"
				else nil
			if rule then
				add(c.start, c.stop, rule)
			end
		end
		for _, pos in CS.findReferences(contents, "SetAttribute") do
			add(pos, contents:find("\n", pos, true) or #contents, "raw-attribute-reference")
		end
		return hits
	end
	local function lint(files: { string }, entries: { Entry }, read: (string) -> string): ({ Hit }, { Entry })
		local sources: { string }, found: { Hit } = {}, {}
		for _, p in files do
			sources[#sources + 1] = read(p)
		end
		local carried: Carried = { names = policy.protectedNames, constants = carriedConstants(sources) }
		for i, p in files do
			for _, h in lintFile(p, sources[i], carried) do
				found[#found + 1] = h
			end
		end
		local rec = SS.reconcile(found, entries, keyOf, keyOf)
		table.sort(rec.hits, byPathLine)
		return rec.hits, rec.stale
	end
	local function unreasoned(entries: { Entry }): { Entry }
		local out: { Entry } = {}
		for _, e in entries do
			if #trim(e.reason) < 20 then
				out[#out + 1] = e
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
		local function rep(hdr: string, list: { Entry }): number
			report(hdr:format(#list))
			for _, e in list do
				report(("  %s %s"):format(e.path, e.snippet))
			end
			return 1
		end
		local missing = unreasoned(entries)
		if #missing > 0 then
			return rep("check-attribute-writes: %d allowlist entry(s) carry no reason", missing)
		end
		local hits, stale = lint(paths, entries, read)
		if #stale > 0 then
			return rep("check-attribute-writes: %d allowlist entry(s) match nothing", stale)
		elseif #hits > 0 then
			report(("check-attribute-writes: %d attribute write(s) outside the safe writer"):format(#hits))
			for _, h in hits do
				report(("  %s:%d [%s] %s"):format(h.path, h.line, h.rule, h.snippet))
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
