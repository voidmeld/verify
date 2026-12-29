--!strict

local fs = require "@std/fs"

local function dirname(path: string): string
	return string.match(path, "^(.*)/[^/]*$") or ""
end

local function normalize(path: string): string
	local parts: { string } = {}
	for part in string.gmatch(path, "[^/]+") do
		if part == ".." then
			if #parts == 0 then
				error("relative link escapes the repository: " .. path)
			end
			parts[#parts] = nil
		elseif part ~= "." and part ~= "" then
			parts[#parts + 1] = part
		end
	end
	return table.concat(parts, "/")
end

local function slug(text: string): string
	return (
		string.gsub(
			string.gsub(string.gsub(string.gsub(string.lower(text), "<[^>]*>", ""), "[`*_~]", ""), "[^%w%s%-_]", ""),
			"%s",
			"-"
		)
	)
end

local function explicit(line: string, found: { [string]: boolean })
	local prose = line:gsub("`[^`]*`", ""):gsub("<!%-%-.-%-%->", "")
	for attributes in prose:gmatch "<[aA](%s[^>]*)>" do
		for name, _, value in attributes:gmatch "%s(%a+)%s*=%s*([\"'])(.-)%2" do
			if value and value ~= "" and (name:lower() == "id" or name:lower() == "name") then
				found[value:lower()] = true
			end
		end
	end
end

local function anchors(path: string, cache: { [string]: { [string]: boolean } }): { [string]: boolean }
	if cache[path] ~= nil then
		return cache[path]
	end
	local found: { [string]: boolean } = {}
	local used: { [string]: number } = {}
	local fenced = false
	for line in string.gmatch(fs.readFileToString(path) .. "\n", "([^\r\n]*)\r?\n") do
		if string.match(line, "^%s*```") or string.match(line, "^%s*~~~") then
			fenced = not fenced
		elseif not fenced then
			explicit(line, found)
			local heading = string.match(line, "^%s*#+%s+(.+)%s*$")
			if heading ~= nil then
				local base = slug((string.gsub(heading, "%s+#+%s*$", "")))
				local count = used[base] or 0
				used[base] = count + 1
				found[if count == 0 then base else base .. "-" .. tostring(count)] = true
			end
		end
	end
	cache[path] = found
	return found
end

local function checkDestination(
	source: string,
	raw: string,
	cache: { [string]: { [string]: boolean } },
	available: (string) -> boolean
): string?
	local target = string.gsub(raw, "^%s*<([^>]+)>%s*$", "%1")
	target = string.match(target, "^([^%s]+)") or target
	if target == "" or string.match(target, "^[%a][%w+.-]*:") or string.sub(target, 1, 2) == "//" then
		return nil
	end
	local filePart, fragment = string.match(target, "^([^#]*)#?(.*)$")
	filePart, fragment = filePart or "", fragment or ""
	local destination = source
	if filePart ~= "" then
		local dir = dirname(source)
		destination = normalize((if dir == "" then "" else dir .. "/") .. assert(filePart))
		if available(destination) and fs.exists(destination) and fs.type(destination) == "dir" then
			if fragment == "" then
				return nil
			end
			destination ..= "/README.md"
		end
		if not available(destination) or not fs.exists(destination) or fs.type(destination) ~= "file" then
			error(("%s links to missing path %q"):format(source, target))
		end
	end
	if fragment ~= "" then
		if not string.match(destination, "%.md$") then
			error(("%s links to an anchor in non-Markdown file %q"):format(source, target))
		end
		local wanted = string.lower((string.gsub(assert(fragment), "%%(%x%x)", function(hex: string): string
			return string.char(assert(tonumber(hex, 16)))
		end)))
		if not anchors(destination, cache)[wanted] then
			error(("%s links to missing anchor %q in %s"):format(source, assert(fragment), destination))
		end
	end
	return destination
end

return { check = checkDestination, dirname = dirname }
