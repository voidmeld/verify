--!strict
local function normalize(p: string): string
	return (string.gsub(p, "\\", "/"))
end
local function absolute(p: string): boolean
	local v = normalize(p)
	return string.sub(v, 1, 1) == "/" or string.match(v, "^%a:/") ~= nil
end
local function join(base: string, child: string): string
	local tail = normalize(child)
	if absolute(tail) or base == "" or base == "." then
		return tail
	end
	local head = normalize(base)
	return if string.sub(head, -1) == "/" then head .. tail else head .. "/" .. tail
end
local function parent(p: string): string
	local f = string.match(normalize(p), "^(.*)/[^/]*$")
	return if f == nil then "." elseif f == "" then "/" else f
end
local function leaf(p: string): string
	local v = normalize(p)
	return string.match(v, "([^/]*)$") or v
end
local function contained(p: string): boolean
	local v = normalize(p)
	if absolute(v) then
		return false
	end
	for seg in string.gmatch(v, "[^/]+") do
		if seg == ".." then
			return false
		end
	end
	return true
end
local function collapse(p: string, escape: string?): string
	local prefix = string.match(p, "^%a:/") or (if string.sub(p, 1, 1) == "/" then "/" else "")
	local parts: { string } = {}
	for part in string.gmatch(string.sub(p, #prefix + 1), "[^/]+") do
		if part == ".." then
			assert(#parts > 0 or escape == nil, escape)
			table.remove(parts)
		elseif part ~= "." then
			parts[#parts + 1] = part
		end
	end
	return prefix .. table.concat(parts, "/")
end
return {
	normalize = normalize,
	absolute = absolute,
	join = join,
	parent = parent,
	leaf = leaf,
	contained = contained,
	collapse = collapse,
}
