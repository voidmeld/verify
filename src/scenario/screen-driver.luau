--!strict

local Control = require "./control"
local ControlTarget = require "../core/control-target"
local Shape = require "../core/shape"
local Wait = require "../core/wait"

export type Options = {
	read target: (name: string) -> ControlTarget.Target,
	read pointer: Control.Pointer,
	read clock: Wait.Ops,
	read timeoutSeconds: number?,
	read confirmSeconds: number?,
	read pollSeconds: number?,
	read attempts: number?,
}
export type Page = { read done: boolean, read advance: string?, read signature: string }
export type PagesReason = "done" | "limit" | "timeout" | "stuck"
export type Pages = { ok: boolean, reason: PagesReason, turned: number, control: Control.Outcome? }
export type Driver = {
	shown: (name: string) -> boolean,
	await: (name: string, seconds: number?) -> boolean,
	settle: (read: () -> string, stillSeconds: number, seconds: number?) -> boolean,
	press: (name: string, confirm: () -> boolean) -> Control.Outcome,
	open: (control: string, screen: string) -> Control.Outcome,
	close: (control: string, screen: string) -> Control.Outcome,
	pages: (read: () -> Page, limit: number) -> Pages,
}

local function new(options: Options): Driver
	local clock = options.clock
	local timeout = Shape.nonnegativeNumber(options.timeoutSeconds or 10, "screen timeoutSeconds")
	local poll = Shape.nonnegativeNumber(options.pollSeconds or 0.05, "screen pollSeconds")
	assert(poll > 0, "screen pollSeconds must be positive")

	local function shown(name: string): boolean
		local seen = options.target(name).see()
		return seen ~= nil and seen.visible and seen.shown ~= nil
	end
	local function await(ready: () -> boolean, seconds: number?): boolean
		local limit = Shape.nonnegativeNumber(seconds or timeout, "screen wait seconds")
		return Wait.awaitValue(ready, limit, poll, clock, true) == true
	end
	local function press(name: string, confirm: () -> boolean): Control.Outcome
		return Control.press {
			target = options.target(name),
			pointer = options.pointer,
			timing = {
				clock = clock,
				confirm = confirm,
				timeoutSeconds = timeout,
				confirmSeconds = options.confirmSeconds,
				pollSeconds = poll,
				attempts = options.attempts,
			},
		}
	end

	return {
		shown = shown,
		await = function(name: string, seconds: number?): boolean
			return await(function(): boolean
				return shown(name)
			end, seconds)
		end,
		settle = function(read: () -> string, stillSeconds: number, seconds: number?): boolean
			Shape.nonnegativeNumber(stillSeconds, "screen stillSeconds")
			local before, since = read(), clock.now()
			return await(function(): boolean
				local layout = read()
				if layout ~= before then
					before, since = layout, clock.now()
				end
				return clock.now() - since >= stillSeconds
			end, seconds)
		end,
		press = press,
		open = function(control: string, screen: string): Control.Outcome
			return press(control, function(): boolean
				return shown(screen)
			end)
		end,
		close = function(control: string, screen: string): Control.Outcome
			return press(control, function(): boolean
				return not shown(screen)
			end)
		end,
		pages = function(read: () -> Page, limit: number): Pages
			assert(Shape.nonnegativeInteger(limit), "a page limit must be a nonnegative integer")
			local turned = 0
			while true do
				local page = read()
				await(function(): boolean
					page = read()
					return page.done or page.advance ~= nil
				end)
				if page.done then
					return { ok = true, reason = "done", turned = turned, control = nil }
				end
				local advance, signature = page.advance, page.signature
				if advance == nil then
					return { ok = false, reason = "timeout", turned = turned, control = nil }
				elseif turned >= limit then
					return { ok = false, reason = "limit", turned = turned, control = nil }
				end
				local outcome = press(advance, function(): boolean
					local after = read()
					return after.done or after.signature ~= signature
				end)
				if not outcome.ok and outcome.reason ~= "already_confirmed" then
					return { ok = false, reason = "stuck", turned = turned, control = outcome }
				end
				turned += 1
			end
		end,
	}
end

return table.freeze { new = new }
