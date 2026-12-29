--!strict
local Attach = require "./studio-attach"
local Viewport = require "./studio-viewport"
local describe = require("./studio-common").describe

type Session = {
	read execute: (string, string) -> Attach.Response,
	read play: (boolean) -> Attach.Response,
}
export type Options = { read viewport: Viewport.Viewport?, read arm: string?, read reset: string? }
export type Result = {
	stopped: boolean,
	reset: boolean,
	warnings: { string },
	detail: string?,
	status: "done" | "faulted" | "refused" | "timed_out",
}

local function new(session: Session, options: Options)
	local configured: Viewport.Viewport?, scalingMode: string? = nil, nil
	local playing, resetNeeded = false, false
	local function start(outcome: Result): boolean
		local view = options.viewport
		if view ~= nil then
			local code = Viewport.source(view)
			configured = view
			if view.scalingMode ~= nil then
				local cur = session.execute("Edit", Viewport.scaling(view))
				scalingMode = if cur.ok then Viewport.scalingMode(cur.text) else nil
				if scalingMode == nil then
					outcome.detail = if cur.ok
						then "viewport scaling mode is unknown: " .. tostring(cur.text)
						else describe("viewport scaling mode", cur)
					return false
				end
			end
			local reply = session.execute("Edit", code)
			if not reply.ok or reply.text ~= Viewport.marker(view) then
				outcome.detail = if reply.ok
					then "viewport readback mismatch: " .. tostring(reply.text)
					else describe("viewport", reply)
				return false
			end
		end
		resetNeeded = true
		if options.arm ~= nil then
			local armed = session.execute("Edit", options.arm)
			if not armed.ok then
				outcome.detail = describe("arm", armed)
				return false
			end
		end
		playing = true
		local started = session.play(true)
		if not started.ok then
			outcome.detail, playing = describe("start play", started), started.delivery == "possibly_sent"
			return false
		end

		return true
	end
	local function stop(outcome: Result)
		local function cleanup(label: string, work: () -> Attach.Response, expected: string?): boolean
			local ok, response = pcall(work)
			if ok and response.ok and (expected == nil or response.text == expected) then
				return true
			end
			local detail = if ok then describe(label, response) else label .. " raised: " .. tostring(response)
			if outcome.status == "done" then
				outcome.status, outcome.detail = "faulted", detail
			else
				table.insert(outcome.warnings, detail)
			end
			return false
		end
		outcome.stopped = not playing or cleanup("stop play", function()
			return session.play(false)
		end, nil)
		local reset, view = options.reset, configured
		outcome.reset = reset == nil
			or not resetNeeded
			or (outcome.stopped and cleanup("reset", function()
				return session.execute("Edit", reset)
			end, nil))
		if view then
			local restored = outcome.stopped
				and cleanup("viewport reset", function()
					return session.execute("Edit", Viewport.reset(view, scalingMode))
				end, "viewport-reset")
			outcome.reset = outcome.reset and restored
		end
	end
	return { start = start, stop = stop }
end
return { new = new }
