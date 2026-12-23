--!strict
local Every = require "./every"
local Generator = require "../core/random"

export type Delay = number | { minimum: number, maximum: number }
export type Network = { seed: number?, delaySeconds: Delay?, unreliableLoss: number? }
export type Kind = "state" | "reliable" | "unreliable"
type Message = { at: number, frame: number, order: number, rank: number, run: () -> () }
export type Lane = { send: (run: () -> ()) -> (), dropped: () -> number, close: () -> () }
type Held = { queue: { Message }, closed: boolean }
type Due = { message: Message, held: Held }
export type Courier = {
	lane: (label: string, kind: Kind, network: Network) -> Lane,
	deliver: (lanes: { Lane }) -> (),
	advance: () -> (),
	frame: () -> number,
	sent: () -> number,
}

local RANKS: { [string]: number } = { state = 0, reliable = 1, unreliable = 1 }
local WEAK_K = { __mode = "ks" }

local function compareDue(left: Due, right: Due): boolean
	local a, b = left.message, right.message
	if a.at ~= b.at then
		return a.at < b.at
	elseif a.rank ~= b.rank then
		return a.rank < b.rank
	end
	return a.order < b.order
end
local function runDue(entry: Due)
	if not entry.held.closed then
		entry.message.run()
	end
end

local function create(clock: () -> number): Courier
	local frame, sent, holdings: { [Lane]: Held } = 0, 0, {}
	setmetatable(holdings, WEAK_K)
	return {
		frame = function(): number
			return frame
		end,
		sent = function(): number
			return sent
		end,
		advance = function()
			frame += 1
		end,
		lane = function(label: string, kind: Kind, network: Network): Lane
			local delay: Delay = network.delaySeconds or 0
			local low = if type(delay) == "number" then delay else delay.minimum
			local high = if type(delay) == "number" then delay else delay.maximum
			assert(
				low >= 0 and high >= low and high < math.huge,
				"network delaySeconds must be a finite range that starts at zero or more"
			)
			local loss = network.unreliableLoss or 0
			assert(loss >= 0 and loss <= 1, "network unreliableLoss must be between zero and one")
			local generator = Generator.generator(Generator.derive(network.seed or 0, label))
			local held: Held, last, dropped = { queue = {}, closed = false }, 0, 0
			local lane: Lane = {
				send = function(run: () -> ())
					if held.closed then
						return
					end
					local wait = if high > low then low + generator.next() * (high - low) else low
					if kind == "unreliable" and loss > 0 and generator.next() < loss then
						dropped += 1
						return
					end
					local at = clock() + wait
					if kind ~= "unreliable" then
						at = math.max(at, last)
						last = at
					end
					sent += 1
					held.queue[#held.queue + 1] =
						{ at = at, frame = frame, order = sent, rank = RANKS[kind], run = run }
				end,
				dropped = function(): number
					return dropped
				end,
				close = function()
					held.closed = true
					table.clear(held.queue)
				end,
			}
			holdings[lane] = held
			return lane
		end,
		deliver = function(lanes: { Lane })
			local due: { Due }, now = {}, clock()
			for _, lane in lanes do
				local held = assert(holdings[lane], "lane belongs to another courier")
				if #held.queue == 0 then
					continue
				end
				local kept: { Message } = {}
				for _, message in held.queue do
					if message.frame < frame and message.at <= now + 1e-9 then
						due[#due + 1] = { message = message, held = held }
					else
						kept[#kept + 1] = message
					end
				end
				held.queue = kept
			end
			if #due == 0 then
				return
			end
			table.sort(due, compareDue)
			Every.run(due, runDue)
		end,
	}
end

return { create = create }
