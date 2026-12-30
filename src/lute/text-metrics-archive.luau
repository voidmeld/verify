--!strict

local json = require "@std/json"
local Shape = require "../core/shape"

export type Columns = { [string]: { json.Array } }
export type Reader = (lazy: boolean) -> (json.Object, Columns?)

local FIELDS = { "advances", "adjustments" }
local MAGIC = "VTM1"

local function buildArchive(faces: { [string]: json.Object }): (json.Object, json.Array)
	local vectors: json.Array = {}
	local indices: { [string]: number } = {}
	local function intern(values: json.Array): number
		local source = json.serialize(values)
		local index = indices[source]
		if index == nil then
			index = #vectors + 1
			indices[source] = index
			table.insert(vectors, values)
		end
		return index
	end
	local packed: json.Object = {}
	for _, name in Shape.sortedKeys(faces) do
		local face = table.clone(faces[name])
		local rows = assert(json.asArray(face.sizes))
		local sizes: json.Array = {}
		for _, entry in rows do
			table.insert(sizes, table.clone(assert(json.asObject(entry))))
		end
		local columns: json.Object = {}
		for _, field in FIELDS do
			local first = json.asArray(assert(json.asObject(rows[1]))[field])
			local complete = first ~= nil
			for _, entry in rows do
				local row = json.asArray(assert(json.asObject(entry))[field])
				complete = complete and row ~= nil and first ~= nil and #row == #first
			end
			if first == nil or not complete then
				continue
			end
			local references: json.Array = {}
			for index in first do
				local values: json.Array = {}
				for _, entry in rows do
					local row = assert(json.asArray(assert(json.asObject(entry))[field]))
					table.insert(values, row[index])
				end
				table.insert(references, intern(values))
			end
			columns[field] = intern(references)
			for _, entry in sizes do
				assert(json.asObject(entry))[field] = nil
			end
		end
		face.tokens = intern(assert(json.asArray(face.tokens)))
		face.pairs = intern(assert(json.asArray(face.pairs)))
		face.sizes, face.columns = sizes, columns
		packed[name] = face
	end
	return json.object(packed), vectors
end

local function pack(faces: { [string]: json.Object }): string
	local packed, vectors = buildArchive(faces)
	return json.serialize(json.object { faces = packed, vectors = vectors })
end

local function chunk(tag: number, count: number, bytes: number): buffer
	local b = buffer.create(5 + bytes)
	buffer.writeu8(b, 0, tag)
	buffer.writeu32(b, 1, count)
	return b
end

local function encodeNumbers(values: { number }): string
	local n, whole, close = #values, true, #values > 2
	for i, v in values do
		whole = whole and v % 1 == 0 and v >= -32768 and v <= 32767
		local step = v - (values[i - 1] or v)
		close = close and step >= -128 and step <= 127
	end
	if whole and close then
		local b = chunk(6, n, 2 + (n - 1))
		buffer.writei16(b, 5, values[1])
		for i = 2, n do
			buffer.writei8(b, 7 + (i - 2), values[i] - values[i - 1])
		end
		return buffer.tostring(b)
	end
	local b = chunk(if whole then 3 else 4, n, n * (if whole then 2 else 8))
	for i, v in values do
		if whole then
			buffer.writei16(b, 5 + (i - 1) * 2, v)
		else
			buffer.writef64(b, 5 + (i - 1) * 8, v)
		end
	end
	return buffer.tostring(b)
end

