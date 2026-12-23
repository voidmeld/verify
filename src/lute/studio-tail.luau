--!strict

local fs = require "@std/fs"

export type Tail = { consumed: number }

local function create(): Tail
	return { consumed = 0 }
end

local function lines(path: string, tail: Tail): { string }
	if not fs.exists(path) then
		return {}
	end
	local wanted = fs.metadata(path).size - tail.consumed
	if wanted <= 0 then
		return {}
	end
	local handle = fs.open(path, "r")
	local buf = buffer.create(wanted)
	local ok, count = pcall(fs.readIntoBuffer, handle, buf, tail.consumed, wanted, 0)
	fs.close(handle)
	if not ok then
		error(count, 0)
	end
	if count <= 0 then
		return {}
	end
	local chunk = buffer.readstring(buf, 0, count)
	local complete: { string } = {}
	local start = 1
	while true do
		local nl = string.find(chunk, "\n", start, true)
		if nl == nil then
			break
		end
		if nl > start then
			table.insert(complete, string.sub(chunk, start, nl - 1))
		end
		start = nl + 1
	end
	tail.consumed += start - 1
	return complete
end

return { create = create, lines = lines }
