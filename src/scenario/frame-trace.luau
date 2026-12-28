--!strict

local FrameTiming = require "./frame-timing"
local Shape = require "../core/shape"

export type Options = {
	read warmFrames: number?,
	read hitchSeconds: number?,
	read snapshotSeconds: number?,
	read snapshot: (() -> string)?,
	read phase: string?,
}
export type Worst = { phase: string, at: number, seconds: number, detail: string? }
export type Reading = {
	summary: FrameTiming.Summary,
	hitches: number,
	hitchesPerMinute: number,
}
export type Report = {
	overall: Reading,
	phases: { [string]: Reading },
	worst: Worst?,
	warm: number,
	held: number,
}
export type Trace = {
	observe: (seconds: number, held: boolean?) -> (),
	phase: (name: string) -> (),
	finish: () -> Report,
}

local function new(options: Options?): Trace
	local settings: Options = options or {}
	local warmFrames = settings.warmFrames or 60
	assert(Shape.nonnegativeInteger(warmFrames), "trace warmFrames must be a nonnegative integer")
	local hitch = Shape.nonnegativeNumber(settings.hitchSeconds or 0.1, "trace hitchSeconds")
	local floor = Shape.nonnegativeNumber(settings.snapshotSeconds or 0.05, "trace snapshotSeconds")
	local phase = settings.phase or "route"
	local samples: { number }, phases: { [string]: { number } } = {}, { [phase] = {} }
	local warm, held, active, worst: Worst? = 0, 0, 0, nil

	local function read(values: { number }): Reading
		local elapsed, hitches = 0, 0
		for _, seconds in values do
			if Shape.finiteNonnegative(seconds) then
				elapsed += seconds
				hitches += if seconds > hitch then 1 else 0
			end
		end
		return {
			summary = FrameTiming.summarize(values, elapsed),
			hitches = hitches,
			hitchesPerMinute = if elapsed > 0 then hitches * 60 / elapsed else 0,
		}
	end

	return {
		observe = function(seconds: number, isHeld: boolean?)
			if isHeld == true then
				held += 1
				return
			elseif warm < warmFrames then
				warm += 1
				return
			end
			samples[#samples + 1] = seconds
			table.insert(phases[phase], seconds)
			if not Shape.finiteNonnegative(seconds) then
				return
			end
			active += seconds
			if worst == nil or seconds > worst.seconds then
				worst = {
					phase = phase,
					at = active,
					seconds = seconds,
					detail = if seconds > floor and settings.snapshot ~= nil then settings.snapshot() else nil,
				}
			end
		end,
		phase = function(name: string)
			assert(name ~= "", "a trace phase needs a name")
			phase = name
			phases[name] = phases[name] or {}
		end,
		finish = function(): Report
			local readings: { [string]: Reading } = {}
			for name, values in phases do
				readings[name] = read(values)
			end
			return { overall = read(samples), phases = readings, worst = worst, warm = warm, held = held }
		end,
	}
end

return table.freeze { new = new }
