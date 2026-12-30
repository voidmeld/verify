--!strict

local fs = require "@std/fs"
local Base64 = require "../codec/base64"
local Paths = require "../core/path"
local Place = require "./place"
local Wire = require "./wire"
local rewrite = require "./rewrite-imports"
local Entry = require "./cloud-entry"

local Bundle = {}
type Record = { [string]: unknown }
type Map = { [string]: string }
type Flags = { [string]: boolean }
export type Project = {
	mounts: { string },
	dataModules: Flags?,
	manifests: Map?,
	fixtures: { string }?,
	documents: Map,
	directories: { [string]: { { name: string, type: string } } }?,
	writable: Flags?,
	expressions: { string }?,
}
export type Options = {
	src: string,
	aliases: Map,
	surfaces: Map,
	model: (Record, string) -> (),
	imports: ((string, string) -> { string })?,
	resolve: ((string, string) -> string?)?,
	extra: ((string, string) -> { string })?,
	project: ((Map, Flags) -> Project?)?,
	adapters: string?,
	dynamicPrefix: string?,
	reflection: string?,
	seed: number?,
	sliceSeconds: number?,
	moduleBytes: number?,
	maxBytes: number?,
}

local function safe(path: string)
	assert(
		path ~= "" and Paths.contained(path) and Paths.collapse(path) == path and not path:find("\\", 1, true),
		"unsafe cloud path " .. path
	)
end
Bundle.safe = safe

local function stringValue(value: string): Record
	return { ["$className"] = "StringValue", ["$properties"] = { Value = value } }
end

function Bundle.binary(path: string): boolean
	return path:match "%.rbxm$" ~= nil or path:match "%.bin$" ~= nil
end

function Bundle.document(path: string, bytes: string): Record
	if not Bundle.binary(path) then
		return stringValue(bytes)
	end
	local node = stringValue(Base64.encode(bytes))
	node["$attributes"] = { Base64 = true }
	return node
end

local SUPPLIED = [[
game workspace Workspace script require getfenv setfenv Instance typeof type print warn task wait spawn delay tick time elapsedTime os utf8 debug shared _G UserSettings
Vector2 Vector3 Vector2int16 Vector3int16 CFrame Ray Region3 RaycastParams Random DateTime OverlapParams Color3 BrickColor UDim UDim2 Rect NumberRange NumberSequence NumberSequenceKeypoint ColorSequence ColorSequenceKeypoint Font TweenInfo Content FloatCurveKey Path2DControlPoint Enum
]]
local BUILTINS: Map = { ["@std/tableext"] = "Table", ["@std/task"] = "Task", ["@std/json"] = "Json" }
local FIXTURE_IMPORTS: Map = { ["@std/fs"] = "Files", ["@std/path"] = "Path", ["@lute/luau"] = "Compiler" }

function Bundle.guard(source: string): string
	return if source:find "type%s+function%s+" then "_check" else "assert"
end

