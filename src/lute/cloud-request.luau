--!strict

local json = require "@std/json"
local task = require "@std/task"
local Permission = require "./authorization"
local digest = require "./hash"
local Transport = require "./transport-core"
local Wire = require "./wire"

export type Purpose = "submit" | "poll" | "logs" | "input" | "upload" | "download"
type Method = "GET" | "POST" | "PUT"
export type Authorization = Permission.Authorization
export type Place = { placeId: string, versionId: string }
export type Exchange = {
	status: "answered" | "unsent" | "unanswered",
	httpStatus: number?,
	body: string?,
	detail: string?,
}
export type Call = Place & {
	purpose: Purpose,
	method: Method,
	url: string,
	body: string?,
	digest: string,
	universeId: string,
	taskPath: string?,
}
export type Transport = (call: Call, deadline: number) -> Exchange
export type Connection = {
	universeId: string,
	request: Transport,
	authorize: (Call) -> Authorization,
	requestSeconds: number?,
	pollSeconds: number?,
	pollIntervalSeconds: number?,
	logPages: number?,
	logBytes: number?,
	now: (() -> number)?,
	sleep: ((seconds: number) -> ())?,
}
export type Config = Place & {
	conn: Connection,
	reserve: ((purpose: Purpose, deadline: number?) -> boolean)?,
	reqSec: number,
	pollSec: number,
	intSec: number,
	logPages: number,
	logBytes: number,
	now: () -> number,
	sleep: (number) -> (),
}
type Sent = { exchange: Exchange, refused: boolean, expired: boolean }

local API = "https://apis.roblox.com/cloud/v2/"

local function finiteSec(v: number?, fallback: number): number
	local s = if v == nil then fallback else v
	if not (s > 0 and s < math.huge) then
		error("Open Cloud durations must be finite and positive", 3)
	end
	return s
end
local function digits(v: unknown): boolean
	return type(v) == "string" and string.match(v, "^[1-9][0-9]*$") ~= nil
end
local function failSent(status: "unsent" | "unanswered", detail: string, refused: boolean, expired: boolean): Sent
	return { exchange = { status = status, detail = detail }, refused = refused, expired = expired }
end
local function sendOnce(c: Config, call: Call, seconds: number): Sent
	local refusal = Transport.refusal(c.conn.authorize, call)
	if refusal then
		return failSent("unsent", refusal, true, false)
	end
	local limit = c.now() + seconds
	local answer = Transport.exchange(function(): Exchange
		return c.conn.request(call, limit)
	end, function(detail): Exchange
		return { status = "unanswered", detail = detail }
	end, limit, c.now, c.sleep)
	if answer == nil then
		return failSent("unanswered", call.purpose .. " exceeded its request deadline", false, true)
	elseif type(answer) ~= "table" then
		return failSent("unanswered", "transport returned a malformed exchange", false, false)
	end
	return { exchange = answer, refused = false, expired = c.now() >= limit }
end
local function retryableStatus(purpose: Purpose, code: number?): boolean
	if code == 429 or code == 503 then
		return true
	end
	if purpose == "poll" or purpose == "logs" or purpose == "download" then
		return code == 408 or code == 500 or code == 502 or code == 504
	end
	return false
end
local function send(c: Config, call: Call, seconds: number, deadline: number?): Sent
	local reserve = c.reserve
	if not reserve then
		return sendOnce(c, call, seconds)
	end
	local delay = 1
	while true do
		if not reserve(call.purpose, deadline) then
			return failSent("unsent", "request budget expired", false, true)
		end
		local sent = sendOnce(c, call, if deadline then math.min(seconds, deadline - c.now()) else seconds)
		local ex = sent.exchange
		if ex.status ~= "answered" or not retryableStatus(call.purpose, ex.httpStatus) or delay > 16 then
			return sent
		end
		c.sleep(if deadline then math.clamp(deadline - c.now(), 0, delay) else delay)
		delay *= 2
	end
