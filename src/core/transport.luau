--!strict
local Shape = require "./shape"

export type Record = { payload: string, ordinal: number, chunkIndex: number?, chunkCount: number? }
export type Segment = {
	index: number,
	count: number,
	digest: string,
	totalDigest: string,
	totalBytes: number,
	payload: string,
}

local DEFAULT_MAX_PAYLOAD_BYTES = 700
local fingerprint, ensure = Shape.fingerprint, Shape.ensure

local function checkedTag(tag: string)
	ensure(tag ~= "", "transport tag must not be empty", 3)
	ensure(string.find(tag, "|", 1, true) == nil, "transport tag must not contain the field separator", 3)
end

local function joinSeen(seen: { [number]: string }, count: number, kind: string): (string?, string?)
	local pieces: { string } = {}
	for i = 1, count do
		local piece = seen[i]
		if piece == nil then
			return nil, ("%s %d of %d is missing"):format(kind, i, count)
		end
		pieces[i] = piece
	end
	return table.concat(pieces), nil
end

local function frame(tag: string, payload: string, maxPayloadBytes: number?): { string }
	checkedTag(tag)
	local limit = Shape.positiveInteger(maxPayloadBytes, DEFAULT_MAX_PAYLOAD_BYTES, "transport chunk size")
	if #payload <= limit then
		return { tag .. "|" .. payload }
	end
	local count, lines: { string } = math.ceil(#payload / limit), {}
	for i = 1, count do
		lines[i] = ("%s|chunk|%d/%d|%s"):format(
			tag,
			i,
			count,
			string.sub(payload, (i - 1) * limit + 1, math.min(i * limit, #payload))
		)
	end
	return lines
end

local function extract(bytes: string, tag: string): { Record }
	checkedTag(tag)
	local prefix, records: { Record }, ordinal = tag .. "|", {}, 0
	for line in string.gmatch(string.gsub(bytes, "\r\n", "\n") .. "\n", "(.-)\n") do
		ordinal += 1
		local start = string.find(line, prefix, 1, true)
		if start == nil then
			continue
		end
		local body = string.sub(line, start + #prefix)
		local ci, cc, rest = string.match(body, "^chunk|(%d+)/(%d+)|(.*)$")
		records[#records + 1] = if ci ~= nil
			then { payload = assert(rest), ordinal = ordinal, chunkIndex = tonumber(ci), chunkCount = tonumber(cc) }
			else { payload = body, ordinal = ordinal }
	end
	return records
end

local function reassemble(records: { Record }): (string?, string?)
	if #records == 0 then
		return nil, "no tagged record was emitted"
	end
	local whole: { Record }, chunks: { Record } = {}, {}
	for _, r in records do
		if r.chunkIndex ~= nil then
			chunks[#chunks + 1] = r
		else
			whole[#whole + 1] = r
		end
	end
	if #whole > 0 and #chunks > 0 then
		return nil, ("mixed framing: %d whole record(s) and %d chunk(s) carry the same tag"):format(#whole, #chunks)
	elseif #whole > 1 then
		return nil,
			("%d whole records carry the same tag; lines %d and %d"):format(#whole, whole[1].ordinal, whole[2].ordinal)
	elseif #whole == 1 then
		return whole[1].payload, nil
	end
	local count = assert(chunks[1].chunkCount)
	local seen: { [number]: string }, ord: { [number]: number } = {}, {}
	for _, c in chunks do
		if c.chunkCount ~= count then
			return nil,
				("chunk counts disagree: line %d claims %d, line %d claims %d"):format(
					chunks[1].ordinal,
					count,
					c.ordinal,
					assert(c.chunkCount)
				)
		end
		local i = assert(c.chunkIndex)
		if i < 1 or i > count then
			return nil, ("chunk %d/%d on line %d is out of range"):format(i, count, c.ordinal)
		elseif seen[i] ~= nil then
			if seen[i] ~= c.payload then
				return nil,
					("chunk %d/%d appears twice with different bytes, on lines %d and %d"):format(
						i,
						count,
						ord[i],
						c.ordinal
					)
			end
		else
			seen[i], ord[i] = c.payload, c.ordinal
		end
	end
	return joinSeen(seen, count, "chunk")
end

local function receipt(bytes: string, tag: string): (string?, string?)
	return reassemble(extract(bytes, tag))
end

local function segment(payload: string, maxBytes: number): { Segment }
	Shape.positiveInteger(maxBytes, 0, "segment size")
	local totalDigest, totalBytes = fingerprint(payload), #payload
	if totalBytes == 0 then
		return {
			{ index = 1, count = 1, digest = fingerprint "", totalDigest = totalDigest, totalBytes = 0, payload = "" },
		}
	end
	local count, segments: { Segment } = math.ceil(totalBytes / maxBytes), {}
	for i = 1, count do
		local piece = string.sub(payload, (i - 1) * maxBytes + 1, math.min(i * maxBytes, totalBytes))
		segments[i] = {
			index = i,
			count = count,
			digest = fingerprint(piece),
			totalDigest = totalDigest,
			totalBytes = totalBytes,
			payload = piece,
		}
	end
	return segments
end

local function readSegment(raw: unknown): Segment?
	local f = Shape.plainRecord(raw)
	if
		f == nil
		or type(f.index) ~= "number"
		or type(f.count) ~= "number"
		or type(f.digest) ~= "string"
		or type(f.totalDigest) ~= "string"
		or type(f.totalBytes) ~= "number"
		or type(f.payload) ~= "string"
	then
		return nil
	end
	return {
		index = f.index,
		count = f.count,
		digest = f.digest,
		totalDigest = f.totalDigest,
		totalBytes = f.totalBytes,
		payload = f.payload,
	}
end

local function reassembleSegments(segments: { unknown }): (string?, string?)
	if #segments == 0 then
		return nil, "no segment was supplied"
	end
	local first = readSegment(segments[1])
	if first == nil then
		return nil, "a segment is malformed"
	end
	local count, totalDigest, totalBytes = first.count, first.totalDigest, first.totalBytes
	local seen: { [number]: string } = {}
	for i, raw in segments do
		local p = if i == 1 then first else readSegment(raw)
		if p == nil then
			return nil, "a segment is malformed"
		elseif p.count ~= count then
			return nil, ("segments disagree about the total count: %d and %d"):format(count, p.count)
		elseif p.totalDigest ~= totalDigest then
			return nil, "segments disagree about the whole payload's digest"
		elseif p.totalBytes ~= totalBytes then
			return nil, "segments disagree about the whole payload's length"
		elseif p.index < 1 or p.index > count then
			return nil, ("segment %d/%d is out of range"):format(p.index, count)
		elseif fingerprint(p.payload) ~= p.digest then
			return nil, ("segment %d/%d failed its own digest check"):format(p.index, count)
		elseif seen[p.index] ~= nil then
			if seen[p.index] ~= p.payload then
				return nil, ("segment %d/%d appears twice with different bytes"):format(p.index, count)
			end
		else
			seen[p.index] = p.payload
		end
	end
	local whole, err = joinSeen(seen, count, "segment")
	if whole == nil then
		return nil, err
	elseif #whole ~= totalBytes then
		return nil, ("reassembled %d bytes but the segments claimed %d: truncated"):format(#whole, totalBytes)
	elseif fingerprint(whole) ~= totalDigest then
		return nil, "reassembled payload failed its whole-payload digest check"
	end
	return whole, nil
end

return {
	frame = frame,
	extract = extract,
	reassemble = reassemble,
	receipt = receipt,
	segment = segment,
	reassembleSegments = reassembleSegments,
	readSegment = readSegment,
}
