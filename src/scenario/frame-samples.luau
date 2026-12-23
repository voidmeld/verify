--!strict

local Frames = require "./frame-timing"
type LongFrame = Frames.LongFrame

export type Channel = {
	label: string,
	samples: { number },
	phaseSamples: { [string]: { number } },
	longFrames: { LongFrame },
	longFrameDropped: number,
	heldSamples: number,
	skipNext: boolean,
}

local function newChannel(label: string, setupPhase: string): Channel
	return {
		label = label,
		samples = {},
		phaseSamples = { [setupPhase] = {} },
		longFrames = {},
		longFrameDropped = 0,
		heldSamples = 0,
		skipNext = false,
	}
end

local function observe(
	channel: Channel,
	dt: number,
	paused: boolean,
	phaseName: string,
	phaseStartedAt: number,
	startedAt: number,
	clockNow: () -> number,
	threshold: number,
	cap: number
)
	if paused or channel.skipNext then
		channel.heldSamples += 1
		channel.skipNext = false
		return
	end
	channel.samples[#channel.samples + 1] = dt
	local bucket = channel.phaseSamples[phaseName]
	if bucket == nil then
		bucket = {}
		channel.phaseSamples[phaseName] = bucket
	end
	bucket[#bucket + 1] = dt
	if dt ~= dt or dt < 0 or dt == math.huge or dt <= threshold then
		return
	end
	if #channel.longFrames >= cap then
		channel.longFrameDropped += 1
		return
	end
	local now = clockNow()
	channel.longFrames[#channel.longFrames + 1] = {
		phase = phaseName,
		phaseElapsedSec = now - phaseStartedAt,
		routeElapsedSec = now - startedAt,
		dtMs = dt * 1000,
	}
end

return { new = newChannel, observe = observe }