end
local function callFor(c: Config, purpose: Purpose, method: Method, url: string, body: string?, taskPath: string?): Call
	return {
		purpose = purpose,
		method = method,
		url = url,
		body = body,
		taskPath = taskPath,
		digest = digest(method .. " " .. url .. "\n" .. (body or "")),
		universeId = c.conn.universeId,
		placeId = c.placeId,
		versionId = c.versionId,
	}
end
local function okHttp(ex: Exchange): boolean
	return ex.status == "answered" and type(ex.httpStatus) == "number" and ex.httpStatus >= 200 and ex.httpStatus < 300
end
local function httpDetail(label: string, ex: Exchange): string
	return ("%s: HTTP %s %s"):format(label, tostring(ex.httpStatus), string.sub(ex.body or "", 1, 300))
end
local function decoded(ex: Exchange): { [string]: unknown }?
	local ok, v = pcall(Wire.parse, ex.body or "")
	return if ok and type(v) == "table" then Wire.record(v) else nil
end
local function inputPath(u: string, p: string): boolean
	return string.match(p, "^universes/" .. u .. "/luau%-execution%-session%-task%-binary%-inputs/[%w_%-]+$") ~= nil
end
local function transfer(c: Config, uri: unknown, bytes: string?): (string?, string?)
	if type(uri) ~= "string" or not uri:match "^https://[^/%s]+/" then
		return nil, "missing or invalid HTTPS binary transfer URI"
	end
	local call = callFor(c, if bytes then "upload" else "download", if bytes then "PUT" else "GET", uri, bytes)
	local ex = send(c, call, c.reqSec).exchange
	if not okHttp(ex) then
		return nil, ("binary %s failed (%s, HTTP %s)"):format(call.purpose, ex.status, tostring(ex.httpStatus))
	elseif bytes == nil and (ex.body == nil or #ex.body > 256 * 1024 * 1024) then
		return nil, "missing or oversized binary output"
	end
	return ex.body or "", nil
end
local function upload(c: Config, bytes: string): string
	assert(#bytes > 0 and #bytes <= 100 * 1024 * 1024, "binary input must contain 1 byte to 100 MiB")
	local u = c.conn.universeId
	local url = API .. "universes/" .. u .. "/luau-execution-session-task-binary-inputs"
	local ex = send(c, callFor(c, "input", "POST", url, json.serialize { size = #bytes }), c.reqSec).exchange
	assert(okHttp(ex), ex.detail or httpDetail("binary input", ex))
	local input = assert(decoded(ex), "invalid binary input response")
	local path = input.path
	assert(type(path) == "string" and inputPath(u, path), "invalid binary input path for universe")
	local sent, err = transfer(c, input.uploadUri, bytes)
	assert(sent, err)
	return path
end
local function configurePlace(conn: Connection, placeId: string, versionId: string): Config
	if type(conn) ~= "table" or type(conn.request) ~= "function" or type(conn.authorize) ~= "function" then
		error("Open Cloud requires caller-supplied request and authorize functions", 3)
	elseif not (digits(conn.universeId) and digits(placeId) and digits(versionId)) then
		error("Open Cloud requires exact positive-integer universeId, placeId and versionId strings", 3)
	end
	return {
		conn = conn,
		placeId = placeId,
		versionId = versionId,
		reqSec = finiteSec(conn.requestSeconds, 30),
		pollSec = finiteSec(conn.pollSeconds, 330),
		intSec = finiteSec(conn.pollIntervalSeconds, 2),
		logPages = math.floor(finiteSec(conn.logPages, 20)),
		logBytes = math.floor(finiteSec(conn.logBytes, 65536)),
		now = conn.now or os.clock,
		sleep = conn.sleep or function(s: number)
			task.wait(s)
		end,
	}
end

return {
	API = API,
	finiteSec = finiteSec,
	send = send,
	callFor = callFor,
	okHttp = okHttp,
	httpDetail = httpDetail,
	decoded = decoded,
	inputPath = inputPath,
	transfer = transfer,
	upload = upload,
	configure = configurePlace,
}
