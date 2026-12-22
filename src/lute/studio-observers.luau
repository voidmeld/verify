--!strict

local Attach = require "./studio-attach"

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

local PROBE = "return 'verify-observer-ready'"
local NOT_READY = "not_ready"
local NOT_INSTALLED = "the run ended before the observers were installed"
local CONTEXTS: { [string]: boolean } = { Client = true, Server = true }

local function unready(text: string?): (boolean, string)
	local answer = text or ""
	if answer == NOT_READY then
		return true, "it was not ready"
	elseif string.sub(answer, 1, #NOT_READY + 1) == NOT_READY .. "|" then
		return true, "it was not ready: " .. string.sub(answer, #NOT_READY + 2)
	end
	return false, ""
end

local function describe(label: string, response: Attach.Response): string
	return ("%s: %s (%s)"):format(label, response.detail or "failed", response.delivery)
end

export type Reader = { execute: Execute, now: () -> number, pageBytes: number }

local function pages(
	reader: Reader,
	context: string,
	page: Page,
	label: string,
	limit: number
): (string?, string?, Attach.Response?)
	local size = reader.pageBytes
	local chunks: { string } = {}
	local offset = 1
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
	local records: { Observation } = {}
	local names: { [string]: boolean } = {}
	for index, observer in observers or {} do
		local name = observer.name
		if type(name) ~= "string" or name == "" then
			return nil, ("observer %d needs a name"):format(index)
		end
		local file = string.lower(sanitize(name))
		if names[file] then
			return nil, ("observer name %s is used twice, ignoring case"):format(name)
		end
		names[file] = true
		local where = observer.context or context
		if not CONTEXTS[where] then
			return nil, ("observer %s needs the context Client or Server, not %s"):format(name, tostring(where))
		end
		local read: unknown = observer.read
		if type(read) ~= "string" and type(read) ~= "function" then
			return nil, ("observer %s needs a read, as Luau text or a page function"):format(name)
		end
		if observer.at == "" or observer.read == "" or observer.install == "" then
			return nil, ("observer %s has an empty at, read or install"):format(name)
		end
		local record: Observation = { name = name, context = where, at = observer.at, status = "skipped" }
		table.insert(records, record)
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
	local installed = #observers == 0
	local settled: { [number]: boolean } = {}
	local asked: { [number]: string } = {}
	local waiting = NOT_INSTALLED

	local function whileNotReady(index: number): string
		local answer: string? = asked[index]
		return if answer ~= nil then " while " .. answer else ""
	end

	local function fail(record: Observation, detail: string): string
		record.status, record.detail = "failed", detail
		local line = ("observer %s: %s"):format(record.name, detail)
		options.warn(line)
		return line
	end

	local function install(late: string?): Blocked?
		if installed then
			return nil
		end
		for _, record in observations do
			if not ready[record.context] then
				local probe = execute(record.context, PROBE)
				if not probe.ok then
					local detail = describe(record.context .. " readiness", probe)
					waiting = NOT_INSTALLED .. "; last " .. detail
					return { detail = detail, lost = probe.sessionLost == true }
				end
				ready[record.context] = true
			end
		end
		local blocked: Blocked? = nil
		for index, record in observations do
			local code = observers[index].install
			if code == nil or settled[index] then
				continue
			end
			if late ~= nil then
				settled[index] = true
				fail(record, "install: " .. late .. whileNotReady(index))
			else
				local reply = execute(record.context, code)
				local again, reason = unready(if reply.ok then reply.text else nil)
				settled[index] = not again
				if again then
					asked[index] = reason
					local detail = ("observer %s: install: %s"):format(record.name, reason)
					blocked = blocked or { detail = detail, lost = false }
				elseif reply.ok then
					record.installedAt = reader.now()
				else
					local line = fail(record, describe("install", reply))
					if reply.sessionLost == true then
						return { detail = line, lost = true }
					end
				end
			end
		end
		installed = blocked == nil
		return blocked
	end

	local function fetch(context: string, source: string | Page, limit: number): (string?, string?, Attach.Response?)
		if type(source) ~= "string" then
			return pages(reader, context, source, "read", limit)
		end
		local reply = execute(context, source)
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
		for index, record in observations do
			if record.at ~= at or record.status ~= "skipped" then
				continue
			end
			local ran, text, problem, refused = pcall(fetch, record.context, observers[index].read, limit)
			if not ran then
				fail(record, "read raised: " .. tostring(text))
			elseif text == nil then
				local line = fail(record, problem or "read: failed")
				if refused ~= nil and refused.sessionLost == true then
					return { detail = line, lost = true }
				end
			elseif text == "" then
				fail(record, "read: returned nothing")
			else
				record.status, record.text, record.readAt = "read", text, reader.now()
			end
		end
		return nil
	end

	local function settle(cause: string?)
		for index, record in observations do
			if record.status == "skipped" and asked[index] ~= nil and not settled[index] then
				fail(record, "install: the run ended" .. whileNotReady(index))
			elseif record.status == "skipped" then
				local unread = if record.at ~= nil
					then ("checkpoint %s did not pause"):format(record.at)
					else "it was not read"
				local detail = cause or if installed then unread else waiting
				record.detail = detail
				options.warn(("observer %s: %s"):format(record.name, detail))
			end
		end
	end

	return { install = install, read = read, settle = settle }
end

return { plan = plan, create = create, pages = pages, describe = describe }
