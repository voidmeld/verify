--!strict

local Attach = require "./studio-attach"

export type Page = (offset: number, size: number) -> string
export type Observer = {
	name: string,
	read: string | Page,
	context: string?,
	install: string?,
	at: string?,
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
export type Set = {
	install: () -> Attach.Response?,
	read: (at: string?) -> (),
	settle: (detail: string?) -> (),
}

local PROBE = "return 'verify-observer-ready'"
local NOT_INSTALLED = "the run ended before the observers were installed"
local CONTEXTS: { [string]: boolean } = { Client = true, Server = true }

local function describe(label: string, response: Attach.Response): string
	return ("%s: %s (%s)"):format(label, response.detail or "failed", response.delivery)
end

local function pages(execute: Execute, context: string, page: Page, size: number, label: string): (string?, string?)
	local chunks: { string } = {}
	local offset = 1
	while true do
		local response = execute(context, page(offset, size))
		if not response.ok then
			return nil, describe(label, response)
		end
		local text = response.text or ""
		table.insert(chunks, text)
		if #text < size then
			return table.concat(chunks), nil
		end
		offset += size
	end
end

local function plan(
	observers: { Observer }?,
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
		if names[sanitize(name)] then
			return nil, ("observer name %s is used twice"):format(name)
		end
		names[sanitize(name)] = true
		local where = observer.context or context
		if not CONTEXTS[where] then
			return nil, ("observer %s needs the context Client or Server, not %s"):format(name, tostring(where))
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
	observers: { Observer },
	observations: { Observation },
	options: {
		context: string,
		execute: Execute,
		now: () -> number,
		pageBytes: number,
		warn: (string) -> (),
	}
): Set
	local execute = options.execute
	local ready: { [string]: boolean } = { [options.context] = true }
	local installed = #observers == 0
	local waiting = NOT_INSTALLED

	local function fail(record: Observation, detail: string)
		record.status, record.detail = "failed", detail
		options.warn(("observer %s: %s"):format(record.name, detail))
	end

	local function install(): Attach.Response?
		if installed then
			return nil
		end
		for _, record in observations do
			if not ready[record.context] then
				local probe = execute(record.context, PROBE)
				if not probe.ok then
					waiting = NOT_INSTALLED .. "; last " .. describe(record.context .. " readiness", probe)
					return probe
				end
				ready[record.context] = true
			end
		end
		installed = true
		for index, record in observations do
			local code = observers[index].install
			if code ~= nil then
				local reply = execute(record.context, code)
				if reply.ok then
					record.installedAt = options.now()
				else
					fail(record, describe("install", reply))
					if reply.sessionLost then
						return reply
					end
				end
			end
		end
		return nil
	end

	local function fetch(context: string, source: string | Page): (string?, string?)
		if type(source) ~= "string" then
			return pages(execute, context, source, options.pageBytes, "read")
		end
		local reply = execute(context, source)
		if not reply.ok then
			return nil, describe("read", reply)
		end
		return reply.text or "", nil
	end

	local function read(at: string?)
		if not installed then
			return
		end
		for index, record in observations do
			if record.at == at and record.status == "skipped" then
				local text, problem = fetch(record.context, observers[index].read)
				if text ~= nil then
					record.status, record.text, record.readAt = "read", text, options.now()
				else
					fail(record, problem or "read: failed")
				end
			end
		end
	end

	local function settle(cause: string?)
		for _, record in observations do
			if record.status == "skipped" then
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
