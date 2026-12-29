--!strict

local Paths = require "../core/path"
local Shape = require "../core/shape"
local Types = require "./place-types"

type Instance = Types.Instance
type Engine = Types.Engine
type Mounted = Types.Mounted
type ProjectNode = {
	[string]: unknown,
	["$path"]: string?,
	["$className"]: string?,
	["$properties"]: { [string]: unknown }?,
	["$attributes"]: { [string]: unknown }?,
}
type Project = { globIgnorePaths: { string }?, emitLegacyScripts: boolean?, tree: ProjectNode }
export type Files = {
	read exists: (path: string) -> boolean,
	read fileType: (path: string) -> string,
	read listDirectory: (path: string) -> { { name: string, type: string } },
}
export type Opaque = { attribute: string?, fill: ((engine: Engine, object: Instance, path: string) -> ())? }
export type TreeDeps<B = unknown> = { cache: Types.Cache<B>, host: Types.Host<B>, files: Files, opaque: Opaque? }

local INIT_CLASSES: { [string]: string } = {
	["init.luau"] = "ModuleScript",
	["init.client.luau"] = "LocalScript",
	["init.server.luau"] = "Script",
}
local SCRIPT_SUFFIXES = {
	{ "^(.+)%.client%.luau$", "LocalScript" },
	{ "^(.+)%.server%.luau$", "Script" },
	{ "^(.+)%.luau$", "ModuleScript" },
}

