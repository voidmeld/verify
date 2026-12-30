--!strict

local fs = require "@std/fs"
local Path = require "@std/path"
local Metrics = require "../roblox/text-metrics"
local Datatypes = require "../roblox/datatypes"
local json = require "@std/json"
local Values = require "../roblox/ui-values"
local Archive = require "./text-metrics-archive"

local function numbers(value: json.Value): { number }
	local result: { number } = {}
	for index, entry in assert(json.asArray(value)) do
		result[index] = if type(entry) == "number" then entry else Values.number(entry)
	end
	return result
end

local function lazyRows(entries: json.Array, columns: Archive.Columns): { Metrics.Row }
	local function row(field: string, size: number): { number }
		local list = columns[field]
		local values: { number } = table.create(#list, 0)
		for index, column in list do
			local entry = column[size]
			values[index] = if type(entry) == "number" then entry else Values.number(entry)
		end
		return values
	end
	local rows: { Metrics.Row } = {}
	setmetatable(rows, {
		__index = function(_: unknown, size: number): Metrics.Row?
			local entry = entries[size]
			if entry == nil then
				return nil
			end
			local made: Metrics.Row = {
				advances = row("advances", size),
				adjustments = row("adjustments", size),
				height = Values.number(assert(json.asObject(entry)).height),
			}
			rawset(rows, size, made)
			return made
		end,
	})
	return rows
end

local function decode(source: string | json.Object, columns: Archive.Columns?): (Metrics.Face, string)
	local root = if type(source) == "string" then assert(json.asObject(json.deserialize(source))) else source
	local tokens: { string } = {}
	for _, entry in assert(json.asArray(root.tokens)) do
		table.insert(tokens, Values.string(entry))
	end
	local pairs: { { number } } = {}
	for _, entry in assert(json.asArray(root.pairs)) do
		local pair = numbers(entry)
		assert(#pair == 2, "a kerned pair in the text metrics needs two tokens")
		for _, index in pair do
			assert(
				index % 1 == 0 and index >= 1 and index <= #tokens,
				"a kerned pair in the text metrics names an unknown token"
			)
		end
		table.insert(pairs, pair)
	end
	local entries = assert(json.asArray(root.sizes))
	assert(#entries == 100, `the text metrics need 100 sizes and hold {#entries}`)
	local sizes: { Metrics.Row } = {}
	if columns then
		assert(
			#columns.advances == #tokens and #columns.adjustments == #pairs,
			"a size in the text metrics needs one advance for each token and one adjustment for each pair"
		)
		sizes = lazyRows(entries, columns)
	end
	for _, entry in if columns then {} else entries do
		local row = assert(json.asObject(entry))
		local advances, adjustments = numbers(row.advances), numbers(row.adjustments)
		assert(
			#advances == #tokens and #adjustments == #pairs,
			"a size in the text metrics needs one advance for each token and one adjustment for each pair"
		)
		table.insert(sizes, { advances = advances, adjustments = adjustments, height = Values.number(row.height) })
	end
	local key = Values.string(root.family) .. "/" .. Values.string(root.weight) .. "/" .. Values.string(root.style)
	local swapped: { string } = {}
	for _, entry in json.asArray(root.swapped) or {} do
		table.insert(swapped, Values.string(entry))
	end
	return { tokens = tokens, pairs = pairs, sizes = sizes, unit = Values.number(root.unit), swapped = swapped }, key
end

local DIRECTORY = Path.format(Path.join(Path.dirname(Path.resolve(debug.info(1, "s"))), "fixtures/text"))
local faces: { [string]: Metrics.Face } = {}
local models: { [string]: Metrics.Model } = {}
local sources: { [string]: Archive.Reader }? = nil

local function preload()
	if sources then
		return
	end
	sources = Archive.openColumns(fs.readFileToString(`{DIRECTORY}/metrics.bin`))
end

local function faceOf(family: string, weight: string, style: string): Metrics.Face
	local key = `{family}/{weight}/{style}`
	local loaded = faces[key]
	if loaded then
		return loaded
	end
	local name = family:match "^rbxasset://fonts/families/(%w+)%.json$"
	local source = if name and sources then sources[`{name}-{weight}-{style}`] else nil
	if source == nil then
		error("unsupported_text_metrics: font " .. key, 0)
	end
	local face = decode(source(true))
	faces[key] = face
	return face
end

local function load(family: string, weights: { string }, style: string): Metrics.Model
	local key = `{family}/{table.concat(weights, "+")}/{style}`
	local loaded = models[key]
	if loaded then
		return loaded
	end
	local chosen: { Metrics.Face } = {}
	for index, weight in weights do
		chosen[index] = faceOf(family, weight, style)
	end
	local model = Metrics.create(table.unpack(chosen))
	models[key] = model
	return model
end

local ENTITIES: { [string]: string } = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }
local function unescape(text: string): string
	return (
		string.gsub(text, "&(#?%w+);", function(name: string): string
			local code = tonumber(string.match(name, "^#(%d+)$")) or tonumber(string.match(name, "^#x(%x+)$") or "", 16)
			return ENTITIES[name] or (if code ~= nil then utf8.char(code) else `&{name};`)
		end)
	)
end
local WEIGHTS: { [string]: string } = {}
for index, name in { "Thin", "ExtraLight", "Light", "Regular", "Medium", "SemiBold", "Bold", "ExtraBold", "Heavy" } do
	WEIGHTS[string.lower(name)] = name
	WEIGHTS[tostring(index * 100)] = name
end
local REFUSED: { [string]: boolean } = { i = true, sc = true, smallcaps = true }
local REFUSED_FONT: { [string]: boolean } = { face = true, family = true, size = true }

type Tag = { name: string, attributes: { [string]: string }, closing: boolean, empty: boolean, stop: number }
type Piece = { text: string, weight: string, format: string }

local function tagAt(text: string, first: number): Tag?
	local _, cursor, closing, name = string.find(text, "^<(/?)(%a+)", first)
	if cursor == nil then
		return nil
	end
	local attributes: { [string]: string } = {}
	while true do
		local _, last, key, _, value = string.find(text, "^%s+(%a+)%s*=%s*([\"'])(.-)%2", cursor + 1)
		if last == nil then
			break
		end
		attributes[key or ""] = value or ""
		cursor = last
	end
	local _, stop, empty = string.find(text, "^%s*(/?)>", cursor + 1)
	if stop == nil then
		return nil
	end
	return { name = name or "", attributes = attributes, closing = closing == "/", empty = empty == "/", stop = stop }
end

local function isColor(value: string): boolean
	local red, green, blue = string.match(value, "^rgb%(%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*%)$")
	if red ~= nil then
		return math.max(tonumber(red) or 0, tonumber(green) or 0, tonumber(blue) or 0) <= 255
	end
	return string.find(value, "^#%x%x%x$") ~= nil or string.find(value, "^#%x%x%x%x%x%x$") ~= nil
end
local function isNumber(value: string): boolean
	return tonumber(value) ~= nil
end
local ATTRIBUTES: { [string]: (value: string) -> boolean } = {
	color = isColor,
	transparency = isNumber,
	thickness = isNumber,
	weight = function(value: string): boolean
		return WEIGHTS[string.lower(value)] ~= nil
	end,
	joins = function(value: string): boolean
		return value == "round" or value == "bevel" or value == "miter"
	end,
}

local function pieces(text: string, weight: string): { Piece }?
	local result: { Piece } = {}
	local open: { { name: string, weight: string, format: string } } = {}
	local upper = 0
	local refusal: string? = nil
	local cursor = 1
	local function append(chunk: string)
		if chunk ~= "" then
			local current, last = open[#open], result[#result]
			local format = if current ~= nil then current.format else ""
			local shown = if upper > 0 then string.upper(chunk) else chunk
			if last ~= nil and last.format == format then
				last.text ..= shown
				return
			end
			table.insert(result, {
				text = shown,
				weight = if current ~= nil then current.weight else weight,
				format = format,
			})
		end
	end
	while true do
		local first = string.find(text, "<", cursor, true)
		append(unescape(string.sub(text, cursor, if first ~= nil then first - 1 else #text)))
		if first == nil then
			break
		end
		local _, comment = string.find(text, "^<!%-%-.-%-%->", first)
		if comment ~= nil then
			cursor = comment + 1
			continue
		end
		local tag = tagAt(text, first)
		if tag == nil then
			return nil
		end
		cursor = tag.stop + 1
		local uppercase = tag.name == "uc" or tag.name == "uppercase"
		if tag.closing then
			local current = table.remove(open)
			if current == nil or current.name ~= tag.name then
				return nil
			end
			upper -= if uppercase then 1 else 0
			continue
		end
		for attribute, value in tag.attributes do
			local valid = ATTRIBUTES[attribute]
			if valid ~= nil and not valid(value) then
				return nil
			end
		end
		local current = open[#open]
		local inherited = if current ~= nil then current.weight else weight
		if tag.name == "b" then
			inherited = "Bold"
		elseif tag.name == "font" then
			for attribute, value in tag.attributes do
				if attribute == "weight" then
					inherited = WEIGHTS[string.lower(value)]
				elseif REFUSED_FONT[attribute] then
					refusal = refusal or `<font {attribute}>`
				end
			end
		elseif REFUSED[tag.name] then
			refusal = refusal or `<{tag.name}>`
		end
		if tag.name == "br" then
			append "\n"
		end
		if not tag.empty then
			local format = (if current ~= nil then current.format else "") .. string.sub(text, first, tag.stop)
			table.insert(open, { name = tag.name, weight = inherited, format = format })
			upper += if uppercase then 1 else 0
		end
	end
	if #open > 0 then
		return nil
	end
	if refusal ~= nil then
		error("unsupported_text_metrics: RichText " .. refusal, 0)
	end
	return result
end

local function modelFor(parameters: Values.TextParameters): (Metrics.Model, number, string)
	local font = parameters.Font
	local missing = font.Family == "rbxasset://fonts/families/DoesNotExist.json"
	if missing and not parameters.Gui then
		error("Temp read failed.", 0)
	end
	local text, weight = parameters.Text, Values.enumName(font.Weight, "FontWeight")
	local stray = string.find(text, Metrics.SEAM, 1, true)
	if stray ~= nil then
		error(`unsupported_text_metrics: byte 0xFF at byte {stray} is not valid UTF-8`, 0)
	end
	local weights = { weight }
	local marked: { Piece }? = if parameters.RichText then pieces(text, weight) else nil
	if marked and #marked > 0 then
		local parts: { string } = {}
		table.clear(weights)
		for index, piece in marked do
			local known = table.find(weights, piece.weight)
			if known == nil then
				table.insert(weights, piece.weight)
			end
			parts[index] = Metrics.seam(known or #weights) .. piece.text
		end
		text = table.concat(parts)
	elseif marked then
		text = ""
	end
	local family = if missing then "rbxasset://fonts/families/SourceSansPro.json" else font.Family
	return load(family, weights, Values.enumName(font.Style, "FontStyle")), parameters.Size, text
end

type Measured = { size: number, width: number, fitted: boolean, bounds: unknown, shape: Metrics.Shape? }
local REMEMBERED = 4096

local function create(): (Values.TextParameters, number?) -> (unknown, ...Metrics.Shape)
	preload()
	local remembered: { [Metrics.Model]: { [string]: Measured } } = {}
	local held = 0
	return function(parameters: Values.TextParameters, unwrappedWidth: number?): (unknown, ...Metrics.Shape)
		local model, size, text = modelFor(parameters)
		local fitted = unwrappedWidth ~= nil and not parameters.RichText
		local limit = if fitted
			then assert(unwrappedWidth)
			elseif parameters.Gui then parameters.Width
			else math.max(parameters.Width, 0)
		local known = remembered[model]
		if held >= REMEMBERED then
			table.clear(remembered)
			known, held = nil, 0
		end
		local entries: { [string]: Measured } = known or {}
		remembered[model] = entries
		local last = entries[text]
		if last ~= nil and last.size == size and last.width == limit and last.fitted == fitted then
			if last.shape == nil then
				return last.bounds
			end
			return last.bounds, last.shape
		end
		local width, lines
		local shape: Metrics.Shape? = nil
		if fitted then
			width, lines = model.fit(text, size, limit)
		else
			width, lines, shape = model.wrap(text, size, limit)
		end
		local bounds = Datatypes.Vector2.new(width, model.height(size, lines))
		held += if last == nil then 1 else 0
		entries[text] = { size = size, width = limit, fitted = fitted, bounds = bounds, shape = shape }
		if shape == nil then
			return bounds
		end
		return bounds, shape
	end
end

local function truncator(): (Values.TextParameters, string, number, boolean) -> (number, number?)
	preload()
	return function(parameters: Values.TextParameters, mode: string, lines: number, wrapped: boolean): (number, number?)
		local model, size, text = modelFor(parameters)
		if parameters.RichText then
			if wrapped then
				error(
					"unsupported_text_metrics: TextTruncate with RichText and TextWrapped on text that does not fit",
					0
				)
			end
			return model.clip(text, size, parameters.Width, math.max(lines, 1))
		end
		return model.truncate(text, size, parameters.Width, lines, mode, wrapped)
	end
end

local function heights(): (Values.TextParameters, number, number) -> number
	preload()
	return function(parameters: Values.TextParameters, lines: number, spacing: number): number
		local model, size = modelFor(parameters)
		return model.height(size, lines, spacing)
	end
end

return { create = create, truncator = truncator, heights = heights, decode = decode }
