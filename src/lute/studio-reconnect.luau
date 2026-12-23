--!strict

export type Exchange =
	{ status: "answered" | "unsent" | "unanswered", result: unknown?, detail: string?, lost: boolean? }
export type Connection = {
	callRaw: (name: string, argumentsJson: string, deadline: number, replaySafe: boolean?) -> Exchange,
	close: () -> (),
	alive: () -> boolean,
}
export type Recovering = {
	callRaw: (name: string, argumentsJson: string, deadline: number, replaySafe: boolean?) -> Exchange,
	close: () -> (),
	alive: () -> boolean,
	reset: () -> (),
}
export type Deps = { open: (deadline: number) -> Connection, now: () -> number, wait: (seconds: number) -> () }

local function wrap(initial: Connection?, deps: Deps): Recovering
	local active: Connection?, closed = initial, false
	local function drop()
		local prev = active
		active = nil
		if prev ~= nil then
			pcall(prev.close)
		end
	end
	local function finalize(last: Exchange, uncertain: boolean): Exchange
		if uncertain and last.status == "unsent" then
			return { status = "unanswered", detail = last.detail, lost = last.lost }
		end
		return last
	end
	return {
		alive = function(): boolean
			return not closed and active ~= nil and active.alive()
		end,
		close = function()
			closed = true
			drop()
		end,
		reset = drop,
		callRaw = function(name, argumentsJson, deadline, replaySafe): Exchange
			local detail = if closed
				then "Studio MCP connection is closed"
				else "Studio MCP deadline expired before " .. name
			local last: Exchange = { status = "unsent", detail = detail }
			if closed then
				return last
			end
			local uncertain = false
			for attempt = 1, 3 do
				if closed or deps.now() >= deadline then
					break
				end
				if active == nil then
					local opened, value = pcall(deps.open, deadline)
					if opened then
						if closed then
							pcall(value.close)
							break
						end
						active = value
					else
						local failed: Exchange = { status = last.status, detail = tostring(value), lost = true }
						last = failed
					end
				end
				local current = active
				if current ~= nil then
					last = current.callRaw(name, argumentsJson, deadline)
					uncertain = uncertain or last.status == "unanswered"
					if last.lost ~= true then
						return finalize(last, uncertain)
					end
					drop()
					if last.status ~= "unsent" and not replaySafe then
						return last
					end
				end
				local rem = deadline - deps.now()
				if attempt < 3 and rem > 0 then
					deps.wait(math.min(0.25 * attempt, rem))
				end
			end
			return finalize(last, uncertain)
		end,
	}
end

return { wrap = wrap }
