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
	for line in (bytes .. "\n"):gmatch "([^\r\n]+)[\r\n]" do
		local function suffix(prefix: string): string?
			local _, last = line:find(prefix, 1, true)
			return if last then line:sub(last + 1) else nil
		end
		local single = suffix(marker)
		local payload = if single then single:match "^({.*})" else nil
		if payload then
			capture(payload, line)
		end
		local framed = suffix(streamMarker)
		if framed then
			local streamId, encoded = framed:match "^([%w%-]+)|({.*})"
			if streamId and encoded then
				local stream = streams[streamId]
				if not stream then
					stream = { segments = {}, lines = {} }
					streams[streamId] = stream
					table.insert(order, streamId)
				end
				local ok, segment = pcall(decodeSegment, encoded)
				table.insert(stream.segments, if ok then segment else false)
				table.insert(stream.lines, line)
			end
		end
		observeLine(line)
	end
	for _, id in order do
		local stream = streams[id]
		local digits = Transport.reassembleSegments(stream.segments)
		if digits and #digits % 2 == 0 and not digits:find "[^0-9a-f]" then
			local payload = digits:gsub("..", function(pair)
				return string.char(assert(tonumber(pair, 16)))
			end)
			capture(payload, table.concat(stream.lines, "\n"))
		end
	end
end

return { collect = collect }
