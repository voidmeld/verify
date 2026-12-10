--!strict

local fs = require "@std/fs"
local json = require "@std/json"

local Paths = require "../core/path"
local Xml = require "../codec/xml"
local Bridge = require "./place-bridge"
local Detached = require "./studio-detached"
local Logs = require "./studio-logs"

export type BundleOptions = {
	roots: { string },
	modules: { string }?,
	verbatim: { [string]: string }?,
	rootName: string?,
	aliases: { [string]: string }?,
}
export type Options = BundleOptions & {
	output: string,
	clientSource: string?,
	serverSource: string?,
	basePlace: string?,
	logCollectors: boolean?,
	request: string?,
	bridges: { Client: string?, Server: string? }?,
}
local function normalize(path: string): string
	return Paths.collapse(path, "module path escapes its root")
end
local function filesUnder(path: string, files: { [string]: string })
	for _, entry in fs.listDirectory(path) do
		local child = path .. "/" .. entry.name
		if entry.type == "dir" then
			filesUnder(child, files)
		elseif entry.name:sub(-5) == ".luau" then
			files[child] = fs.readFileToString(child)
		end
	end
end

local function xml(value: string): string
	return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end
local function logical(path: string): string
	return (normalize(path):gsub("^/", ""):gsub("%.luau$", ""):gsub("/init$", ""))
end
local function reference(file: string, target: string): string
	local own = file:gsub("%.luau$", "")
	if own == "init" then
		own = ""
	elseif own:sub(-5) == "/init" then
		own = own:sub(1, -6)
	end
	if target:sub(1, 6) == "@self/" then
		return (if own == "" then "." else own) .. "/" .. target:sub(7)
	end
	return (own:match "^(.*)/[^/]+$" or ".") .. "/" .. target
end
local function readLuaurcAliases(directory: string): { [string]: string }
	local path = Paths.join(directory, ".luaurc")
	if not fs.exists(path) then
		return {}
	end
	local ok, decoded = pcall(json.deserialize, fs.readFileToString(path))
	if not ok then
		return {}
	end
	local root = json.asObject(decoded)
	local aliases = if root ~= nil then json.asObject(root.aliases) else nil
	if aliases == nil then
		return {}
	end
	local resolved: { [string]: string } = {}
	for name, value in aliases do
		if type(value) == "string" and value ~= "" and value:sub(1, 1) ~= "~" then
			resolved[name] = normalize(Paths.join(directory, value))
		end
	end
	return resolved
end
local function aliasesFor(directory: string, cache: { [string]: { [string]: string } }): { [string]: string }
	local cached = cache[directory]
	if cached ~= nil then
		return cached
	end
	local merged: { [string]: string } = {}
	local visited: { [string]: boolean } = {}
	local current = if directory == "" then "." else directory
	while not visited[current] do
		visited[current] = true
		for name, target in readLuaurcAliases(current) do
			if merged[name] == nil then
				merged[name] = target
			end
		end
		if current == "." or current == "/" or current:match "^%a:/?$" ~= nil then
			break
		end
		local above = Paths.parent(current)
		if above == current or (Paths.absolute(current) and above == ".") then
			break
		end
		current = above
	end
	cache[directory] = merged
	return merged
end
local function resolveAlias(
	file: string,
	target: string,
	explicit: { [string]: string }?,
	cache: { [string]: { [string]: string } }
): string?
	local name, rest = target:match "^@([%w_%-]+)/(.*)$"
	if name == nil then
		name = target:match "^@([%w_%-]+)$"
	end
	if name == nil or name == "self" then
		return nil
	end
	local base = if explicit ~= nil then explicit[name] else nil
	if base == nil then
		base = aliasesFor(Paths.parent(file), cache)[name]
	end
	if base == nil then
		return nil
	end
	return normalize(if rest ~= nil and rest ~= "" then Paths.join(base, rest) else base)
end
local function resolveTarget(
	file: string,
	target: string,
	explicit: { [string]: string }?,
	cache: { [string]: { [string]: string } }
): string
	if target:sub(1, 1) == "." or target:sub(1, 6) == "@self/" then
		return normalize(reference(file, target))
	end
	local aliased = resolveAlias(file, target, explicit, cache)
	assert(aliased ~= nil, "external module is unavailable: " .. target)
	return aliased
