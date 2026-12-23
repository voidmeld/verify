--!strict

local Gate = require "../gate"

export type Shard = { index: number, count: number }
export type Weights = { producers: { [string]: number }, files: { [string]: number } }
export type Share = { files: { string }, only: { string }, load: number }
export type ProducerTime = { id: string, timed: boolean, durationMicros: number? }
export type ResultTime = { source: string?, durationMicros: number }
export type Command = {
	only: { string },
	tiers: { string },
	cases: { string },
	files: { string },
	name: string?,
	rerun: boolean,
	list: boolean,
	explain: string?,
	shard: Shard?,
	weights: string?,
	recordWeights: string?,
}
type Item = { files: { string }, producers: { string }, weight: number }

local VALUED: { [string]: boolean } = {
	["--only"] = true,
	["--tier"] = true,
	["--case"] = true,
	["--file"] = true,
	["--name"] = true,
	["--explain"] = true,
	["--shard"] = true,
	["--weights"] = true,
	["--record-weights"] = true,
}
local USAGE =
	"usage: <gate script> [--only producer]... [--tier name]... [--case id]... [--file spec]... [--name text] [--rerun] [--explain id] [--list] [--shard index/count] [--weights path] [--record-weights path]"

local function parse(args: { string }): (Command?, string?)
	local command: Command = { only = {}, tiers = {}, cases = {}, files = {}, rerun = false, list = false }
	local lists: { [string]: { string } } = {
		["--only"] = command.only,
		["--tier"] = command.tiers,
		["--case"] = command.cases,
		["--file"] = command.files,
	}
	local index = 1
	while index <= #args do
		local flag = args[index]
		if flag == "--rerun" then
			command.rerun = true
		elseif flag == "--list" then
			command.list = true
		elseif VALUED[flag] and args[index + 1] ~= nil then
			index += 1
			local value = args[index]
			local target = lists[flag]
			if target then
				target[#target + 1] = value
			elseif flag == "--shard" then
				local pos, total = string.match(value, "^(%d+)/(%d+)$")
				local slot, count = tonumber(pos), tonumber(total)
				if not slot or not count or count < 1 or slot < 1 or slot > count then
					return nil, "--shard needs index/count with 1 <= index <= count"
				end
				command.shard = { index = slot, count = count }
			elseif flag == "--weights" then
				command.weights = value
			elseif flag == "--record-weights" then
				command.recordWeights = value
			elseif flag == "--name" then
				if value == "" then
					return nil, "--name needs a nonempty text"
				end
				command.name = value
			else
				command.explain = value
			end
		else
			return nil, "unknown or incomplete argument " .. flag
		end
		index += 1
	end
	return command, nil
end

local function toSet(list: { string }): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, v in list do
		set[v] = true
	end
	return set
end

local function censusOf(declared: { string }?, locators: { string }, keptSet: { [string]: boolean }): { string }?
	if declared == nil then
		return nil
	end
	local census: { string } = {}
	for _, id in declared do
		local owner: string? = nil
		for _, locator in locators do
			if string.sub(id, 1, #locator + 2) == locator .. "::" then
				owner = locator
				break
			end
		end
		if owner == nil then
			return nil
		end
		if keptSet[owner] then
			census[#census + 1] = id
		end
	end
	return census
end

local function narrow(draft: Gate.Draft, files: { string }, only: { string }): (Gate.Draft?, string?)
	if #files == 0 then
		return draft, nil
	end
	local fileSet = toSet(files)
	local producers: { Gate.ProducerDraft } = {}
	local known: { [string]: boolean } = {}
	for _, producer in draft.producers do
		if producer.kind == "tests" and producer.locators ~= nil then
			local kept: { string } = {}
			local keptSet: { [string]: boolean } = {}
			for _, locator in producer.locators do
				known[locator] = true
				if fileSet[locator] then
					kept[#kept + 1] = locator
					keptSet[locator] = true
				end
			end
			if #kept > 0 then
				local narrowed = table.clone(producer)
				narrowed.locators = kept
				if producer.silent ~= nil then
					local silent: { string } = {}
					for _, locator in producer.silent do
						if keptSet[locator] then
							silent[#silent + 1] = locator
						end
					end
					narrowed.silent = silent
				end
				narrowed.cases = censusOf(producer.cases, producer.locators, keptSet)
				producers[#producers + 1] = narrowed
				only[#only + 1] = producer.id
			end
		else
			producers[#producers + 1] = producer
		end
	end
	for _, file in files do
		if not known[file] then
			return nil, "no spec file named " .. file
		end
	end
	local narrowed = table.clone(draft)
	narrowed.producers = producers
	return narrowed, nil
end

local function median(values: { [string]: number }, fallback: number): number
	local sorted: { number } = {}
	for _, value in values do
		sorted[#sorted + 1] = value
	end
	if #sorted == 0 then
		return fallback
	end
	table.sort(sorted)
	return sorted[(#sorted + 1) // 2]
end

local function shard(draft: Gate.Draft, slot: Shard, weights: Weights, tiers: { string }): Share
	local items: { Item } = {}
	local producerDefault, fileDefault = median(weights.producers, 1), median(weights.files, 1)
	local group: { [string]: string } = {}
	local function root(id: string): string
		local parent = group[id] or id
		if parent == id then
			return id
		end
		local top = root(parent)
		group[id] = top
		return top
	end
	local tierSet = if #tiers > 0 then toSet(tiers) else nil
	local selected: { Gate.ProducerDraft } = {}
	for _, producer in draft.producers do
		if not tierSet or producer.tier == nil or tierSet[producer.tier] then
			selected[#selected + 1] = producer
			group[producer.id] = producer.id
		end
	end
	local linked: { [string]: boolean } = {}
	for _, producer in selected do
		if group[producer.id] ~= nil then
			for _, dep in producer.after or {} do
				if group[dep] ~= nil then
					group[root(producer.id)] = root(dep)
					linked[producer.id], linked[dep] = true, true
				end
			end
		end
	end
	local byRoot: { [string]: Item } = {}
	for _, producer in selected do
		if producer.kind == "tests" and producer.locators ~= nil and not linked[producer.id] then
			for _, locator in producer.locators do
				items[#items + 1] =
					{ files = { locator }, producers = {}, weight = weights.files[locator] or fileDefault }
			end
		else
			local top = root(producer.id)
			local item = byRoot[top]
			if item == nil then
				item = { files = {}, producers = {}, weight = 0 }
				byRoot[top] = item
				items[#items + 1] = item
			end
			if producer.kind == "tests" and producer.locators ~= nil then
				for _, locator in producer.locators do
					item.files[#item.files + 1] = locator
					item.weight += weights.files[locator] or fileDefault
				end
			else
				item.producers[#item.producers + 1] = producer.id
				item.weight += weights.producers[producer.id] or producerDefault
			end
		end
	end
	table.sort(items, function(left: Item, right: Item): boolean
		return if left.weight ~= right.weight
			then left.weight > right.weight
			else (left.files[1] or left.producers[1] or "") < (right.files[1] or right.producers[1] or "")
	end)
	local loads: { number } = table.create(slot.count, 0)
	local share: Share = { files = {}, only = {}, load = 0 }
	for _, item in items do
		local lightest = 1
		for index = 2, slot.count do
			if loads[index] < loads[lightest] then
				lightest = index
			end
		end
		loads[lightest] += item.weight
		if lightest == slot.index then
			share.load += item.weight
			for _, file in item.files do
				share.files[#share.files + 1] = file
			end
			for _, id in item.producers do
				share.only[#share.only + 1] = id
			end
		end
	end
	return share
end

local function tenths(micros: number): number
	return math.floor(micros / 1e5 + 0.5) / 10
end

local function measured(previous: Weights, producerTimes: { ProducerTime }, resultTimes: { ResultTime }): Weights
	local producers, files = table.clone(previous.producers), table.clone(previous.files)
	for _, record in producerTimes do
		if record.timed and record.durationMicros ~= nil then
			producers[record.id] = tenths(record.durationMicros)
		end
	end
	local totals: { [string]: number } = {}
	for _, result in resultTimes do
		local source = result.source
		if source ~= nil and string.find(source, "/", 1, true) ~= nil then
			totals[source] = (totals[source] or 0) + result.durationMicros
		end
	end
	for source, micros in totals do
		files[source] = tenths(micros)
	end
	return { producers = producers, files = files }
end

return { USAGE = USAGE, parse = parse, narrow = narrow, shard = shard, measured = measured }
