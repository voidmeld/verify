--!strict

export type Entry = {
	read path: string,
	read reason: string,
	read category: string?,
	read limit: number?,
}

local function exemptions(entries: { read [number]: Entry }, minimum: number): { [string]: number }
	assert(minimum > 0 and minimum % 1 == 0, "expected a positive integer minimum reason length")
	local limits: { [string]: number } = {}
	for _, entry in entries do
		local key = entry.path
		assert(key:match "%S", "expected a nonempty exemption path")
		if entry.category ~= nil then
			assert(entry.category:match "%S", key .. ": empty exemption category")
			key ..= ":" .. entry.category
		end
		assert(limits[key] == nil, key .. ": duplicate exemption")
		local reason = entry.reason
		local trimmed = if type(reason) == "string" then reason:match "^%s*(.-)%s*$" else nil
		assert(trimmed and (utf8.len(trimmed) or 0) >= minimum, `{key}: give a reason of at least {minimum} characters`)
		local limit = entry.limit
		assert(limit == nil or (limit > 0 and limit % 1 == 0), key .. ": expected a positive integer limit")
		limits[key] = limit or math.huge
	end
	return limits
end

return exemptions