end
local function rewrite(source: string, replacement: (string) -> string): string
	local pieces: { string } = {}
	local cursor = 1
	while cursor <= #source do
		local byte = source:byte(cursor)
		local comment = byte == 45 and source:byte(cursor + 1) == 45
		local start = if comment then 3 else 1
		local equals = source:match("^%[(=*)%[", cursor + start - 1)
		local finish: number? = nil
		if equals then
			local _, last = source:find("]" .. equals .. "]", cursor + start + #equals + 1, true)
			assert(last, "unterminated long source literal")
			finish = last
		elseif comment then
			finish = (source:find("\n", cursor, true) or (#source + 1)) - 1
		elseif byte == 34 or byte == 39 or byte == 96 then
			local quote = source:sub(cursor, cursor)
			local index = cursor + 1
			while index <= #source do
				if source:sub(index, index) == "\\" then
					index += 2
				elseif source:sub(index, index) == quote then
					finish = index
					break
				else
					index += 1
				end
			end
			assert(finish, "unterminated source string")
		end
		if finish then
			table.insert(pieces, source:sub(cursor, finish))
			cursor = finish + 1
		else
			local identifier = source:match("^[%a_][%w_]*", cursor)
			if
				identifier == "require"
				and source:sub(cursor - 1, cursor - 1) ~= "."
				and source:sub(cursor - 1, cursor - 1) ~= ":"
			then
				local prefix = source:match("^%s*%(?%s*", cursor + 7) or ""
				local at = cursor + 7 + #prefix
				local quote = source:sub(at, at)
				assert(quote == '"' or quote == "'", "place requires literal module imports")
				local ending = source:find(quote, at + 1, true)
				assert(ending, "unterminated module import")
				local target = source:sub(at + 1, ending - 1)
				assert(not target:find("\\", 1, true), "escaped module paths are unsupported")
				local consumed = ending
				if prefix:find("(", 1, true) then
					local suffix = source:match("^%s*%)", ending + 1)
					assert(suffix, "literal require must have one argument")
					consumed += #suffix
				end
				table.insert(pieces, replacement(target))
				cursor = consumed + 1
			elseif identifier then
				table.insert(pieces, identifier)
				cursor += #identifier
			else
				table.insert(pieces, source:sub(cursor, cursor))
				cursor += 1
			end
		end
	end
	return table.concat(pieces)
end
local function moduleExpression(path: string, rootName: string?): string
	local expression = 'game:GetService("ReplicatedStorage"):WaitForChild('
		.. string.format("%q", rootName or "VerifyModules")
		.. ")"
	for part in logical(path):gmatch "[^/]+" do
		expression ..= ":WaitForChild(" .. string.format("%q", part) .. ")"
	end
	return expression
end

type Addition = { path: { string }, item: string, unique: string? }

local function nameOf(item: Xml.Element): string?
	local properties = Xml.first(item, "Properties")
	if properties ~= nil then
		for _, property in properties.children do
			if property.attributes.name == "Name" then
				return property.text
			end
		end
	end
	return nil
end

local function wrap(classes: { string }, from: number, item: string): string
	local text = item
	for index = #classes, from, -1 do
		text = '<Item class="' .. classes[index] .. '">' .. text .. "</Item>"
	end
	return text
end

local function merge(base: string, additions: { Addition }): string
	assert(
		base:sub(1, 8) ~= "<roblox!",
		"base place is a binary place; only an XML place (.rbxlx) can be merged, save the base as XML"
	)
	local root = Xml.parse(base)
	assert(root.tag == "roblox", "base place is not an XML place")
	type Group = { path: { string }, items: { string }, names: { [string]: boolean } }
	local paths: { [string]: Group } = {}
	local groups: { Group } = {}
	for _, addition in additions do
		local key = table.concat(addition.path, "/")
		local group = paths[key]
		if group == nil then
			group = { path = addition.path, items = {}, names = {} }
			paths[key] = group
			table.insert(groups, group)
		end
		if addition.unique then
			assert(not group.names[addition.unique], "duplicate place addition: " .. addition.unique)
			group.names[addition.unique] = true
		end
		table.insert(group.items, addition.item)
	end
	local offsets: { number } = {}
	local inserts: { [number]: { string } } = {}
	for _, group in groups do
		local parent = root
		local depth = 1
		while depth <= #group.path do
			local found: Xml.Element? = nil
			for _, child in Xml.children(parent, "Item") do
				if child.attributes.class == group.path[depth] then
					found = child
					break
				end
			end
			if found == nil then
				break
			end
			parent = found
			depth += 1
		end
		if depth > #group.path then
			for _, child in Xml.children(parent, "Item") do
				local name = nameOf(child)
				assert(
					not name or not group.names[name],
					("base place already contains an instance named %s here"):format(tostring(name))
				)
			end
		end
		local at = assert(parent.closeStart, "base place has a self-closing container")
		local items = inserts[at]
		if items == nil then
			items = {}
			inserts[at] = items
			table.insert(offsets, at)
		end
		table.insert(items, wrap(group.path, depth, table.concat(group.items)))
	end
	table.sort(offsets)
	local pieces: { string } = {}
	local cursor = 1
	for _, at in offsets do
		table.insert(pieces, base:sub(cursor, at - 1))
		table.insert(pieces, table.concat(inserts[at]))
		cursor = at
	end
	table.insert(pieces, base:sub(cursor))
	return table.concat(pieces)
end

local function moduleTree(options: BundleOptions): string
	local rootName = options.rootName or "VerifyModules"
	assert(rootName ~= "", "place module root needs a name")
	local files: { [string]: string } = {}
	for _, root in options.roots do
		filesUnder(normalize(root), files)
	end
	local verbatim: { [string]: string } = options.verbatim or {}
	local mounted: { [string]: boolean } = {}
	for path in verbatim do
		mounted[logical(path)] = true
	end
	local modules: { string } = options.modules or {}
	for _, file in modules do
		files[normalize(file)] = fs.readFileToString(file)
	end
	local aliasCache: { [string]: { [string]: string } } = {}
	local explicitAliases = options.aliases
	local pending: { string } = {}
	for file in files do
		table.insert(pending, file)
	end
	local sources: { [string]: string } = {}
	local index = 1
	while index <= #pending do
		local file = pending[index]
		index += 1
		local name = logical(file)
		assert(sources[name] == nil, "duplicate module mount: " .. file)
		sources[name] = rewrite(files[file], function(import)
			local target = resolveTarget(file, import, explicitAliases, aliasCache)
			if mounted[logical(target)] then
				return "require(" .. moduleExpression(target, rootName) .. ")"
			end
			local resolved: string? = nil
			local candidates: { string } = if target:sub(-5) == ".luau"
				then { target }
				else { target .. ".luau", target .. "/init.luau" }
			for _, candidate in candidates do
				if files[candidate] ~= nil or fs.exists(candidate) then
					resolved = candidate
					break
				end
			end
			assert(resolved ~= nil, "unresolved fixture module " .. target)
			if files[resolved] == nil then
				files[resolved] = fs.readFileToString(resolved)
				table.insert(pending, resolved)
			end
			return "require(" .. moduleExpression(resolved, rootName) .. ")"
		end)
	end
	local children: { [string]: { string } } = { [""] = {} }
	local function ensure(name: string)
		if children[name] ~= nil then
			return
		end
		local parent = name:match "^(.*)/[^/]+$" or ""
		ensure(parent)
		children[name] = {}
		table.insert(children[parent], name)
	end
	for file in files do
		ensure(logical(file))
	end
	for path, source in verbatim do
		local name = logical(path)
		assert(name ~= "", "verbatim module needs a path")
		assert(sources[name] == nil, "duplicate module mount: " .. path)
		sources[name] = source
		ensure(name)
	end
	local function node(name: string): string
		local source = sources[name]
		local label = if name == "" then rootName else assert(name:match "[^/]+$")
		local pieces = {
			'<Item class="'
				.. (if source then "ModuleScript" else "Folder")
				.. '"><Properties><string name="Name">'
				.. xml(label)
				.. "</string>",
		}
		if source then
			table.insert(pieces, '<ProtectedString name="Source">' .. xml(source) .. "</ProtectedString>")
		end
		table.insert(pieces, "</Properties>")
		table.sort(children[name])
		for _, child in children[name] do
			table.insert(pieces, node(child))
		end
		table.insert(pieces, "</Item>")
		return table.concat(pieces)
	end
	return node ""
end

local function bundle(options: BundleOptions): string
	return '<roblox version="4">' .. moduleTree(options) .. "</roblox>"
end

local function build(options: Options)
	local path, clientSource = options.output, options.clientSource
	local rootName = options.rootName or "VerifyModules"
	local verbatim = table.clone(options.verbatim or {})
	if options.request ~= nil then
		assert(verbatim[Detached.REQUEST] == nil, "duplicate module mount: " .. Detached.REQUEST)
		verbatim[Detached.REQUEST] = Detached.requestSource(options.request)
	end
	local tree = moduleTree {
		roots = options.roots,
		modules = options.modules,
		verbatim = verbatim,
		rootName = rootName,
		aliases = options.aliases,
	}
	local clientItem = if clientSource
		then '<Item class="LocalScript"><Properties><string name="Name">VerifyClient</string><ProtectedString name="Source">'
			.. xml(clientSource)
			.. "</ProtectedString></Properties></Item>"
		else nil
	local serverItem = if options.serverSource
		then '<Item class="Script"><Properties><string name="Name">VerifyServer</string><ProtectedString name="Source">'
			.. xml(options.serverSource)
			.. "</ProtectedString></Properties></Item>"
		else nil
	local collector = '<Properties><string name="Name">VerifyEngineLogCollector</string><ProtectedString name="Source">'
		.. xml(Logs.source)
		.. "</ProtectedString></Properties></Item>"
	local clientCollector = if options.logCollectors then '<Item class="LocalScript">' .. collector else nil
	local serverCollector = if options.logCollectors then '<Item class="Script">' .. collector else nil
	local runner = '<Properties><string name="Name">VerifyRunner</string><ProtectedString name="Source">'
		.. xml(Detached.runnerSource(rootName))
		.. "</ProtectedString></Properties></Item>"
	local clientRunner = if options.request ~= nil then '<Item class="LocalScript">' .. runner else nil
	local serverRunner = if options.request ~= nil then '<Item class="Script">' .. runner else nil
	local bridges: { Client: string?, Server: string? } = options.bridges or {}
	local function bridge(class: string, module: string?): string?
		return if module ~= nil
			then '<Item class="'
				.. class
				.. '"><Properties><string name="Name">'
				.. Bridge.PREFIX
				.. '</string><ProtectedString name="Source">'
				.. xml(Bridge.scriptSource(moduleExpression(module, rootName)))
				.. "</ProtectedString></Properties></Item>"
			else nil
	end
	local clientBridge = bridge("LocalScript", bridges.Client)
	local serverBridge = bridge("Script", bridges.Server)
	if options.basePlace ~= nil then
		local additions: { Addition } = {
			{ path = { "ReplicatedStorage" }, item = tree, unique = rootName },
		}
		if clientItem then
			table.insert(additions, {
				path = { "StarterPlayer", "StarterPlayerScripts" },
				item = clientItem,
				unique = "VerifyClient",
			})
		end
		if serverItem then
			table.insert(additions, { path = { "ServerScriptService" }, item = serverItem, unique = "VerifyServer" })
		end
		if clientCollector and serverCollector then
			table.insert(additions, {
				path = { "StarterPlayer", "StarterPlayerScripts" },
				item = clientCollector,
				unique = "VerifyEngineLogCollector",
			})
			table.insert(additions, {
				path = { "ServerScriptService" },
				item = serverCollector,
				unique = "VerifyEngineLogCollector",
			})
		end
		if clientRunner and serverRunner then
			table.insert(additions, {
				path = { "StarterPlayer", "StarterPlayerScripts" },
				item = clientRunner,
				unique = "VerifyRunner",
			})
			table.insert(additions, { path = { "ServerScriptService" }, item = serverRunner, unique = "VerifyRunner" })
		end
		if clientBridge then
			table.insert(additions, {
				path = { "StarterPlayer", "StarterPlayerScripts" },
				item = clientBridge,
				unique = Bridge.PREFIX,
			})
		end
		if serverBridge then
			table.insert(additions, { path = { "ServerScriptService" }, item = serverBridge, unique = Bridge.PREFIX })
		end
		fs.writeStringToFile(path, merge(fs.readFileToString(options.basePlace), additions))
		return
	end
	fs.writeStringToFile(
		path,
		'<roblox version="4"><Item class="ReplicatedStorage">'
			.. tree
			.. "</Item>"
			.. '<Item class="Lighting"><Properties><token name="Technology">4</token></Properties></Item>'
			.. '<Item class="TextChatService"><Properties><token name="ChatVersion">1</token></Properties></Item>'
			.. '<Item class="StarterPlayer"><Item class="StarterPlayerScripts">'
			.. (clientItem or "")
			.. (clientCollector or "")
			.. (clientRunner or "")
			.. (clientBridge or "")
			.. "</Item></Item>"
			.. '<Item class="ServerScriptService">'
			.. (serverItem or "")
			.. (serverCollector or "")
			.. (serverRunner or "")
			.. (serverBridge or "")
			.. "</Item>"
			.. '<Item class="Workspace"><Item class="Part"><Properties><string name="Name">Floor</string><bool name="Anchored">true</bool><Vector3 name="size"><X>200</X><Y>1</Y><Z>200</Z></Vector3></Properties></Item><Item class="SpawnLocation"><Properties><bool name="Anchored">true</bool><CoordinateFrame name="CFrame"><X>0</X><Y>3</Y><Z>0</Z><R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>0</R12><R20>0</R20><R21>0</R21><R22>1</R22></CoordinateFrame></Properties></Item></Item></roblox>'
	)
end

return { build = build, bundle = bundle, moduleExpression = moduleExpression }
