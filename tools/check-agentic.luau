--!strict
local fs = require "@std/fs"
local process = require "@std/process"
local Destination = require "./lib/markdown-destination"

local policy = process.args[2] or "tools/agentic.policy"
local root: string? = nil
local budget: number? = nil
local docs: { [string]: string } = {}
local targets: { string } = {}
for line in fs.readFileToString(policy):gmatch "[^\r\n]+" do
	local key, value = line:match "^(%w+)%s+(.+)$"
	assert(value, "invalid policy line " .. line)
	if key == "budget" then
		budget = assert(tonumber(value))
	elseif key == "target" then
		table.insert(targets, value)
	else
		assert(key == "root" or key == "skill" or key == "cold" or key == "doc", "unknown policy field")
		assert(not docs[value], "duplicate document " .. value)
		docs[value] = key
		if key == "root" then
			assert(not root, "multiple roots")
			root = value
		end
	end
end
assert(root and budget and budget > 0 and #targets > 0, "policy needs root, positive budget and targets")
local findings: { string } = {}
local function flag(path: string, line: number, rule: string)
	table.insert(findings, ("%s:%d: %s"):format(path, line, rule))
end
local function lines(path: string): { string }
	return string.split(fs.readFileToString(path):gsub("\r\n", "\n"), "\n")
end
local bytes = 0
local seen: { [string]: string } = {}
local paths: { string } = {}
for path in docs do
	table.insert(paths, path)
end
table.sort(paths)
for _, path in paths do
	if not fs.exists(path) then
		flag(path, 1, "missing-document")
		continue
	end
	local source = fs.readFileToString(path)
	local body = lines(path)
	local first = 1
	if docs[path] == "skill" then
		local name = (body[2] or ""):match "^name: ([a-z0-9%-]+)$"
		local desc = (body[3] or ""):match "^description: (%S.*)$" or ""
		bytes += #desc
		if body[1] ~= "---" or body[4] ~= "---" or not name or name ~= path:match "([^/]+)/SKILL%.md$" then
			flag(path, 1, "skill-frontmatter")
		end
		local _, sentences = desc:gsub("[.!?]+%s", "")
		if #desc > 240 or not desc:lower():find "%f[%a]when%f[%A]" or sentences > 1 or not desc:match "[.!?]$" then
			flag(path, 3, "skill-trigger")
		end
		if #source > 4096 then
			flag(path, 1, "skill-size")
		end
		if
			not table.concat(body, "\n"):match "\n1%. " or not table.concat(body, "\n"):match "\n## Never\n%s*[-*] %S"
		then
			flag(path, 5, "skill-procedure")
		end
		first = 5
	elseif docs[path] ~= "doc" then
		bytes += #source
	end
	local pending = ""
	local start = first
	local fenced = false
	for n = first, #body do
		local line = body[n]
		if line:match "^%s*```" or line:match "^%s*~~~" then
			fenced = not fenced
			pending = ""
		elseif fenced or line:match "^%s*$" or line:match "^[#|]" then
			pending = ""
		else
			if line:match "^[-*] " or line:match "^%d+%. " then
				pending = ""
			end
			line = line:gsub("^[-*] ", ""):gsub("^%d+%. ", "")
			if pending == "" then
				start = n
			end
			pending ..= line .. " "
			while true do
				local sentence, rest = pending:match "^(.-[.!?])%s+(.*)$"
				if not sentence or not rest then
					break
				end
				local key = sentence:lower():gsub("%s+", " "):match "^%s*(.-)%s*$" or ""
				local previous = seen[key]
				if previous and previous ~= path then
					flag(path, start, "duplicate-sentence also in " .. previous .. " (" .. sentence .. ")")
				else
					seen[key] = path
				end
				pending = rest
				start = n
			end
		end
	end
end
local reached: { [string]: boolean } = {}
local cache: { [string]: { [string]: boolean } } = {}
local function links(path: string, depth: number)
	if not fs.exists(path) then
		return
	end
	local fenced = false
	for n, line in lines(path) do
		if line:match "^%s*```" or line:match "^%s*~~~" then
			fenced = not fenced
		elseif not fenced then
			local function inspect(target: string)
				local ok, destination = pcall(Destination.check, path, target, cache, function()
					return true
				end)
				if not ok then
					flag(path, n, "broken-link " .. target)
				elseif destination then
					reached[destination] = true
					if depth == 1 and destination ~= path and destination:match "%.md$" then
						links(destination, 2)
					end
				end
			end
			for target in line:gmatch "%b[]%(([^%)]+)%)" do
				inspect(target)
			end
			local reference = line:match "^%s*%[[^]]+%]:%s*(%S+)"
			if reference then
				inspect(reference)
			end
		end
	end
end
links(root, 1)
for _, target in targets do
	if not reached[target] then
		flag(root, 1, "missing-route " .. target)
	end
end
print(("cold-context %d/%d bytes"):format(bytes, budget))
if bytes > budget then
	flag(root, 1, "cold-budget")
end
table.sort(findings)
for _, finding in findings do
	print(finding)
end
if #findings > 0 then
	process.exit(1)
end
