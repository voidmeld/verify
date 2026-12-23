--!strict

local Transport = require "./transport"

local function collect(
	bytes: string,
	marker: string,
	streamMarker: string,
	decodeSegment: (string) -> unknown,
	capture: (payload: string, source: string) -> (),
	observeLine: (string) -> ()
)
	local streams: { [string]: { segments: { unknown }, lines: { string } } } = {}
	local order: { string } = {}
	local singlePattern = marker:gsub("(%W)", "%%%1") .. "({.*})"
	local streamPattern = streamMarker:gsub("(%W)", "%%%1") .. "([%w%-]+)|({.*})"
	for line in (bytes .. "\n"):gmatch "([^\r\n]+)[\r\n]" do
		local payload = line:match(singlePattern)
		if payload then
			capture(payload, line)
		end
		local streamId, encoded = line:match(streamPattern)
		if streamId and encoded then
			local stream = streams[streamId]
			if not stream then
				stream = { segments = {}, lines = {} }
				streams[streamId] = stream
				order[#order + 1] = streamId
			end
			local ok, segment = pcall(decodeSegment, encoded)
			stream.segments[#stream.segments + 1] = if ok then segment else false
			stream.lines[#stream.lines + 1] = line
		end
		observeLine(line)
	end
	for _, id in order do
		local stream = streams[id]
		local digits = Transport.reassembleSegments(stream.segments)
		if digits and #digits % 2 == 0 and not digits:find "[^0-9a-f]" then
			capture(
				digits:gsub("..", function(pair)
					return string.char(assert(tonumber(pair, 16)))
				end),
				table.concat(stream.lines, "\n")
			)
		end
	end
end

return { collect = collect }
