--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local Paths = require "../core/path"
local Xml = require "../codec/xml"
local Bridge = require "./place-bridge"
local Detached = require "./studio-detached"
local Logs = require "./studio-logs"
local rewrite = require "./rewrite-imports"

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
type Addition = { path: { string }, item: string, unique: string? }

local XML_ESC = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
local CLIENT_PATH = { "StarterPlayer", "StarterPlayerScripts" }
local SERVER_PATH = { "ServerScriptService" }

local function normalize(path: string): string
	return Paths.collapse(path, "module path escapes its root")
end
local function xml(value: string): string
	return (value:gsub('[&<>"]', XML_ESC))
end
local function logical(path: string): string
	return (normalize(path):gsub("^/", ""):gsub("%.luau$", ""):gsub("/init$", ""))
end
local function scriptItem(class: string, name: string, source: string): string
	return ('<Item class="%s"><Properties><string name="Name">%s</string><ProtectedString name="Source">%s</ProtectedString></Properties></Item>'):format(
		class,
		xml(name),
		xml(source)
	)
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

local function readLuaurcAliases(directory: string): { [string]: string }
	local path = Paths.join(directory, ".luaurc")
	if not fs.exists(path) then
		return {}
	end
	local ok, decoded = pcall(json.deserialize, fs.readFileToString(path))
	local root = if ok then json.asObject(decoded) else nil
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
	if cache[directory] ~= nil then
		return cache[directory]
	end
	local merged: { [string]: string }, visited: { [string]: boolean } = {}, {}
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

local function resolveTarget(
	file: string,
	target: string,
	explicit: { [string]: string }?,
	cache: { [string]: { [string]: string } }
): string
	if target:sub(1, 1) == "." or target:sub(1, 6) == "@self/" then
		local own = file:gsub("%.luau$", "")
		own = if own == "init" then "" elseif own:sub(-5) == "/init" then own:sub(1, -6) else own
		local ref = if target:sub(1, 6) == "@self/"
			then (if own == "" then "." else own) .. "/" .. target:sub(7)
			else (own:match "^(.*)/[^/]+$" or ".") .. "/" .. target
		return normalize(ref)
	end
	local name, rest = target:match "^@([%w_%-]+)/(.*)$"
	if name == nil then
		name = target:match "^@([%w_%-]+)$"
	end
	local base = if name and name ~= "self"
		then ((if explicit then explicit[name] else nil) or aliasesFor(Paths.parent(file), cache)[name])
		else nil
	assert(base ~= nil, "external module is unavailable: " .. target)
	return normalize(if rest and rest ~= "" then Paths.join(base, rest) else base)
end

