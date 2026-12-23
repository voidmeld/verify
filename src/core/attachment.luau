--!strict
local Shape = require "./shape"
export type Limits = { maxBytes: number?, maxCount: number?, maxTotalBytes: number? }
export type Resolved = { maxBytes: number, maxCount: number, maxTotalBytes: number }
export type Usage = { count: number, total: number, names: { [string]: boolean } }

local function resolve(limits: Limits?): Resolved
	local g: Limits = limits or {}
	return {
		maxBytes = Shape.positiveInteger(g.maxBytes, 1048576, "attachment maxBytes"),
		maxCount = Shape.positiveInteger(g.maxCount, 16, "attachment maxCount"),
		maxTotalBytes = Shape.positiveInteger(g.maxTotalBytes, 4194304, "attachment maxTotalBytes"),
	}
end
local function unsafeName(name: string): string?
	if name == "" then
		return "must not be empty"
	elseif #name > 200 then
		return "must not exceed 200 bytes"
	elseif string.find(name, "[%c\\]") ~= nil then
		return "must not contain control characters or backslashes"
	elseif string.sub(name, 1, 1) == "/" then
		return "must be a relative path"
	end
	for seg in string.gmatch(name .. "/", "([^/]*)/") do
		if seg == "" then
			return "must not contain an empty path segment"
		elseif seg == "." or seg == ".." then
			return "must not contain a . or .. segment"
		end
	end
	return nil
end
local function check(name: string, mediaType: string, text: string, limits: Resolved, usage: Usage?): string?
	local unsafe = unsafeName(name)
	if unsafe ~= nil then
		return ("attachment name %q %s"):format(name, unsafe)
	elseif mediaType == "" then
		return ("attachment %q needs a media type"):format(name)
	elseif type(text) ~= "string" or text == "" then
		return ("attachment %q must hold non-empty text"):format(name)
	elseif #text > limits.maxBytes then
		return ("attachment %q is %d bytes; the limit is %d"):format(name, #text, limits.maxBytes)
	elseif utf8.len(text) == nil then
		return ("attachment %q is not valid UTF-8; only text is supported"):format(name)
	elseif usage ~= nil then
		if usage.count >= limits.maxCount then
			return ("attachment %q exceeds the per-case count limit of %d"):format(name, limits.maxCount)
		elseif usage.total + #text > limits.maxTotalBytes then
			return ("attachment %q exceeds the per-report limit of %d bytes"):format(name, limits.maxTotalBytes)
		elseif usage.names[name] then
			return ("attachment %q is already attached to this case"):format(name)
		end
	end
	return nil
end
return { resolve = resolve, check = check }
