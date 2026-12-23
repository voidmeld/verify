--!strict

local Attach = require "./studio-attach"
local Common = require "./studio-common"

export type Page = (offset: number, size: number) -> string
export type Observer = {
	read name: string,
	read read: string | Page,
	read context: string?,
	read install: string?,
	read at: string?,
}
export type Observation = {
	name: string,
	context: string,
	at: string?,
	status: "read" | "failed" | "skipped",
	installedAt: number?,
	readAt: number?,
	text: string?,
	detail: string?,
}
export type Execute = (datamodel: string, code: string) -> Attach.Response
export type Blocked = { detail: string, lost: boolean }
export type Set = {
	install: (late: string?) -> Blocked?,
	read: (at: string?, limit: number) -> Blocked?,
	settle: (detail: string?) -> (),
}
export type Reader = { execute: Execute, now: () -> number, pageBytes: number }

local NOT_INSTALLED = "the run ended before the observers were installed"
local CONTEXTS: { [string]: boolean } = { Client = true, Server = true }
local describe = Common.describe

local function pages(
	reader: Reader,
	context: string,
	page: Page,
	label: string,
	limit: number
): (string?, string?, Attach.Response?)
	local size, chunks, offset = reader.pageBytes, {}, 1
	while true do
		local response = reader.execute(context, page(offset, size))
		if not response.ok then
			return nil, describe(label, response), response
		end
		local text = response.text or ""
		table.insert(chunks, text)
		if #text < size then
			return table.concat(chunks), nil, nil
		end
		offset += size
		if reader.now() >= limit then
			return nil, ("%s: more pages remained after %d bytes at the deadline"):format(label, offset - 1), nil
		end
	end
end

local function plan(
	observers: { read [number]: Observer }?,
	context: string,
	sanitize: (string) -> string
): ({ Observation }?, string?)
	local records: { Observation }, names: { [string]: boolean } = {}, {}
	for i, obs in observers or {} do
		local name, where, readFn: unknown = obs.name, obs.context or context, obs.read
		if type(name) ~= "string" or name == "" then
			return nil, ("observer %d needs a name"):format(i)
		end
		local file = string.lower(sanitize(name))
		if names[file] then
			return nil, ("observer name %s is used twice, ignoring case"):format(name)
		elseif not CONTEXTS[where] then
			return nil, ("observer %s needs the context Client or Server, not %s"):format(name, tostring(where))
		elseif type(readFn) ~= "string" and type(readFn) ~= "function" then
			return nil, ("observer %s needs a read, as Luau text or a page function"):format(name)
		elseif obs.at == "" or obs.read == "" or obs.install == "" then
			return nil, ("observer %s has an empty at, read or install"):format(name)
		end
		names[file] = true
		local row: Observation = { name = name, context = where, at = obs.at, status = "skipped" }
		table.insert(records, row)
	end
	return records, nil
end

local function create(
	observers: { read [number]: Observer },
	observations: { Observation },
	reader: Reader,
	options: { context: string, warn: (string) -> () }
): Set
	local execute = reader.execute
	local ready: { [string]: boolean } = { [options.context] = true }
	local installed, waiting = #observers == 0, NOT_INSTALLED
	local settled: { [number]: boolean }, asked: { [number]: string } = {}, {}

	local function whileNotReady(i: number): string
		return if asked[i] ~= nil then " while " .. asked[i] else ""
	end

	local function fail(rec: Observation, detail: string): string
		rec.status, rec.detail = "failed", detail
		local line = ("observer %s: %s"):format(rec.name, detail)
		options.warn(line)
		return line
	end

	local function install(late: string?): Blocked?
		if installed then
			return nil
		end
		for _, rec in observations do
			if not ready[rec.context] then
				local probe = execute(rec.context, "return 'verify-observer-ready'")
				if not probe.ok then
					local detail = describe(rec.context .. " readiness", probe)
					waiting = NOT_INSTALLED .. "; last " .. detail
					return { detail = detail, lost = probe.sessionLost == true }
				end
				ready[rec.context] = true
			end
		end
		local blocked: Blocked? = nil
		for i, rec in observations do
			local code = observers[i].install
			if code == nil or settled[i] then
				continue
			elseif late ~= nil then
				settled[i] = true
				fail(rec, "install: " .. late .. whileNotReady(i))
			else
				local reply = execute(rec.context, code)
				local reason = if reply.ok
					then string.match(reply.text or "", "^%s*not_ready%f[^%w_]%s*|?%s*(.-)%s*$")
					else nil
				settled[i] = reason == nil
				if reason ~= nil then
					local why = if reason == "" then "it was not ready" else "it was not ready: " .. reason
					asked[i] = why
					blocked = blocked or { detail = ("observer %s: install: %s"):format(rec.name, why), lost = false }
				elseif reply.ok then
					rec.installedAt = reader.now()
				else
					local line = fail(rec, describe("install", reply))
					if reply.sessionLost == true then
						return { detail = line, lost = true }
					end
				end
			end
		end
		installed = blocked == nil
		return blocked
	end

	local function fetch(ctx: string, source: string | Page, limit: number): (string?, string?, Attach.Response?)
		if type(source) ~= "string" then
			return pages(reader, ctx, source, "read", limit)
		end
		local reply = execute(ctx, source)
		if not reply.ok then
			return nil, describe("read", reply), reply
		end
		local text = reply.text or ""
		if #text >= reader.pageBytes then
			return nil, ("read: %d bytes may be cut off; give read as a function of offset and size"):format(#text), nil
		end
		return text, nil, nil
	end

	local function read(at: string?, limit: number): Blocked?
		if not installed then
			return nil
		end
		for i, rec in observations do
			if rec.at ~= at or rec.status ~= "skipped" then
				continue
			end
			local ran, text, problem, refused = pcall(fetch, rec.context, observers[i].read, limit)
			if not ran then
				fail(rec, "read raised: " .. tostring(text))
			elseif text == nil then
				local line = fail(rec, problem or "read: failed")
				if refused ~= nil and refused.sessionLost == true then
					return { detail = line, lost = true }
				end
			elseif text == "" then
				fail(rec, "read: returned nothing")
			else
				rec.status, rec.text, rec.readAt = "read", text, reader.now()
			end
		end
		return nil
	end

	local function settle(cause: string?)
		for i, rec in observations do
			if rec.status == "skipped" and asked[i] ~= nil and not settled[i] then
				fail(rec, "install: the run ended" .. whileNotReady(i))
			elseif rec.status == "skipped" then
				local unread = if rec.at ~= nil
					then ("checkpoint %s did not pause"):format(rec.at)
					else "it was not read"
				local detail = cause or if installed then unread else waiting
				rec.detail = detail
				options.warn(("observer %s: %s"):format(rec.name, detail))
			end
		end
	end

	return { install = install, read = read, settle = settle }
end

return { plan = plan, create = create, pages = pages, describe = describe }