function Bundle.factory(source: string): string
	local bindings = { "return function(_environment, " .. Bundle.guard(source) .. ")" }
	for name in SUPPLIED:gmatch "%S+" do
		if source:find(name, 1, true) then
			bindings[#bindings + 1] = "local " .. name .. " = _environment." .. name
		end
	end
	bindings[#bindings + 1] = "return function(...)\n" .. source .. "\nend end"
	return table.concat(bindings, "\n")
end

function Bundle.archive(bytes: string): Record
	local encoded = Base64.encode(bytes)
	local width = 128 * 1024
	local count = math.ceil(#encoded / width)
	local archive: Record = { ["$className"] = "Folder", ["$attributes"] = { CloudParts = count } }
	for i = 1, count do
		archive[tostring(i)] = stringValue(encoded:sub((i - 1) * width + 1, i * width))
	end
	return archive
end

local function mountProject(project: Project, tree: Record, files: Map, data: Map, emit: (string, string) -> ())
	local modules: Map = {}
	local directories: { [string]: { { name: string, type: string } } } = table.clone(project.directories or {})
	local count = 0
	local function mount(path: string, fixture: boolean?)
		safe(path)
		if modules[path] or directories[path] or (path:match "%.verify%.luau$" and not fixture) then
			return
		end
		if fs.type(path) == "dir" then
			local entries = {}
			directories[path] = entries
			for _, entry in fs.listDirectory(path) do
				local child = path .. "/" .. entry.name
				mount(child)
				if modules[child] or directories[child] then
					entries[#entries + 1] = { name = entry.name, type = entry.type }
				end
			end
		elseif path:match "%.luau$" then
			if project.dataModules and project.dataModules[path] and data[path] then
				modules[path] = data[path]
				return
			end
			count += 1
			local id = "Place" .. count
			modules[path] = id
			emit(id, Bundle.factory(fs.readFileToString(path)))
		end
	end
	local function visit(node: Record, root: boolean)
		for key, child in node do
			if key == "$path" and type(child) == "string" and not root then
				mount(child)
			elseif key:sub(1, 1) ~= "$" and type(child) == "table" then
				visit(Wire.record(child), false)
			end
		end
	end
	local documents = table.clone(project.documents)
	for path, text in project.manifests or {} do
		assert(not documents[path], "duplicate cloud manifest")
		documents[path] = text
		visit(Wire.record(Wire.record(Wire.parse(text)).tree), true)
	end
	for _, path in project.mounts do
		mount(path)
	end
	for _, path in project.fixtures or {} do
		mount(path, true)
	end
	local documentTree: Record = { ["$className"] = "Folder" }
	for path, bytes in documents do
		safe(path)
		documentTree[path] = Bundle.document(path, bytes)
	end
	tree.Documents = documentTree
	tree.Project =
		stringValue(Wire.encode { modules = modules, directories = directories, writable = project.writable or {} })
	if project.expressions then
		local expressions = { "return {" }
		for _, body in project.expressions do
			expressions[#expressions + 1] = ("[%q]=(function() %s end)(),"):format(body, Bundle.factory(body))
		end
		files["Expressions.luau"] = table.concat(expressions, "\n") .. "}"
	end
end

function Bundle.imports(options: Options, path: string, source: string): { string }
	if options.imports then
		return options.imports(path, source)
	end
	local targets: { string } = {}
	rewrite(source, function(target: string)
		targets[#targets + 1] = target
		return ""
	end)
	return targets
end

function Bundle.resolve(options: Options, file: string, target: string): string
	local override = if options.resolve then options.resolve(file, target) else nil
	if override or BUILTINS[target] then
		return override or BUILTINS[target]
	end
	local prefix = options.src .. "/lute/"
	if file:sub(1, #prefix) == prefix and FIXTURE_IMPORTS[target] then
		return FIXTURE_IMPORTS[target]
	end
	local own = file:gsub("%.luau$", ""):gsub("/init$", "")
	local alias, rest = target:match "^@([%w_%-]+)/?(.*)$"
	local base = if alias
		then (if alias == "self"
			then own
			else assert(options.aliases[alias], file .. " requires host import " .. target))
		else (assert(target:sub(1, 1) == ".", "expected relative import " .. target) and Paths.parent(own))
	local stem = Paths.collapse(Paths.join(base, rest or target), "cloud import escapes root")
	for _, path in { stem .. ".luau", stem .. "/init.luau" } do
		safe(path)
		if options.surfaces[path] then
			return options.surfaces[path]
		end
		if fs.exists(path) and fs.type(path) == "file" then
			return path
		end
	end
	error(file .. " missing " .. target)
end

function Bundle.build(paths: { string }, directory: string, options: Options): string
	assert(#paths > 0, "empty cloud selection")
	local src = options.src
	safe(src)
	local files: Map = {}
	local tree: Record = { ["$className"] = "Folder" }
	local moduleBytes = options.moduleBytes or 1024 * 1024
	local function emit(id: string, body: string)
		if #body <= moduleBytes then
			files[id .. ".luau"] = body
		else
			local file, model = directory .. "/" .. id .. ".luau", directory .. "/" .. id .. ".rbxm"
			fs.writeStringToFile(file, body)
			options.model({ ["$className"] = "Folder", Asset = { ["$path"] = file } }, model)
			tree[id] = Bundle.archive(fs.readFileToString(model))
		end
	end
	local services: Flags, ids: Map, data: Map = {}, {}, {}
	local registry = { "return {" }
	local function add(path: string): string
		if not path:match "%.luau$" then
			services[path] = true
			return path
		end
		if ids[path] then
			return ids[path]
		end
		safe(path)
		local id = "M" .. #registry
		ids[path] = id
		registry[#registry + 1] = ("[%q]=%q,"):format(path, id)
		local source = fs.readFileToString(path)
		local targets = Bundle.imports(options, path, source)
		if #targets == 0 then
			data[path] = id
		end
		local edges: { string } = table.create<<string>>(#targets)
		for i, target in targets do
			edges[i] = ("[%q]=%q,"):format(target, add(Bundle.resolve(options, path, target)))
		end
		if options.extra then
			for _, child in options.extra(path, source) do
				add(child)
			end
		end
		local threads = if path == src .. "/roblox/scheduler.luau" then "coroutine" else "_threads"
		emit(
			id,
			("return {function(%s, require, %s, game, workspace, script, Color3, Instance, Enum, Vector3, Vector2, CFrame, ...)\n%s\nend, {%s}}"):format(
				Bundle.guard(source),
				threads,
				source,
				table.concat(edges)
			)
		)
		return id
	end
	for _, path in paths do
		assert(path:match "%.luau$", "expected a Luau spec")
		add(path)
	end
	local project = if options.project then options.project(ids, services) else nil
	if project then
		if services.Fixture then
			add(src .. "/lute/fixture.luau")
		end
		mountProject(project, tree, files, data, emit)
	elseif services.Fixture then
		add(src .. "/roblox/reflection-snapshot.luau")
	end
	if services.Fixture then
		local snapshot = assert(options.reflection, "supply a reflection snapshot")
		safe(snapshot)
		tree.Reflection = stringValue(fs.readFileToString(snapshot))
	end
	if options.adapters then
		files["Adapters.luau"] = options.adapters
	end
	files["Registry.luau"] = table.concat(registry, "\n") .. "}"
	local core, bdd = src .. "/core/init.luau", src .. "/bdd.luau"
	local function literal(v: string?): string
		return if v then ("%q"):format(v) else "nil"
	end
	files["CloudConfig.luau"] = ("return {src=%q, core=require(%s), bdd=require(%s), reflection=%s, dynamic=%s, seed=%s, slice=%s}"):format(
		src,
		Place.moduleExpression(core),
		Place.moduleExpression(bdd),
		literal(options.reflection),
		literal(options.dynamicPrefix),
		tostring(options.seed),
		tostring(options.sliceSeconds or 0.4)
	)
	local modules, entry, output =
		directory .. "/VerifyModules.rbxmx", directory .. "/Checks.luau", directory .. "/bundle.rbxm"
	fs.writeStringToFile(modules, Place.bundle { roots = {}, modules = { core, bdd }, verbatim = files })
	fs.writeStringToFile(entry, Entry)
	tree.VerifyModules, tree.Checks = { ["$path"] = modules }, { ["$path"] = entry }
	options.model(tree, output)
	local size = fs.metadata(output).size
	assert(
		size > 0 and (not options.maxBytes or size <= options.maxBytes),
		("cloud model outside input budget (%d bytes)"):format(size)
	)
	return output
end

return Bundle
