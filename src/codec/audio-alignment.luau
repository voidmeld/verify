--!strict

export type Audio = { read samples: buffer, read count: number, read rate: number }
export type Span = { read at: number, read seconds: number }
export type Fingerprint = { spectrum: { number }, envelope: { number } }
export type AlignOptions = {
	read reach: number,
	read step: number?,
	read before: number?,
	read after: number?,
}
export type Alignment = { shift: number, rise: number, heard: number }

local BANDS = { 200, 500, 1200, 3000 }
local SLICES = 8
local FLOOR = 1e-6
local LEAST_SAMPLES = 9
local EDGE_SECONDS = 0.005

local function pcm(bytes: string, rate: number): Audio
	assert(rate >= 1 and rate < math.huge and rate % 1 == 0, "an audio rate must be a positive integer")
	assert(#bytes > 0 and #bytes % 2 == 0, "mono 16-bit samples need an even, nonzero byte count")
	return { samples = buffer.fromstring(bytes), count = #bytes // 2, rate = rate }
end

local function sample(audio: Audio, index: number): number
	return buffer.readi16(audio.samples, index * 2) / 32768
end

local function level(audio: Audio, from: number, to: number): number?
	local first = math.max(0, math.floor(from * audio.rate))
	local last = math.min(audio.count, math.floor(to * audio.rate)) - 1
	if last - first + 1 < LEAST_SAMPLES then
		return nil
	end
	local sum = 0
	for index = first, last do
		sum += sample(audio, index) ^ 2
	end
	return 20 * math.log10(math.max(math.sqrt(sum / (last - first + 1)), FLOOR))
end

local function margin(audio: Audio, event: Span): number?
	local cue = level(audio, event.at, event.at + event.seconds)
	local bed = level(audio, event.at - math.max(0.15, event.seconds), event.at - 0.01)
	return if cue ~= nil and bed ~= nil then cue - bed else nil
end

local function shares(values: { number }): { number }
	local total = FLOOR
	for _, value in values do
		total += value
	end
	local out: { number } = {}
	for index, value in values do
		out[index] = 10 * math.log10(math.max(value / total, 1e-4))
	end
	return out
end

local function fingerprint(audio: Audio, event: Span): Fingerprint?
	local first = math.max(0, math.floor(event.at * audio.rate))
	local count = math.min(audio.count, math.floor((event.at + event.seconds) * audio.rate)) - first
	if count < LEAST_SAMPLES then
		return nil
	end
	local low, energy = table.create(#BANDS, 0), table.create(#BANDS + 1, 0)
	local envelope = table.create(SLICES, 0)
	local gains: { number } = {}
	for band, hertz in BANDS do
		gains[band] = 1 - math.exp(-2 * math.pi * hertz / audio.rate)
	end
	for index = 0, count - 1 do
		local value, below = sample(audio, first + index), 0
		for band, gain in gains do
			low[band] += gain * (value - low[band])
			energy[band] += (low[band] - below) ^ 2
			below = low[band]
		end
		energy[#BANDS + 1] += (value - below) ^ 2
		envelope[index * SLICES // count + 1] += value ^ 2
	end
	return { spectrum = shares(energy), envelope = shares(envelope) }
end

local function apart(first: { number }, second: { number }): number
	local sum = 0
	for index, value in first do
		sum += math.abs(value - second[index])
	end
	return sum / #first
end

local function separation(first: Fingerprint, second: Fingerprint): number
	return math.max(apart(first.spectrum, second.spectrum), apart(first.envelope, second.envelope))
end

local function align(audio: Audio, onsets: { number }, options: AlignOptions): Alignment?
	local step, before, after = options.step or 0.02, options.before or 0.1, options.after or 0.08
	assert(options.reach >= 0 and options.reach < math.huge, "an alignment reach must be finite and nonnegative")
	assert(step > 0 and before > EDGE_SECONDS and after > 0, "alignment windows must be positive")
	local best: Alignment? = nil
	local steps = math.floor(options.reach / step + 1e-9)
	for index = -steps, steps do
		local shift, rise, heard = index * step, 0, 0
		for _, onset in onsets do
			local at = onset + shift
			local quiet, loud = level(audio, at - before, at - EDGE_SECONDS), level(audio, at, at + after)
			if quiet ~= nil and loud ~= nil then
				rise += loud - quiet
				heard += 1
			end
		end
		if heard > 0 and heard * 2 >= #onsets then
			local mean = rise / heard
			if best == nil or mean > best.rise then
				best = { shift = shift, rise = mean, heard = heard }
			end
		end
	end
	return best
end

return table.freeze {
	pcm = pcm,
	level = level,
	margin = margin,
	fingerprint = fingerprint,
	separation = separation,
	align = align,
}
