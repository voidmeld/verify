--!strict

local json = require "@std/json"
local Permission = require "./authorization"
local Common = require "./studio-common"
local digest = require("./studio-detached").digest
local Mcp = require "./studio-mcp"
local Reply = require "./studio-reply"
local Core = require "./transport-core"
local Wire = require "./wire"

export type StudioInfo = { id: string, name: string, file: string? }
export type Request = {
	tool: string,
	argumentsJson: string,
	fields: { [string]: unknown },
	studioId: string?,
	bytes: string,
	digest: string,
}
export type Authorization = Permission.Authorization
export type Transport = {
	call: (tool: string, argumentsJson: string, deadline: number, replaySafe: boolean?) -> Mcp.Exchange,
	close: () -> (),
	reset: (() -> ())?,
}
export type Response = {
	ok: boolean,
	delivery: "unsent" | "possibly_sent" | "answered",
	refused: boolean,
	expired: boolean,
	sessionLost: boolean?,
	detail: string?,
	result: unknown?,
	text: string?,
	artifact: Reply.Image?,
	video: Reply.Video?,
}
export type Channel = {
	transport: Transport,
	authorize: (Request) -> Authorization,
	studioId: string?,
	callSeconds: number,
	cleanupSeconds: number,
	runDeadline: number,
	now: () -> number,
}

local function connect(executable: string, directory: string): Transport
	local conn = Mcp.connect(executable, directory, math.huge)
	return {
		call = function(tool, argumentsJson, deadline, replaySafe)
			local ex = conn.callRaw(tool, argumentsJson, deadline, replaySafe)
			return if ex.lost == true
				then { status = ex.status, detail = "session_lost: " .. (ex.detail or Mcp.EXITED), lost = true }
				else ex
		end,
		close = conn.close,
		reset = conn.reset,
	}
end

local function discovered(text: string): { StudioInfo }
	local seen: { [string]: StudioInfo } = {}
	local function visit(value: unknown)
		if type(value) ~= "table" then
			return
		end
		local fields = Wire.record(value)
		local id, name, file = fields.id, fields.name, fields.file
		if type(id) == "string" and type(name) == "string" then
			seen[id] = if type(file) == "string" and file ~= ""
				then { id = id, name = file, file = file }
				else { id = id, name = name }
		end
		for _, child in value do
			visit(child)
		end
	end
	visit(Wire.parse(text))
	local studios: { StudioInfo } = {}
	for _, s in seen do
		table.insert(studios, s)
	end
	table.sort(studios, function(a: StudioInfo, b: StudioInfo)
		return a.id < b.id
	end)
	return studios
end

local function failReply(
	delivery: "unsent" | "possibly_sent" | "answered",
	detail: string,
	refused: boolean?,
	expired: boolean?,
	sessionLost: boolean?
): Response
	return {
		ok = false,
		delivery = delivery,
		refused = refused == true,
		expired = expired == true,
		sessionLost = sessionLost,
		detail = detail,
	}
end

local function unsent(detail: string, refused: boolean?, expired: boolean?): Response
	return failReply("unsent", detail, refused, expired)
end

local function send(
	channel: Channel,
	tool: string,
	argumentsJson: string,
	cleaning: boolean,
	replaySafe: boolean?
): Response
	local record = Common.parseRecord(argumentsJson)
	if record == nil then
		return unsent "request arguments are not a JSON object"
	end
	local studioId, transport = channel.studioId, channel.transport
	if tool ~= "list_roblox_studios" and (studioId == nil or record.studio_id ~= studioId) then
		return unsent "request does not target the attached Studio"
	end
	local now = channel.now()
	if not cleaning and now >= channel.runDeadline then
		return unsent("run deadline expired before " .. tool, false, true)
	end
	local limit = if cleaning
		then now + channel.cleanupSeconds
		else math.min(now + channel.callSeconds, channel.runDeadline)
	local bytes = '{"name":' .. json.serialize(tool) .. ',"arguments":' .. argumentsJson .. "}"
	local refusal = Core.refusal(channel.authorize, {
		tool = tool,
		argumentsJson = argumentsJson,
		fields = record,
		studioId = studioId,
		bytes = bytes,
		digest = digest(bytes),
	})
	if refusal then
		return unsent(refusal, true)
	end
	local ex = Core.exchange(function(): Mcp.Exchange
		return transport.call(tool, argumentsJson, limit, replaySafe)
	end, function(detail): Mcp.Exchange
		return { status = "unanswered", detail = detail }
	end, limit, channel.now, Common.wait)
	if ex == nil then
		pcall(transport.reset or transport.close)
		return failReply(
			"possibly_sent",
			tool .. " exceeded its deadline; the request may have been applied",
			false,
			true
		)
	elseif ex.status == "unsent" then
		return failReply("unsent", ex.detail or "request was not sent", false, false, ex.lost == true)
	elseif ex.status == "unanswered" then
		return failReply(
			"possibly_sent",
			(ex.detail or "no answer") .. "; the request may have been applied",
			false,
			ex.lost ~= true and channel.now() >= limit,
			ex.lost == true
		)
	elseif ex.detail ~= nil then
		return failReply("answered", ex.detail)
	end
	local parsed, text = pcall(Reply.texts, ex.result)
	local flagged = type(ex.result) == "table" and Wire.record(ex.result).isError == true
	return {
		ok = parsed and not flagged,
		delivery = "answered",
		refused = false,
		expired = false,
		detail = if not parsed then tostring(text) elseif flagged then text else nil,
		result = ex.result,
		text = if parsed then text else nil,
	}
end

return { connect = connect, discovered = discovered, send = send, unsent = unsent }
