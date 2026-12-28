--!strict

local Paths = require "../core/path"
local Random = require "../core/random"
local Schema = require "./schema"
local Services = require "./services"

export type Shot = { read frame: string, read file: string }
export type Item = { read id: string, read answer: string, read prefix: string?, read shots: { Shot } }
export type Lineup = { read name: string, read prompt: { string }, read items: { Item } }
export type Frames = { read [string]: { read [string]: string } }
export type Options = { read seed: number, read frames: Frames }
export type File = { path: string, contents: string?, copyFrom: string? }
export type Entry = { code: string, id: string, answer: string }
export type Key = { lineup: string, seed: number, entries: { Entry } }
export type Packet = { files: { File }, key: Key }
export type Quorum = { read reviewers: number, read agree: number }
export type Tally = { code: string, id: string, right: number, total: number }
export type Grade = { ok: boolean, tallies: { Tally }, faults: { string } }

local CODES = 4096

local function shuffle<T>(items: { T }, seed: number): { T }
	local out, random = table.clone(items), Random.generator(seed)
	for index = #out, 2, -1 do
		local pick = random.integer(1, index)
		out[index], out[pick] = out[pick], out[index]
	end
	return out
end

local function assign(lineup: Lineup, seed: number): { [string]: string }
	local random = Random.generator(Random.derive(seed, lineup.name))
	local used: { [string]: boolean }, codes: { [string]: string } = {}, {}
	for _, item in shuffle(lineup.items, seed) do
		local code
		repeat
			code = ("%s%03x"):format(item.prefix or "", random.integer(0, CODES - 1))
		until not used[code]
		used[code], codes[item.id] = true, code
	end
	return codes
end

local function build(lineup: Lineup, options: Options): Packet
	Schema.identifier(lineup.name, "lineup.name")
	assert(#lineup.items >= 2, "a blind lineup needs at least two items")
	assert(#lineup.items <= CODES // 4, "a blind lineup has too many items for its codes")
	local views = Schema.sortedKeys(options.frames)
	assert(#views > 0, "a blind lineup needs at least one view")
	local seen: { [string]: boolean } = {}
	for _, item in lineup.items do
		Schema.uniqueKey(seen, Schema.text(item.id, "item.id"), "lineup.items")
		Schema.text(item.answer, item.id .. ".answer")
		assert(#item.shots > 0, item.id .. " has no shot")
		assert(
			string.match(item.prefix or "", "^[%w%-]*$") ~= nil,
			item.id .. " has a prefix with other characters than letters, digits and -"
		)
	end
	local codes = assign(lineup, options.seed)
	local entries: { Entry }, answers: { string } = {}, {}
	for index, item in lineup.items do
		entries[index] = { code = codes[item.id], id = item.id, answer = item.answer }
		answers[index] = ('  "%s": ""'):format(codes[item.id])
	end
	table.sort(entries, function(a: Entry, b: Entry): boolean
		return a.code < b.code
	end)
	table.sort(answers)
	local files: { File } = {}
	local shapes: { [string]: string } = {}
	for _, item in lineup.items do
		local shape: { string } = {}
		for _, view in views do
			Schema.identifier(view, "view")
			for _, shot in item.shots do
				local file = Schema.identifier(shot.file, item.id .. " shot file")
				local source = options.frames[view][shot.frame]
				if source == nil then
					error(("the view %s has no frame %s"):format(view, shot.frame), 0)
				end
				local name = file .. "." .. string.lower(string.match(source, "%.(%w+)$") or "bin")
				shape[#shape + 1] = view .. "/" .. name
				files[#files + 1] = { path = ("%s/%s/%s"):format(view, codes[item.id], name), copyFrom = source }
			end
		end
		local prefix, signature = item.prefix or "", table.concat(shape, "\n")
		if shapes[prefix] ~= nil and shapes[prefix] ~= signature then
			error(item.id .. " has other shot files than its group, which would give it away", 0)
		end
		shapes[prefix] = signature
	end
	table.sort(files, function(a: File, b: File): boolean
		return a.path < b.path
	end)
	for index = 2, #files do
		assert(files[index].path ~= files[index - 1].path, "two shots share the packet file " .. files[index].path)
	end
	table.insert(files, 1, {
		path = "prompt.md",
		contents = ("%s\n\n```json\n{\n%s\n}\n```\n"):format(
			table.concat(lineup.prompt, "\n"),
			table.concat(answers, ",\n")
		),
	})
	return { files = files, key = { lineup = lineup.name, seed = options.seed, entries = entries } }
end

local function write(
	root: string,
	keyPath: string,
	packet: Packet,
	files: Services.Files,
	encode: (value: unknown) -> string
)
	local base = Paths.collapse(Paths.normalize(root))
	local target = Paths.collapse(Paths.normalize(keyPath))
	assert(string.sub(target, 1, #base + 1) ~= base .. "/", "the answer key must stay outside the packet")
	assert(not files.exists(root), "the packet directory already exists: " .. root)
	for _, file in packet.files do
		local path = Paths.join(root, file.path)
		files.makeDirectory(Paths.parent(path))
		if file.copyFrom ~= nil then
			files.copy(file.copyFrom, path)
		else
			files.write(path, file.contents or "")
		end
	end
	files.makeDirectory(Paths.parent(keyPath))
	files.write(keyPath, encode(packet.key))
end

local function decodeKey(value: unknown): Key
	local raw = Schema.record(value, "packet key")
	return {
		lineup = Schema.text(raw.lineup, "packet key.lineup"),
		seed = Schema.number(raw.seed, "packet key.seed"),
		entries = Schema.each(raw.entries, "packet key.entries", nil, function(entry, label): Entry
			return {
				code = Schema.text(entry.code, label .. ".code"),
				id = Schema.text(entry.id, label .. ".id"),
				answer = Schema.text(entry.answer, label .. ".answer"),
			}
		end),
	}
end

local function plain(text: string): string
	return string.lower(string.match(text, "^%s*(.-)%s*$") or text)
end

local function grade(key: Key, reviews: { { [string]: string } }, quorum: Quorum): Grade
	assert(quorum.reviewers >= 1 and quorum.reviewers % 1 == 0, "a quorum needs a positive whole number of reviewers")
	assert(quorum.agree > 0 and quorum.agree <= 1, "a quorum agree share must lie above 0 and at most 1")
	local result: Grade = { ok = false, tallies = {}, faults = {} }
	if #reviews < quorum.reviewers then
		result.faults[1] = ("%d of %d reviewers answered"):format(#reviews, quorum.reviewers)
	end
	if #key.entries == 0 then
		result.faults[#result.faults + 1] = "the key holds no entry"
	end
	for _, entry in key.entries do
		local right = 0
		for _, review in reviews do
			local given = review[entry.code]
			right += if given ~= nil and plain(given) == plain(entry.answer) then 1 else 0
		end
		result.tallies[#result.tallies + 1] = { code = entry.code, id = entry.id, right = right, total = #reviews }
		if right < math.max(1, quorum.agree * #reviews - 1e-9) then
			result.faults[#result.faults + 1] = ("%s was told apart by %d of %d reviewers"):format(
				entry.id,
				right,
				#reviews
			)
		end
	end
	result.ok = #result.faults == 0
	return result
end

return table.freeze { shuffle = shuffle, build = build, write = write, decodeKey = decodeKey, grade = grade }
