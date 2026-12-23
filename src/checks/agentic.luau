--!strict

local fs = require "@std/fs"
local Destination = require "./markdown-destination"

export type Config = { policy: string }
export type Skills = { folder: string, bytes: number }
export type Cold = { bytes: number, budget: number, skills: Skills? }
type Finding = { path: string, line: number, rule: string }

local WORDS = 40
local REFUSED = table.freeze {}

local function skillsFolder(path: string): string
	local folder = (path:match "^(.-)[^/]+/SKILL%.md$" or ""):gsub("/+$", "")
	return if folder == "" then "." else folder
end

local function audit(policyPath: string, refused: { string }): ({ string }, Cold?)
	local texts: { [string]: string } = {}
	local function readText(path: string): string
		local cached = texts[path]
		if cached == nil then
			cached = fs.readFileToString(path)
			texts[path] = cached
		end
		return cached
	end
	local function lines(path: string): { string }
		return string.split(readText(path):gsub("\r\n", "\n"), "\n")
	end
	local function refuse(line: number, fact: string): never
		refused[#refused + 1] = ("%s:%d: %s"):format(policyPath, line, fact)
		return error(REFUSED, 0)
	end
	if not fs.exists(policyPath) then
		refuse(1, "missing policy file")
	end
	local root: string?, budget: number?, routesOnly = nil, nil, false
	local docs: { [string]: string }, targets: { string }, excludes: { string }, libraries: { string } = {}, {}, {}, {}
	for n, line in lines(policyPath) do
		local key, value = line:match "^(%w+)%s+(.+)$"
		if line:match "^%s*$" then
			continue
		elseif not key or not value then
			refuse(n, "expected a field and a value")
		elseif key == "checks" then
			if value ~= "routes" or routesOnly then
				refuse(n, "expected one checks routes line")
			end
			routesOnly = true
		elseif key == "budget" then
			budget = tonumber(value) or refuse(n, "budget must be a number of bytes")
		elseif key == "target" then
			targets[#targets + 1] = value
		elseif key == "exclude" then
			excludes[#excludes + 1] = value
		elseif key == "library" then
			libraries[#libraries + 1] = (value:gsub("/+$", ""))
		elseif key ~= "root" and key ~= "skill" and key ~= "cold" and key ~= "doc" then
			refuse(
				n,
				"unknown field " .. key .. "; use root, cold, doc, skill, target, exclude, library, budget or checks"
			)
		elseif docs[value] then
			refuse(n, "duplicate document " .. value)
		else
			docs[value] = key
			if key == "root" then
				root = if root then refuse(n, "multiple roots") else value
			end
		end
	end
	local start = root or refuse(1, "policy needs one root")
	if #targets == 0 then
		refuse(1, "policy needs at least one target")
	elseif not (if routesOnly then budget == nil else budget ~= nil and budget > 0) then
		refuse(1, "supply checks routes or a positive budget")
	end
	local findings: { Finding } = {}
	local function flag(cond: boolean, path: string, line: number, rule: string)
		if cond then
			findings[#findings + 1] = { path = path, line = line, rule = rule }
		end
	end
	local cache: { [string]: { [string]: boolean } }, scanned: { [string]: { string } } = {}, {}
	local function allowAll(): boolean
		return true
	end
	local function scan(path: string): { string }
		if scanned[path] then
			return scanned[path]
		end
		local found: { string } = {}
		scanned[path] = found
		if not fs.exists(path) then
			return found
		end
		local function checkTarget(target: string, n: number)
			local ok, dest = pcall(Destination.check, path, target, cache, allowAll)
			if not ok then
				flag(true, path, n, "broken-link " .. target)
			elseif dest then
				found[#found + 1] = dest
			end
		end
		local fenced = false
		for n, line in lines(path) do
			if line:match "^%s*```" or line:match "^%s*~~~" then
				fenced = not fenced
			elseif not fenced then
				for target in line:gmatch "%b[]%(([^%)]+)%)" do
					checkTarget(target, n)
				end
				local ref = line:match "^%s*%[[^]]+%]:%s*(%S+)"
				if ref then
					checkTarget(ref, n)
				end
			end
		end
		return found
	end
	local bytes, inventory: { string }, advertised: { [string]: number }, seen: { [string]: string } = 0, {}, {}, {}
	local paths: { string } = {}
	for path in docs do
		paths[#paths + 1] = path
	end
	table.sort(paths)
	for _, path in paths do
		if not fs.exists(path) then
			flag(true, path, 1, "missing-document listed in " .. policyPath)
			continue
		end
		local kind, source, body, first = docs[path], readText(path), lines(path), 1
		if kind == "skill" then
			local folder = path:match "([^/]+)/SKILL%.md$" or "<directory>"
			local name = (body[2] or ""):match "^name: ([a-z0-9%-]+)$"
			local desc = (body[3] or ""):match "^description: (%S.*)$" or ""
			local group = skillsFolder(path)
			advertised[group] = (advertised[group] or 0) + #desc
			flag(
				body[1] ~= "---" or body[4] ~= "---" or desc == "" or name ~= folder,
				path,
				1,
				"skill-frontmatter expects ---, name: " .. folder .. ", description: <one line>, ---"
			)
			if routesOnly then
				continue
			end
			local faults: { string } = {}
			local function fault(cond: boolean, msg: string)
				if cond then
					faults[#faults + 1] = msg
				end
			end
			fault(#desc > 240, ("%d/240 bytes"):format(#desc))
			fault(not desc:lower():find "%f[%a]when%f[%A]", "no when")
			local _, breaks = desc:gsub("`[^`]*`", "code"):gsub("[.!?]+%s", "")
			fault(breaks > 1, "over two sentences")
			fault(not desc:match "[.!?]$", "no final punctuation")
			flag(#faults > 0, path, 3, "skill-trigger " .. table.concat(faults, ", "))
			flag(#source > 4096, path, 1, ("skill-size %d/4096 bytes"):format(#source))
			local text = table.concat(body, "\n")
			flag(
				not text:match "\n1%. " or not text:match "\n## Never\n%s*[-*] %S",
				path,
				5,
				"skill-procedure needs a numbered step 1 and a ## Never list"
			)
			local refs = path:gsub("SKILL%.md$", "references")
			if fs.exists(refs) and fs.type(refs) == "dir" then
				local linked = scan(path)
				for _, e in fs.listDirectory(refs) do
					local file = refs .. "/" .. e.name
					flag(
						e.type == "file" and not table.find(linked, file),
						file,
						1,
						"skill-reference not linked from " .. path
					)
				end
			end
			first = 5
		elseif kind ~= "doc" then
			bytes += #source
			inventory[#inventory + 1] = ("%s %d"):format(path, #source)
		end
		if routesOnly then
			continue
		end
		scan(path)
		local pending, from, fenced = "", first, false
		for n = first, #body do
			local line = body[n]
			if line:match "^%s*```" or line:match "^%s*~~~" then
				fenced, pending = not fenced, ""
			elseif not fenced then
				local date = line:gsub("`[^`]*`", "code"):match "%f[%d]%d%d%d%d%-%d%d%-%d%d%f[%D]"
				if date then
					flag(
						not line:lower():find "%f[%a]owner",
						path,
						n,
						"calendar-date " .. date .. " without the owner's attributed direction"
					)
				end
				flag(
					(kind == "root" or kind == "cold") and line:match "^%s*%d+%. " ~= nil,
					path,
					n,
					"cold-procedure numbered step loaded before task selection; move it to its owner"
				)
				if line:match "^%s*$" or line:match "^[#|]" then
					pending = ""
					continue
				elseif line:match "^[-*] " or line:match "^%d+%. " then
					pending = ""
				end
				line = line:gsub("^[-*] ", ""):gsub("^%d+%. ", ""):gsub("`[^`]*`", function(code: string): string
					return (code:gsub("[.!?]", "_"))
				end)
				from = if pending == "" then n else from
				pending ..= line .. " "
				while true do
					local sentence, rest = pending:match "^(.-[.!?])%s+(.*)$"
					if not sentence or not rest then
						break
					end
					local _, words = sentence:gsub("%S+", "")
					flag(words > WORDS, path, from, ("long-sentence %d/%d words"):format(words, WORDS))
					local key = sentence:lower():gsub("%s+", " "):match "^%s*(.-)%s*$" or ""
					local prev = seen[key]
					if prev and prev ~= path then
						flag(true, path, from, "duplicate-sentence also in " .. prev .. " (" .. sentence .. ")")
					else
						seen[key] = path
					end
					pending, from = rest, n
				end
			end
		end
	end
	local reached: { [string]: boolean } = {}
	for _, dest in scan(start) do
		reached[dest] = true
		if dest ~= start and dest:match "%.md$" then
			for _, nxt in scan(dest) do
				reached[nxt] = true
			end
		end
	end
	for _, target in targets do
		flag(
			not reached[target],
			start,
			1,
			"missing-route " .. target .. " is not linked from the root or a document it links"
		)
	end
	if not routesOnly then
		local unlisted: { string } = {}
		for dest in reached do
			local excluded = docs[dest] ~= nil or not dest:match "%.md$"
			for _, prefix in excludes do
				if dest == prefix or (prefix:sub(-1) == "/" and dest:sub(1, #prefix) == prefix) then
					excluded = true
					break
				end
			end
			if not excluded then
				unlisted[#unlisted + 1] = dest
			end
		end
		table.sort(unlisted)
		for _, dest in unlisted do
			flag(true, dest, 1, "unlisted-doc reachable from the root; list it as doc or exclude it in " .. policyPath)
		end
		local rows, inside = 0, false
		for n, line in lines(start) do
			if line:match "^#+%s" then
				inside = line:lower():match "^#+%s+where things are%s*$" ~= nil
			elseif inside and line:match "^|" then
				rows += 1
				flag(
					rows > 2 and not line:match "`[^`]+`",
					start,
					n,
					"route-search row has no search or symbol in backticks"
				)
			end
		end
		flag(rows < 3, start, 1, "route-search no Where things are table with a row per task")
		local folders: { [string]: boolean }, exposed: { string } = {}, {}
		for path, kind in docs do
			if kind == "skill" then
				folders[path:match "^(.-)[^/]+/SKILL%.md$" or ""] = true
				if fs.exists(path) then
					exposed[#exposed + 1] = readText(path)
				end
			end
		end
		for folder in folders do
			local dir = if folder == "" then "." else folder
			if fs.exists(dir) then
				for _, e in fs.listDirectory(dir) do
					local path = folder .. e.name .. "/SKILL.md"
					flag(
						e.type == "dir" and fs.exists(path) and not docs[path],
						path,
						1,
						"unlisted-skill add it to the policy as skill so its description counts"
					)
				end
			end
		end
		for _, lib in libraries do
			if not fs.exists(lib) then
				continue
			end
			for _, pkg in fs.listDirectory(lib) do
				local skills = lib .. "/" .. pkg.name .. "/skills"
				if pkg.type ~= "dir" or not fs.exists(skills) then
					continue
				end
				local name = pkg.name:match "^([^@]+)" or pkg.name
				for _, skill in fs.listDirectory(skills) do
					local packaged = skills .. "/" .. skill.name
					if skill.type ~= "dir" or not fs.exists(packaged .. "/SKILL.md") then
						continue
					end
					local tail, found = "skills/" .. skill.name .. "/SKILL.md", false
					for _, text in exposed do
						if text:find(tail, 1, true) and text:find(name, 1, true) then
							found = true
							break
						end
					end
					flag(
						not found,
						packaged .. "/SKILL.md",
						1,
						"library-skill not exposed; add a listed skill whose SKILL.md points at " .. packaged
					)
				end
			end
		end
	end
	local cold: Cold? = nil
	if budget then
		local groups: { string } = {}
		for group in advertised do
			groups[#groups + 1] = group
		end
		table.sort(groups, function(a: string, b: string): boolean
			return if advertised[a] ~= advertised[b] then advertised[a] > advertised[b] else a < b
		end)
		local charged, skills: Skills? = groups[1], nil
		if charged then
			skills = { folder = charged, bytes = advertised[charged] }
			bytes += advertised[charged]
		end
		for pos, group in groups do
			inventory[#inventory + 1] = ("%s descriptions %d %s"):format(
				group,
				advertised[group],
				if pos == 1 then "charged" else "not charged"
			)
		end
		cold = { bytes = bytes, budget = budget, skills = skills }
		flag(
			bytes > budget,
			start,
			1,
			("cold-budget %d/%d bytes from %s"):format(bytes, budget, table.concat(inventory, ", "))
		)
	end
	table.sort(findings, function(a: Finding, b: Finding): boolean
		return if a.path ~= b.path then a.path < b.path elseif a.line ~= b.line then a.line < b.line else a.rule < b.rule
	end)
	local diagnostics: { string } = {}
	for i, f in findings do
		diagnostics[i] = ("%s:%d: %s"):format(f.path, f.line, f.rule)
	end
	return diagnostics, cold
end

return function(config: Config): ({ string }, Cold?)
	local refused: { string } = {}
	local ok, diagnostics, cold = pcall(audit, config.policy, refused)
	if not ok and #refused == 0 then
		error(diagnostics, 0)
	end
	if ok then
		return diagnostics, cold
	end
	return refused, nil
end