local function moduleExpression(path: string, rootName: string?): string
	local parts = {
		'game:GetService("ReplicatedStorage"):WaitForChild(' .. string.format("%q", rootName or "VerifyModules") .. ")",
	}
	for part in logical(path):gmatch "[^/]+" do
		parts[#parts + 1] = ":WaitForChild(" .. string.format("%q", part) .. ")"
	end
	return table.concat(parts)
end

local function nameOf(item: Xml.Element): string?
	local props = Xml.first(item, "Properties")
	if props ~= nil then
		for _, prop in props.children do
			if prop.attributes.name == "Name" then
				return prop.text
			end
		end
	end
	return nil
end

local function merge(base: string, additions: { Addition }): string
	assert(
		base:sub(1, 8) ~= "<roblox!",
		"base place is a binary place; only an XML place (.rbxlx) can be merged, save the base as XML"
	)
	local root = Xml.parse(base)
	assert(root.tag == "roblox", "base place is not an XML place")
	type Group = { path: { string }, items: { string }, names: { [string]: boolean } }
	local paths: { [string]: Group }, groups: { Group } = {}, {}
	for _, addition in additions do
		local key = table.concat(addition.path, "/")
		local group = paths[key]
		if group == nil then
			group = { path = addition.path, items = {}, names = {} }
			paths[key] = group
			groups[#groups + 1] = group
		end
		if addition.unique then
			assert(not group.names[addition.unique], "duplicate place addition: " .. addition.unique)
			group.names[addition.unique] = true
		end
		group.items[#group.items + 1] = addition.item
	end
	local offsets: { number }, inserts: { [number]: { string } } = {}, {}
	for _, group in groups do
		local parent, depth = root, 1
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
			offsets[#offsets + 1] = at
		end
		local wrapped = table.concat(group.items)
		for i = #group.path, depth, -1 do
			wrapped = '<Item class="' .. group.path[i] .. '">' .. wrapped .. "</Item>"
		end
		items[#items + 1] = wrapped
	end
	table.sort(offsets)
	local pieces: { string } = table.create<<string>>(#offsets * 2 + 1)
	local cursor = 1
	for _, at in offsets do
		pieces[#pieces + 1] = base:sub(cursor, at - 1)
		pieces[#pieces + 1] = table.concat(inserts[at])
		cursor = at
	end
	pieces[#pieces + 1] = base:sub(cursor)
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
	for _, file in options.modules or {} do
		files[normalize(file)] = fs.readFileToString(file)
	end
	local aliasCache: { [string]: { [string]: string } } = {}
	local pending: { string } = {}
	for file in files do
		pending[#pending + 1] = file
	end
	local sources: { [string]: string } = {}
	local index = 1
	while index <= #pending do
		local file = pending[index]
		index += 1
		local name = logical(file)
		assert(sources[name] == nil, "duplicate module mount: " .. file)
		sources[name] = rewrite(files[file], function(import)
			local target = resolveTarget(file, import, options.aliases, aliasCache)
			if mounted[logical(target)] then
				return "require(" .. moduleExpression(target, rootName) .. ")"
			end
			local resolved: string? = nil
			local candidates = if target:sub(-5) == ".luau"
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
				pending[#pending + 1] = resolved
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
		children[parent][#children[parent] + 1] = name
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
			pieces[#pieces + 1] = '<ProtectedString name="Source">' .. xml(source) .. "</ProtectedString>"
		end
		pieces[#pieces + 1] = "</Properties>"
		table.sort(children[name])
		for _, child in children[name] do
			pieces[#pieces + 1] = node(child)
		end
		pieces[#pieces + 1] = "</Item>"
		return table.concat(pieces)
	end
	return node ""
end

local function bundle(options: BundleOptions): string
	return '<roblox version="4">' .. moduleTree(options) .. "</roblox>"
end

local function build(options: Options)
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
	local bridges: { Client: string?, Server: string? } = options.bridges or {}
	local runnerSrc = if options.request ~= nil then Detached.runnerSource(rootName) else nil
	local clientItem = if options.clientSource
		then scriptItem("LocalScript", "VerifyClient", options.clientSource)
		else nil
	local serverItem = if options.serverSource then scriptItem("Script", "VerifyServer", options.serverSource) else nil
	local clientCollector = if options.logCollectors
		then scriptItem("LocalScript", "VerifyEngineLogCollector", Logs.source)
		else nil
	local serverCollector = if options.logCollectors
		then scriptItem("Script", "VerifyEngineLogCollector", Logs.source)
		else nil
	local clientRunner = if runnerSrc then scriptItem("LocalScript", "VerifyRunner", runnerSrc) else nil
	local serverRunner = if runnerSrc then scriptItem("Script", "VerifyRunner", runnerSrc) else nil
	local clientBridge = if bridges.Client
		then scriptItem("LocalScript", Bridge.PREFIX, Bridge.scriptSource(moduleExpression(bridges.Client, rootName)))
		else nil
	local serverBridge = if bridges.Server
		then scriptItem("Script", Bridge.PREFIX, Bridge.scriptSource(moduleExpression(bridges.Server, rootName)))
		else nil
	if options.basePlace ~= nil then
		local additions: { Addition } = { { path = { "ReplicatedStorage" }, item = tree, unique = rootName } }
		local function add(path: { string }, item: string?, unique: string)
			if item then
				additions[#additions + 1] = { path = path, item = item, unique = unique }
			end
		end
		add(CLIENT_PATH, clientItem, "VerifyClient")
		add(SERVER_PATH, serverItem, "VerifyServer")
		add(CLIENT_PATH, clientCollector, "VerifyEngineLogCollector")
		add(SERVER_PATH, serverCollector, "VerifyEngineLogCollector")
		add(CLIENT_PATH, clientRunner, "VerifyRunner")
		add(SERVER_PATH, serverRunner, "VerifyRunner")
		add(CLIENT_PATH, clientBridge, Bridge.PREFIX)
		add(SERVER_PATH, serverBridge, Bridge.PREFIX)
		fs.writeStringToFile(options.output, merge(fs.readFileToString(options.basePlace), additions))
		return
	end
	fs.writeStringToFile(
		options.output,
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
