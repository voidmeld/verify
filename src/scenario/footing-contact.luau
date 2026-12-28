--!strict

local Metrics = require "./metrics"
local Shape = require "../core/shape"
local WalkArrival = require "./walk-arrival"

type Point3 = WalkArrival.Point3
export type Ground = { read y: number, read via: string? }
export type Gap = { id: string, gap: number, via: string?, x: number, z: number }
export type StandingOptions = { read moveStuds: number?, read minimumSamples: number? }
export type Reduction = { ok: boolean, summary: Metrics.Summary, worst: { Gap } }

local function gap(id: string, soles: { Point3 }, groundBelow: (sole: Point3) -> Ground?): Gap?
	local lowest: Gap? = nil
	for _, sole in soles do
		local ground = groundBelow(sole)
		if ground ~= nil and (lowest == nil or sole.Y - ground.y < lowest.gap) then
			lowest = { id = id, gap = sole.Y - ground.y, via = ground.via, x = sole.X, z = sole.Z }
		end
	end
	return lowest
end

local function near(first: Gap?, second: Gap, studs: number): boolean
	return first ~= nil and math.sqrt((first.x - second.x) ^ 2 + (first.z - second.z) ^ 2) <= studs
end

local function standing(rounds: { { Gap } }, options: StandingOptions?): { Gap }
	local settings: StandingOptions = options or {}
	local studs = Shape.nonnegativeNumber(settings.moveStuds or 0.3, "footing moveStuds")
	local least = Shape.positiveInteger(settings.minimumSamples, 3, "footing minimumSamples")
	local byId: { [string]: { Gap } } = {}
	for _, round in rounds do
		for _, entry in round do
			local list = byId[entry.id] or {}
			byId[entry.id] = list
			list[#list + 1] = entry
		end
	end
	local out: { Gap } = {}
	for _, id in Shape.sortedKeys(byId) do
		local list, still: { Gap } = byId[id], {}
		for index, entry in list do
			if near(list[index - 1], entry, studs) or near(list[index + 1], entry, studs) then
				still[#still + 1] = entry
			end
		end
		if #still >= least then
			table.sort(still, function(a: Gap, b: Gap): boolean
				return a.gap < b.gap
			end)
			out[#out + 1] = still[(#still + 1) // 2]
		end
	end
	return out
end

local function reduce(gaps: { Gap }, toleranceStuds: number, listed: number?): Reduction
	local count = Shape.positiveInteger(listed, 3, "footing listed")
	local sizes: { number }, ranked = {}, table.clone(gaps)
	for index, entry in gaps do
		sizes[index] = math.abs(entry.gap)
	end
	table.sort(ranked, function(a: Gap, b: Gap): boolean
		local first, second = math.abs(a.gap), math.abs(b.gap)
		return if first ~= second then first > second else a.id < b.id
	end)
	local summary = Metrics.reduce(sizes, Shape.nonnegativeNumber(toleranceStuds, "footing toleranceStuds"))
	return {
		ok = summary.count > 0 and summary.over == 0,
		summary = summary,
		worst = table.move(ranked, 1, math.min(count, #ranked), 1, {}),
	}
end

return table.freeze { gap = gap, standing = standing, reduce = reduce }
