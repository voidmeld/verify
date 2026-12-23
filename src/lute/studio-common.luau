--!strict

local process = require "@std/process"
local task = require "@std/task"
local Core = require "../core"
local Wire = require "./wire"

local function describe(label: string, response: { read detail: string?, read delivery: string }): string
	return ("%s: %s (%s)"):format(label, response.detail or "failed", response.delivery)
end

local function parseRecord(text: string?): { [string]: unknown }?
	if text == nil then
		return nil
	end
	local ok, value = pcall(Wire.parse, text)
	return if ok and type(value) == "table" then Wire.record(value) else nil
end

local function positiveFinite(n: number): boolean
	return n > 0 and n < math.huge
end

local function validPlayers(n: number): boolean
	return n >= 1 and n <= 8 and n % 1 == 0
end

local function sanitize(name: string): string
	return (string.gsub(name, "[^%w_.-]", "_"))
end

local function survivorNotice(survivors: { number }): string
	return if #survivors > 0
		then ("; Studio processes survived cleanup and need a manual kill: %s"):format(table.concat(survivors, ","))
		else ""
end

local function placeName(directory: string, ext: string): string
	return ("Verify-%d-%s%s"):format(process.pid(), string.match(directory, "[^/\\]+$") or "run", ext)
end

local function fault(detail: string, timedOut: boolean?): Core.BatchOutcome
	return { status = if timedOut then "timed_out" else "faulted", detail = detail }
end

local function wait(seconds: number)
	task.wait(seconds)
end

return {
	describe = describe,
	parseRecord = parseRecord,
	positiveFinite = positiveFinite,
	validPlayers = validPlayers,
	sanitize = sanitize,
	survivorNotice = survivorNotice,
	placeName = placeName,
	fault = fault,
	wait = wait,
}