local function globToPattern(glob: string): string
	local out, index = { "^" }, 1
	while index <= #glob do
		local char = string.sub(glob, index, index)
		if char == "*" and string.sub(glob, index + 1, index + 1) == "*" then
			out[#out + 1] = ".*"
			index += if string.sub(glob, index + 2, index + 2) == "/" then 3 else 2
		else
			out[#out + 1] = if char == "*"
				then "[^/]*"
				elseif char == "?" then "[^/]"
				elseif string.match(char, "[%^%$%(%)%%%.%[%]%+%-]") ~= nil then "%" .. char
				else char
			index += 1
		end
	end
	out[#out + 1] = "$"
	return table.concat(out)
end

local function ignored(path: string, patterns: { string }): boolean
	for _, pattern in patterns do
		if string.match(path, pattern) ~= nil then
			return true
		end
	end
	return false
end

local function scriptClass(fileName: string): (string?, string?)
	for _, suffix in SCRIPT_SUFFIXES do
		local base = string.match(fileName, suffix[1])
		if base ~= nil then
			return suffix[2], base
		end
	end
	return nil, nil
end

local function projectField(value: unknown, key: unknown): unknown
	assert(type(value) == "table", "expected project table")
	for name, item in value do
		if name == key then
			return item
		end
	end
	return nil
end

local function projectNode(value: unknown): ProjectNode
	local fields = Shape.record(value, "project node")
	local path, className = fields["$path"], fields["$className"]
	assert(path == nil or type(path) == "string", "project path must be a string")
	assert(className == nil or type(className) == "string", "project class must be a string")
	local node: ProjectNode = {}
	for key, item in fields do
		node[key] = item
	end
	node["$path"], node["$className"] = path, className
	if fields["$properties"] ~= nil then
		node["$properties"] = Shape.record(fields["$properties"], "project properties")
	end
	if fields["$attributes"] ~= nil then
		node["$attributes"] = Shape.record(fields["$attributes"], "project attributes")
	end
	return node
end

local function decodeProject(value: unknown): Project
	local fields = Shape.record(value, "project")
	local ignorePaths, paths: { string }? = fields.globIgnorePaths, nil
	if ignorePaths ~= nil then
		assert(type(ignorePaths) == "table", "project ignores must be an array")
		paths = {}
		for index, path in ignorePaths do
			assert(type(index) == "number" and type(path) == "string", "project ignore must be a string")
			paths[index] = path
		end
	end
	local legacy = fields.emitLegacyScripts
	assert(legacy == nil or type(legacy) == "boolean", "project legacy scripts must be a boolean")
	return { globIgnorePaths = paths, emitLegacyScripts = legacy, tree = projectNode(fields.tree) }
end

local function numbers(value: unknown, count: number): { number }
	assert(type(value) == "table" and #value == count, "invalid project datatype component count")
	local result: { number } = {}
	for index, component in value do
		assert(type(index) == "number" and type(component) == "number", "project datatype requires numeric components")
		result[index] = component
	end
	return result
end

local function projectValue(engine: Engine, declared: string?, value: unknown): unknown
	local category = if declared then string.match(declared, "^Enum%.(.+)$") else nil
	if category then
		local family = engine.datatypes.Enum[category]
		if type(value) == "string" then
			return family[value]
		elseif type(value) == "table" then
			local ordinal = Shape.record(value, "project enum").Enum
			for _, item in family:GetEnumItems() do
				if item.Value == ordinal then
					return item
				end
			end
		end
		error("project property requires a declared Enum." .. category)
	end
	if type(value) ~= "table" or declared == nil then
		return value
	end
	local explicit = Shape.record(value, "project datatype")[declared]
	local encoded = if explicit ~= nil then explicit else value
	if declared == "Color3" then
		local v = numbers(encoded, 3)
		return engine.datatypes.Color3.new(v[1], v[2], v[3])
	elseif declared == "Vector3" then
		local v = numbers(encoded, 3)
		return engine.datatypes.Vector3.new(v[1], v[2], v[3])
	elseif declared == "Vector2" then
		local v = numbers(encoded, 2)
		return engine.datatypes.Vector2.new(v[1], v[2])
	elseif declared == "CFrame" then
		local makeCFrame = engine.datatypes.CFrame.new
		if explicit == nil then
			local v = numbers(encoded, 12)
			return makeCFrame(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12])
		end
		assert(type(encoded) == "table", "project CFrame requires position and orientation")
		local frame = Shape.record(encoded, "project CFrame")
		local rows, p = frame.orientation, numbers(frame.position, 3)
		assert(type(rows) == "table" and #rows == 3, "project CFrame requires three rows")
		local x, y, z =
			numbers(projectField(rows, 1), 3), numbers(projectField(rows, 2), 3), numbers(projectField(rows, 3), 3)
		return makeCFrame(p[1], p[2], p[3], x[1], x[2], x[3], y[1], y[2], y[3], z[1], z[2], z[3])
	end
	return encoded
end

local function named(engine: Engine, className: string, name: string, parent: Instance): Instance
	local object = engine.newInstance(className, true)
	engine.environment.poke(object, "Name", name)
	object.Parent = parent
	return object
end

local function buildTree<B>(engine: Engine, projectPath: string, deps: TreeDeps<B>): Mounted
	local cache, files, opaque = deps.cache, deps.files, deps.opaque
	local project = decodeProject(deps.host.decodeJson(deps.host.readFile(projectPath)))
	local patterns: { string } = {}
	for _, glob in project.globIgnorePaths or {} do
		patterns[#patterns + 1] = globToPattern(glob)
	end
	local scripts: { Instance } = {}
	local sources: { [Instance]: string } = {}
	local baseDir = Paths.parent(projectPath)

	local function configure(object: Instance, node: ProjectNode)
		local properties, attributes = node["$properties"], node["$attributes"]
		if properties ~= nil then
			for key, value in properties do
				if type(key) ~= "string" then
					continue
				end
				local kind, mtype = engine.surface.memberKind, engine.surface.memberType
				if kind(object.ClassName, key) == "property" then
					engine.environment.poke(object, key, projectValue(engine, mtype(object.ClassName, key), value))
				elseif
					type(value) == "string"
					and kind(object.ClassName, key .. "Content") == "property"
					and mtype(object.ClassName, key .. "Content") == "Content"
				then
					engine.environment.poke(object, key .. "Content", engine.datatypes.Content.fromUri(value))
				end
			end
		end
		if attributes ~= nil then
			for key, value in attributes do
				object:SetAttribute(key, value)
			end
		end
	end

	local function makeScript(className: string, name: string, path: string, parent: Instance): Instance
		local modern = project.emitLegacyScripts == false and className ~= "ModuleScript"
		local object = engine.newInstance(if modern then "Script" else className, true)
		if modern then
			local ctx = if className == "LocalScript" then "Client" else "Server"
			engine.environment.poke(object, "RunContext", engine.datatypes.Enum.RunContext[ctx])
		end
		engine.environment.poke(object, "Name", name)
		object.Parent = parent
		sources[object] = path
		cache.read(path)
		if className ~= "ModuleScript" then
			scripts[#scripts + 1] = object
		end
		return object
	end

	local function mountPath(path: string, name: string, parent: Instance, explicit: boolean?): Instance?
		if explicit ~= true and ignored(path, patterns) or not files.exists(path) then
			return nil
		end
		if files.fileType(path) == "file" then
			local className = scriptClass(string.match(path, "([^/]+)$") or "")
			return if className then makeScript(className, name, path, parent) else nil
		end
		local entries = files.listDirectory(path)
		local container: Instance? = nil
		for _, entry in entries do
			local initClass = if entry.type == "file" then INIT_CLASSES[entry.name] else nil
			if initClass then
				container = makeScript(initClass, name, path .. "/" .. entry.name, parent)
			end
		end
		local directory = container or named(engine, "Folder", name, parent)
		for _, entry in entries do
			local childPath = path .. "/" .. entry.name
			if entry.type == "dir" then
				mountPath(childPath, entry.name, directory)
			elseif string.match(entry.name, "^init%.") == nil then
				local resolved, base = scriptClass(entry.name)
				if resolved and not ignored(childPath, patterns) then
					makeScript(resolved, base or "", childPath, directory)
				end
			end
		end
		return directory
	end

	local function mountNode(node: ProjectNode, name: string, parent: Instance?): Instance
		local object: Instance
		local className, path = node["$className"], node["$path"]
		if path then
			path = Paths.collapse(Paths.join(baseDir, Paths.normalize(path)))
		end
		if parent == nil then
			object = engine.game
		elseif path ~= nil then
			if string.match(path, "%.rbx[m]?[x]?$") ~= nil then
				object = named(engine, "Model", name, parent)
				if opaque ~= nil then
					if opaque.attribute ~= nil then
						object:SetAttribute(opaque.attribute, path)
					end
					if opaque.fill ~= nil then
						opaque.fill(engine, object, path)
					end
				end
			else
				object = mountPath(path, name, parent, true) or named(engine, className or "Folder", name, parent)
			end
		elseif parent == engine.game then
			object = engine.service(className or name)
		else
			object = named(engine, className or "Folder", name, parent)
		end
		configure(object, node)
		for key, value in node do
			if type(key) == "string" and string.sub(key, 1, 1) ~= "$" then
				mountNode(projectNode(value), key, object)
			end
		end
		return object
	end

	mountNode(project.tree, "", nil)
	return { root = engine.game, scripts = scripts, sources = sources }
end

return { buildTree = buildTree, globToPattern = globToPattern, named = named, scriptClass = scriptClass }
