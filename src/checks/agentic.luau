--!strict

local fs = require "@std/fs"
local Destination = require "./markdown-destination"

export type Config = {
	policy: string,
}

export type Skills = {
	folder: string,
	bytes: number,
}

export type Cold = {
	bytes: number,
	budget: number,
	skills: Skills?,
}

local WORDS = 40

local function lines(path: string): { string }
	return string.split(fs.readFileToString(path):gsub("\r\n", "\n"), "\n")
end

local REFUSED = table.freeze {}

local function skillsFolder(path: string): string
	local folder = (path:match "^(.-)[^/]+/SKILL%.md$" or ""):gsub("/+$", "")
	return if folder == "" then "." else folder
end

local function audit(policy: string, refused: { string }): ({ string }, Cold?)
	local function refuse(line: number, fact: string): never
		table.insert(refused, ("%s:%d: %s"):format(policy, line, fact))
		return error(REFUSED, 0)
	end
	if not fs.exists(policy) then
		refuse(1, "missing policy file")
	end
	local root: string? = nil
	local budget: number? = nil
	local routesOnly = false
	local docs: { [string]: string } = {}
	local targets: { string } = {}
	local excludes: { string } = {}
	local libraries: { string } = {}
	for n, line in lines(policy) do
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
			table.insert(targets, value)
		elseif key == "exclude" then
			table.insert(excludes, value)
		elseif key == "library" then
			table.insert(libraries, (value:gsub("/+$", "")))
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
				if root then
					refuse(n, "multiple roots")
				end
				root = value
			end
		end
	end
	local start = root or refuse(1, "policy needs one root")
	if #targets == 0 then
		refuse(1, "policy needs at least one target")
	end
	local audit = if routesOnly then budget == nil else budget ~= nil and budget > 0
	if not audit then
		refuse(1, "supply checks routes or a positive budget")
	end
	type Finding = { path: string, line: number, rule: string }
	local findings: { Finding } = {}
	local function flag(path: string, line: number, rule: string)
		table.insert(findings, { path = path, line = line, rule = rule })
	end
	local cache: { [string]: { [string]: boolean } } = {}
	local scanned: { [string]: { string } } = {}
	local function scan(path: string): { string }
		if scanned[path] then
			return scanned[path]
		end
		local found: { string } = {}
		scanned[path] = found
		if not fs.exists(path) then
			return found
		end
		local fenced = false
		for n, line in lines(path) do
			if line:match "^%s*```" or line:match "^%s*~~~" then
				fenced = not fenced
			elseif not fenced then
				local raw: { string } = {}
				for target in line:gmatch "%b[]%(([^%)]+)%)" do
					table.insert(raw, target)
				end
				local reference = line:match "^%s*%[[^]]+%]:%s*(%S+)"
				if reference then
					table.insert(raw, reference)
				end
				for _, target in raw do
					local ok, destination = pcall(Destination.check, path, target, cache, function()
						return true
					end)
					if not ok then
						flag(path, n, "broken-link " .. target)
					elseif destination then
						table.insert(found, destination)
					end
				end
			end
		end
		return found
	end
	local bytes = 0
	local inventory: { string } = {}
	local advertised: { [string]: number } = {}
	local seen: { [string]: string } = {}
	local paths: { string } = {}
	for path in docs do
		table.insert(paths, path)
	end
	table.sort(paths)
	for _, path in paths do
		if not fs.exists(path) then
			flag(path, 1, "missing-document listed in " .. policy)
			continue
		end
		local kind = docs[path]
		local source = fs.readFileToString(path)
		local body = lines(path)
		local first = 1
		if kind == "skill" then
			local folder = path:match "([^/]+)/SKILL%.md$" or "<directory>"
			local name = (body[2] or ""):match "^name: ([a-z0-9%-]+)$"
			local desc = (body[3] or ""):match "^description: (%S.*)$" or ""
			local group = skillsFolder(path)
			advertised[group] = (advertised[group] or 0) + #desc
			if body[1] ~= "---" or body[4] ~= "---" or desc == "" or name ~= folder then
				flag(path, 1, "skill-frontmatter expects ---, name: " .. folder .. ", description: <one line>, ---")
			end
			if routesOnly then
				continue
			end
			local faults: { string } = {}
			if #desc > 240 then
				table.insert(faults, ("%d/240 bytes"):format(#desc))
			end
			if not desc:lower():find "%f[%a]when%f[%A]" then
				table.insert(faults, "no when")
			end
			local _, breaks = desc:gsub("`[^`]*`", "code"):gsub("[.!?]+%s", "")
			if breaks > 1 then
				table.insert(faults, "over two sentences")
			end
			if not desc:match "[.!?]$" then
				table.insert(faults, "no final punctuation")
			end
			if #faults > 0 then
				flag(path, 3, "skill-trigger " .. table.concat(faults, ", "))
			end
			if #source > 4096 then
				flag(path, 1, ("skill-size %d/4096 bytes"):format(#source))
			end
			local text = table.concat(body, "\n")
			if not text:match "\n1%. " or not text:match "\n## Never\n%s*[-*] %S" then
				flag(path, 5, "skill-procedure needs a numbered step 1 and a ## Never list")
			end
			local references = path:gsub("SKILL%.md$", "references")
			if fs.exists(references) and fs.type(references) == "dir" then
				for _, entry in fs.listDirectory(references) do
					local file = references .. "/" .. entry.name
					if entry.type == "file" and not table.find(scan(path), file) then
						flag(file, 1, "skill-reference not linked from " .. path)
					end
				end
			end
			first = 5
		elseif kind ~= "doc" then
			bytes += #source
			table.insert(inventory, ("%s %d"):format(path, #source))
		end
		if routesOnly then
			continue
		end
		scan(path)
		local pending = ""
		local from = first
		local fenced = false
		for n = first, #body do
			local line = body[n]
			if line:match "^%s*```" or line:match "^%s*~~~" then
				fenced = not fenced
				pending = ""
			elseif not fenced then
				local date = line:gsub("`[^`]*`", "code"):match "%f[%d]%d%d%d%d%-%d%d%-%d%d%f[%D]"
				if date and not line:lower():find "%f[%a]owner" then
					flag(path, n, "calendar-date " .. date .. " without the owner's attributed direction")
				end
				if (kind == "root" or kind == "cold") and line:match "^%s*%d+%. " then
					flag(path, n, "cold-procedure numbered step loaded before task selection; move it to its owner")
				end
				if line:match "^%s*$" or line:match "^[#|]" then
					pending = ""
					continue
				end
				if line:match "^[-*] " or line:match "^%d+%. " then
					pending = ""
				end
				line = line:gsub("^[-*] ", ""):gsub("^%d+%. ", ""):gsub("`[^`]*`", function(code: string): string
					return (code:gsub("[.!?]", "_"))
				end)
				if pending == "" then
					from = n
				end
				pending ..= line .. " "
				while true do
					local sentence, rest = pending:match "^(.-[.!?])%s+(.*)$"
					if not sentence or not rest then
						break
					end
					local _, words = sentence:gsub("%S+", "")
					if words > WORDS then
						flag(path, from, ("long-sentence %d/%d words"):format(words, WORDS))
					end
					local key = sentence:lower():gsub("%s+", " "):match "^%s*(.-)%s*$" or ""
					local previous = seen[key]
					if previous and previous ~= path then
						flag(path, from, "duplicate-sentence also in " .. previous .. " (" .. sentence .. ")")
					else
						seen[key] = path
					end
					pending = rest
					from = n
				end
			end
		end
	end
	local reached: { [string]: boolean } = {}
	for _, destination in scan(start) do
		reached[destination] = true
		if destination ~= start and destination:match "%.md$" then
			for _, next in scan(destination) do
				reached[next] = true
			end
		end
	end
	for _, target in targets do
		if not reached[target] then
			flag(start, 1, "missing-route " .. target .. " is not linked from the root or a document it links")
		end
	end
	if not routesOnly then
		local unlisted: { string } = {}
		for destination in reached do
			local excluded = docs[destination] ~= nil or not destination:match "%.md$"
			for _, prefix in excludes do
				if destination == prefix or (prefix:sub(-1) == "/" and destination:sub(1, #prefix) == prefix) then
					excluded = true
				end
			end
			if not excluded then
				table.insert(unlisted, destination)
			end
		end
		table.sort(unlisted)
		for _, destination in unlisted do
			flag(destination, 1, "unlisted-doc reachable from the root; list it as doc or exclude it in " .. policy)
		end
	end
	if not routesOnly then
		local rows = 0
		local inside = false
		for n, line in lines(start) do
			if line:match "^#+%s" then
				inside = line:lower():match "^#+%s+where things are%s*$" ~= nil
			elseif inside and line:match "^|" then
				rows += 1
				if rows > 2 and not line:match "`[^`]+`" then
					flag(start, n, "route-search row has no search or symbol in backticks")
				end
			end
		end
		if rows < 3 then
			flag(start, 1, "route-search no Where things are table with a row per task")
		end
		local folders: { [string]: boolean } = {}
		for path, kind in docs do
			if kind == "skill" then
				folders[path:match "^(.-)[^/]+/SKILL%.md$" or ""] = true
			end
		end
		for folder in folders do
			local directory = if folder == "" then "." else folder
			if fs.exists(directory) then
				for _, entry in fs.listDirectory(directory) do
					local path = folder .. entry.name .. "/SKILL.md"
					if entry.type == "dir" and fs.exists(path) and not docs[path] then
						flag(path, 1, "unlisted-skill add it to the policy as skill so its description counts")
					end
				end
			end
		end
		local exposed: { string } = {}
		for path, kind in docs do
			if kind == "skill" and fs.exists(path) then
				table.insert(exposed, fs.readFileToString(path))
			end
		end
		for _, library in libraries do
			if fs.exists(library) then
				for _, package in fs.listDirectory(library) do
					local skills = library .. "/" .. package.name .. "/skills"
					if package.type == "dir" and fs.exists(skills) then
						for _, skill in fs.listDirectory(skills) do
							local packaged = skills .. "/" .. skill.name
							if skill.type == "dir" and fs.exists(packaged .. "/SKILL.md") then
								local name = package.name:match "^([^@]+)" or package.name
								local tail = "skills/" .. skill.name .. "/SKILL.md"
								local found = false
								for _, text in exposed do
									if text:find(tail, 1, true) and text:find(name, 1, true) then
										found = true
										break
									end
								end
								if not found then
									flag(
										packaged .. "/SKILL.md",
										1,
										"library-skill not exposed; add a listed skill whose SKILL.md points at "
											.. packaged
									)
								end
							end
						end
					end
				end
			end
		end
	end
	local cold: Cold? = nil
	if budget then
		local groups: { string } = {}
		for group in advertised do
			table.insert(groups, group)
		end
		table.sort(groups, function(a: string, b: string): boolean
			return if advertised[a] ~= advertised[b] then advertised[a] > advertised[b] else a < b
		end)
		local charged = groups[1]
		local skills: Skills? = nil
		if charged then
			skills = { folder = charged, bytes = advertised[charged] }
			bytes += advertised[charged]
		end
		for position, group in groups do
			table.insert(
				inventory,
				("%s descriptions %d %s"):format(
					group,
					advertised[group],
					if position == 1 then "charged" else "not charged"
				)
			)
		end
		cold = { bytes = bytes, budget = budget, skills = skills }
		if bytes > budget then
			flag(start, 1, ("cold-budget %d/%d bytes from %s"):format(bytes, budget, table.concat(inventory, ", ")))
		end
	end
	table.sort(findings, function(a: Finding, b: Finding): boolean
		return if a.path ~= b.path then a.path < b.path elseif a.line ~= b.line then a.line < b.line else a.rule < b.rule
	end)
	local diagnostics: { string } = {}
	for _, finding in findings do
		table.insert(diagnostics, ("%s:%d: %s"):format(finding.path, finding.line, finding.rule))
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
