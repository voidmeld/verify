--!strict

local json = require "@std/json"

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
	local names: { string } = {}
	for name in faces do
		table.insert(names, name)
	end
	table.sort(names)
	local packed: json.Object = {}
	for _, name in names do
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

local function encodeVector(vec: json.Array): string
	local n = #vec
	if n == 0 then
		local b = buffer.create(5)
		buffer.writeu8(b, 0, 3)
		buffer.writeu32(b, 1, 0)
		return buffer.tostring(b)
	end
	local first = vec[1]
	if type(first) == "number" then
		local allI16 = true
		local allNum = true
		for i = 1, n do
			local v = vec[i]
			if type(v) ~= "number" then
				allNum = false
				allI16 = false
				break
			elseif v % 1 ~= 0 or v < -32768 or v > 32767 then
				allI16 = false
			end
		end
		if allI16 then
			local allDeltaI8 = n > 2
			local prev = first
			if allDeltaI8 then
				for i = 2, n do
					local v = vec[i]
					assert(type(v) == "number")
					local d = v - prev
					if d < -128 or d > 127 then
						allDeltaI8 = false
						break
					end
					prev = v
				end
			end
			if allDeltaI8 then
				local b = buffer.create(7 + (n - 1))
				buffer.writeu8(b, 0, 6)
				buffer.writeu32(b, 1, n)
				buffer.writei16(b, 5, first)
				prev = first
				for i = 2, n do
					local v = vec[i]
					assert(type(v) == "number")
					buffer.writei8(b, 7 + (i - 2), v - prev)
					prev = v
				end
				return buffer.tostring(b)
			end
			local b = buffer.create(5 + n * 2)
			buffer.writeu8(b, 0, 3)
			buffer.writeu32(b, 1, n)
			for i = 1, n do
				local v = vec[i]
				assert(type(v) == "number")
				buffer.writei16(b, 5 + (i - 1) * 2, v)
			end
			return buffer.tostring(b)
		elseif allNum then
			local b = buffer.create(5 + n * 8)
			buffer.writeu8(b, 0, 4)
			buffer.writeu32(b, 1, n)
			for i = 1, n do
				local v = vec[i]
				assert(type(v) == "number")
				buffer.writef64(b, 5 + (i - 1) * 8, v)
			end
			return buffer.tostring(b)
		end
	elseif type(first) == "string" then
		local total = 5
		local allStr = true
		for i = 1, n do
			local v = vec[i]
			if type(v) ~= "string" then
				allStr = false
				break
			end
			total += 2 + #v
		end
		if allStr then
			local b = buffer.create(total)
			buffer.writeu8(b, 0, 1)
			buffer.writeu32(b, 1, n)
			local at = 5
			for i = 1, n do
				local v = vec[i]
				assert(type(v) == "string")
				buffer.writeu16(b, at, #v)
				buffer.writestring(b, at + 2, v)
				at += 2 + #v
			end
			return buffer.tostring(b)
		end
	elseif type(first) == "table" then
		local allPairs = true
		for i = 1, n do
			local p = json.asArray(vec[i])
			if p == nil or #p ~= 2 or type(p[1]) ~= "number" or type(p[2]) ~= "number" then
				allPairs = false
				break
			end
		end
		if allPairs then
			local b = buffer.create(5 + n * 4)
			buffer.writeu8(b, 0, 2)
			buffer.writeu32(b, 1, n)
			for i = 1, n do
				local p = assert(json.asArray(vec[i]))
				local a, c = p[1], p[2]
				assert(type(a) == "number" and type(c) == "number")
				buffer.writeu16(b, 5 + (i - 1) * 4, a)
				buffer.writeu16(b, 5 + (i - 1) * 4 + 2, c)
			end
			return buffer.tostring(b)
		end
	end
	local encoded = json.serialize(vec)
	local b = buffer.create(5 + #encoded)
	buffer.writeu8(b, 0, 5)
	buffer.writeu32(b, 1, #encoded)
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

local function openFaces(
	facesObj: json.Object,
	vector: (value: json.Value) -> json.Array
): { [string]: () -> json.Object }
	local faces: { [string]: () -> json.Object } = {}
	for name, entry in facesObj do
		if type(name) ~= "string" then
			continue
		end
		local face = assert(json.asObject(entry))
		faces[name] = function(): json.Object
			local result = table.clone(face)
			result.tokens, result.pairs = vector(face.tokens), vector(face.pairs)
			local sizes: json.Array = {}
			for _, row in assert(json.asArray(face.sizes)) do
				table.insert(sizes, table.clone(assert(json.asObject(row))))
			end
			local columns = assert(json.asObject(face.columns))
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
			return result
		end
	end
	return faces
end

local function open(source: string): { [string]: () -> json.Object }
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

return { pack = pack, packBinary = packBinary, open = open }
