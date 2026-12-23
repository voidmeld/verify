--!strict
local Shape = require "../core/shape"
local Core = require "../core"

local LOGGER = "VerifyProgress"
export type Collected = { events: { Core.ProgressEvent }, rejected: number, foreign: number, first: string? }

local function bySeq(a: Core.ProgressEvent, b: Core.ProgressEvent): boolean
	return a.sequence < b.sequence
end
local function publisher(runId: string, token: string, emit: (string, unknown) -> ()): Core.RunProgress
	assert(token ~= "", "progress token must not be empty")
	return Core.progress.create(runId, function(event: Core.ProgressEvent)
		emit("step", { token = token, event = event })
	end)
end
local function collect(rows: { unknown }, token: string, runId: string): Collected
	local seen: { [number]: boolean } = {}
	local out: Collected = { events = {}, rejected = 0, foreign = 0, first = nil }
	for _, value in rows do
		if type(value) ~= "table" then
			continue
		end
		local row = Shape.record(value, "progress row")
		if row.loggerFullPath ~= LOGGER then
			continue
		end
		local ctx = if type(row.context) == "table" then Shape.record(row.context, "progress context") else nil
		if ctx == nil then
			out.rejected += 1
			out.first = out.first or "progress context is missing"
		elseif ctx.token ~= token then
			out.foreign += 1
		else
			local ok, ev = pcall(Core.progress.valid, ctx.event, runId)
			if not ok then
				out.rejected += 1
				out.first = out.first or "progress context is not a valid event of this run"
			elseif not seen[ev.sequence] then
				seen[ev.sequence] = true
				out.events[#out.events + 1] = ev
			end
		end
	end
	table.sort(out.events, bySeq)
	return out
end

local HISTORY =
	"local rows = {}\nfor _, entry in game:GetService('LogService'):GetLogHistory() do\n    if entry.loggerFullPath == 'VerifyProgress' then\n        table.insert(rows, {loggerFullPath = entry.loggerFullPath, context = entry.context})\n    end\nend\n"
local PAGE_TAIL =
	"local http = game:GetService('HttpService')\nlocal pieces, bytes = {}, 2\nfor _, row in rows do\n    local context = row.context\n    local event = if type(context) == 'table' then context.event else nil\n    local sequence = if type(event) == 'table' then event.sequence else nil\n    if type(context) ~= 'table' or (context.token == PROGRESS_TOKEN and (type(sequence) ~= 'number' or sequence > AFTER)) then\n        local encoded = http:JSONEncode(row)\n        assert(#encoded + 2 <= 32768, 'progress event exceeds the transport page limit')\n        local added = #encoded + (if #pieces > 0 then 1 else 0)\n        if bytes + added > 32768 then break end\n        table.insert(pieces, encoded)\n        bytes += added\n    end\nend\nreturn '[' .. table.concat(pieces, ',') .. ']'\n"
local read = HISTORY .. "return game:GetService('HttpService'):JSONEncode(rows)\n"
local function readPage(token: string, afterSequence: number): string
	assert(token ~= "", "progress token must not be empty")
	assert(afterSequence >= 0 and afterSequence < math.huge and afterSequence % 1 == 0, "invalid progress cursor")
	return string.format("local PROGRESS_TOKEN = %q\nlocal AFTER = %.0f\n", token, afterSequence)
		.. HISTORY
		.. PAGE_TAIL
end

return { LOGGER = LOGGER, publisher = publisher, collect = collect, read = read, readPage = readPage }