local function encodeStrings(values: { string }): string
	local total = 0
	for _, v in values do
		total += 2 + #v
	end
	local b, at = chunk(1, #values, total), 5
	for _, v in values do
		buffer.writeu16(b, at, #v)
		buffer.writestring(b, at + 2, v)
		at += 2 + #v
	end
	return buffer.tostring(b)
end

local function encodePairs(values: { { number } }): string
	local b = chunk(2, #values, #values * 4)
	for i, pair in values do
		buffer.writeu16(b, 5 + (i - 1) * 4, pair[1])
		buffer.writeu16(b, 5 + (i - 1) * 4 + 2, pair[2])
	end
	return buffer.tostring(b)
end

local function encodeVector(vec: json.Array): string
	local numbers: { number }, strings: { string }, pairs: { { number } } = {}, {}, {}
	for _, value in vec do
		local pair = json.asArray(value)
		if type(value) == "number" then
			table.insert(numbers, value)
		elseif type(value) == "string" then
			table.insert(strings, value)
		elseif pair ~= nil and #pair == 2 then
			local first, second = pair[1], pair[2]
			if type(first) == "number" and type(second) == "number" then
				table.insert(pairs, { first, second })
			end
		end
	end
	if #numbers == #vec then
		return encodeNumbers(numbers)
	elseif #strings == #vec then
		return encodeStrings(strings)
	elseif #pairs == #vec then
		return encodePairs(pairs)
	end
	local encoded = json.serialize(vec)
	local b = chunk(5, #encoded, #encoded)
	buffer.writestring(b, 5, encoded)
	return buffer.tostring(b)
end

local function packBinary(faces: { [string]: json.Object }): string
	local packed, vectors = buildArchive(faces)
	local facesJson = json.serialize(packed)
	local count = #vectors
	local chunks: { string } = {}
	local headerLen = 12 + count * 4 + #facesJson
	local header = buffer.create(headerLen)
	buffer.writestring(header, 0, MAGIC)
	buffer.writeu32(header, 4, count)
	buffer.writeu32(header, 8, #facesJson)
	local offset = headerLen
	for i = 1, count do
		buffer.writeu32(header, 12 + (i - 1) * 4, offset)
		local chunk = encodeVector(assert(json.asArray(vectors[i])))
		chunks[i + 1] = chunk
		offset += #chunk
	end
	buffer.writestring(header, 12 + count * 4, facesJson)
	chunks[1] = buffer.tostring(header)
	return table.concat(chunks)
end

local function decodeBinaryVector(buf: buffer, offset: number): json.Array
	local tag = buffer.readu8(buf, offset)
	local count = buffer.readu32(buf, offset + 1)
	local at = offset + 5
	if tag == 6 then
		local out: json.Array = {}
		local cur = buffer.readi16(buf, at)
		out[1] = cur
		for i = 2, count do
			cur += buffer.readi8(buf, at + 2 + (i - 2))
			out[i] = cur
		end
		return out
	elseif tag == 3 then
		local out: json.Array = {}
		for i = 1, count do
			out[i] = buffer.readi16(buf, at + (i - 1) * 2)
		end
		return out
	elseif tag == 4 then
		local out: json.Array = {}
		for i = 1, count do
			out[i] = buffer.readf64(buf, at + (i - 1) * 8)
		end
		return out
	elseif tag == 1 then
		local out: json.Array = {}
		for i = 1, count do
			local len = buffer.readu16(buf, at)
			out[i] = buffer.readstring(buf, at + 2, len)
			at += 2 + len
		end
		return out
	elseif tag == 2 then
		local out: json.Array = {}
		for i = 1, count do
			local p: json.Array = { buffer.readu16(buf, at), buffer.readu16(buf, at + 2) }
			out[i] = p
			at += 4
		end
		return out
	elseif tag == 5 then
		return assert(json.asArray(json.deserialize(buffer.readstring(buf, at, count))))
	end
	error("unknown text metrics vector tag: " .. tostring(tag), 0)
end

local function openFaces(facesObj: json.Object, vector: (value: json.Value) -> json.Array): { [string]: Reader }
	local faces: { [string]: Reader } = {}
	for name, entry in facesObj do
		if type(name) ~= "string" then
			continue
		end
		local face = assert(json.asObject(entry))
		faces[name] = function(lazy: boolean): (json.Object, Columns?)
			local result = table.clone(face)
			result.tokens, result.pairs = vector(face.tokens), vector(face.pairs)
			local sizes: json.Array = {}
			for _, row in assert(json.asArray(face.sizes)) do
				table.insert(sizes, table.clone(assert(json.asObject(row))))
			end
			local columns = assert(json.asObject(face.columns))
			if lazy and columns.advances ~= nil and columns.adjustments ~= nil then
				local shared: Columns = {}
				for _, field in FIELDS do
					local found = vector(columns[field])
					local list: { json.Array } = {}
					for index, reference in found do
						list[index] = vector(reference)
						assert(#list[index] == #sizes)
					end
					shared[field] = list
				end
				result.sizes, result.columns = sizes, nil
				return result, shared
			end
			for _, field in FIELDS do
				local references = columns[field]
				if references == nil then
					continue
				end
				local rows: { json.Array } = {}
				for _, sizeEntry in sizes do
					local row: json.Array = {}
					assert(json.asObject(sizeEntry))[field] = row
					table.insert(rows, row)
				end
				for _, reference in vector(references) do
					local column = vector(reference)
					assert(#column == #sizes)
					for size, value in column do
						table.insert(rows[size], value)
					end
				end
			end
			result.sizes, result.columns = sizes, nil
			return result, nil
		end
	end
	return faces
end

local function openColumns(source: string): { [string]: Reader }
	if string.sub(source, 1, 4) == MAGIC then
		local buf = buffer.fromstring(source)
		local count = buffer.readu32(buf, 4)
		local facesLen = buffer.readu32(buf, 8)
		local facesJson = buffer.readstring(buf, 12 + count * 4, facesLen)
		local facesObj = assert(json.asObject(json.deserialize(facesJson)))
		local cache: { [number]: json.Array } = {}
		local function vector(value: json.Value): json.Array
			assert(type(value) == "number" and value % 1 == 0 and value >= 1 and value <= count)
			local cached = cache[value]
			if cached ~= nil then
				return cached
			end
			local offset = buffer.readu32(buf, 12 + (value - 1) * 4)
			local decoded = decodeBinaryVector(buf, offset)
			cache[value] = decoded
			return decoded
		end
		return openFaces(facesObj, vector)
	end
	local archive = assert(json.asObject(json.deserialize(source)))
	local vectors = assert(json.asArray(archive.vectors))
	local function vector(value: json.Value): json.Array
		assert(type(value) == "number" and value % 1 == 0 and value >= 1 and value <= #vectors)
		return assert(json.asArray(vectors[value]))
	end
	return openFaces(assert(json.asObject(archive.faces)), vector)
end

local function open(source: string): { [string]: () -> json.Object }
	local faces: { [string]: () -> json.Object } = {}
	for name, read in openColumns(source) do
		faces[name] = function(): json.Object
			return (read(false))
		end
	end
	return faces
end

return { pack = pack, packBinary = packBinary, open = open, openColumns = openColumns }
