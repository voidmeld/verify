--!strict

return [=[
local function template(templates, key)
	local node = templates[key]
	local count = node:GetAttribute("CloudParts")
	if not count then
		return node
	end
	local chunks = table.create(count)
	for i = 1, count do
		chunks[i] = node[tostring(i)].Value
	end
	task.wait()
	local bytes = game:GetService("EncodingService"):Base64Decode(buffer.fromstring(table.concat(chunks)))
	local roots = game:GetService("SerializationService"):DeserializeInstancesAsync(bytes)
	assert(#roots == 1, "invalid template archive")
	local asset = roots[1].Asset
	node:Destroy()
	asset.Name = key
	asset.Parent = templates
	roots[1]:Destroy()
	task.wait()
	return asset
end
return function(payload, runId, root)
	assert(payload.versions[tostring(game.PlaceId)] == tostring(game.PlaceVersion), "unexpected runner")
	local folder = root.VerifyModules
	folder.Parent = game.ReplicatedStorage
	local config = require(folder.CloudConfig)
	local core, bdd = config.core, config.bdd
	local src = config.src
	local registry = require(folder.Registry)
	local http = game:GetService("HttpService")
	local mark = {}
	local function clean(value)
		if type(value) ~= "table" then return value end
		local result = {}
		for key, child in value do
			if key ~= mark then result[key] = clean(child) end
		end
		return result
	end
	local json = {
		object = function(value) value[mark] = true return value end,
		serialize = function(value) return http:JSONEncode(clean(value)) end,
		deserialize = function(value) return http:JSONDecode(value) end,
	}
	local owner = coroutine.running()
	local pause, yieldable = {}, {[owner] = true}
	local last = os.clock()
	local function clock()
		if os.clock() - last > config.slice and coroutine.isyieldable() then
			local current = coroutine.running()
			if current == owner then
				task.wait()
				last = os.clock()
			elseif yieldable[current] then
				coroutine.yield(pause)
			end
		end
		return os.clock()
	end
	local threads = table.clone(coroutine)
	threads.resume = function(thread, ...)
		clock()
		yieldable[thread] = yieldable[coroutine.running()] and coroutine.isyieldable()
		local result = table.pack(coroutine.resume(thread, ...))
		while result[1] and result[2] == pause do
			clock()
			result = table.pack(coroutine.resume(thread))
		end
		yieldable[thread] = nil
		return table.unpack(result, 1, result.n)
	end
	local calls = 0
	local function check(...)
		calls += 1
		if calls >= 256 then
			calls = 0
			clock()
		end
		return assert(...)
	end
	local project
	local writes = {}
	if root:FindFirstChild("Project") then
		local index = http:JSONDecode(root.Project.Value)
		for _,id in index.modules do
			if root:FindFirstChild(id) then
				require(template(root,id))
			end
		end
		local function read(path)
			if writes[path] then return writes[path] end
			if path == config.reflection then return root.Reflection.Value end
			local doc = root.Documents:FindFirstChild(path)
			if doc then
				if path:match("%.rbxm$") then return buffer.tostring(game:GetService("EncodingService"):Base64Decode(buffer.fromstring(doc.Value))) end
				return doc.Value
			end
			return assert(index.modules[path], "unbundled project input " .. path)
		end
		local function kind(path)
			if writes[path] then return "file" end
			if index.directories[path] then return "dir" end
			if index.modules[path] or root.Documents:FindFirstChild(path) then return "file" end
		end
		local function identity(x) return x end
		local function list(value) if type(value) == "table" then return value end end
		json.asArray, json.asObject = list, list
		project = {
			Unavailable=setmetatable({}, {__index=function() error("unavailable host operation") end}),
			Files={
				writeStringToFile=function(path, text)
					assert(index.writable[path] and (writes[path] or not kind(path)), "unexpected project write")
					writes[path]=text
				end,
				readFileToString=read,
				exists=function(path) return kind(path) ~= nil end,
				type=kind,
				listDirectory=function(path) return assert(index.directories[path]) end,
			},
			Path={
				resolve=identity, format=identity,
				dirname=function() return src .. "/lute" end,
				join=function(a,b) return a .. "/" .. b end,
			},
			Compiler={
				compile=identity,
				load=function(token, name, environment)
					if name:sub(1,3)=="@./" then
						environment.type=environment.type or type
						environment.os=environment.os or os
						environment.utf8=environment.utf8 or utf8
						environment.print=environment.print or print
						environment.debug=environment.debug or debug
					end
					if folder:FindFirstChild("Expressions") then
						local expression = require(folder.Expressions)[token]
						if expression then return expression(environment,check) end
					end
					local path = name:gsub("^@",""):gsub("^%./","")
					if not index.modules[path] then
						for key,value in index.modules do
							if value == token then path=key break end
						end
					end
					local id = assert(index.modules[path], "missing project factory " .. path)
					assert(token == read(path), "modified project source " .. path)
					local factory = require(folder:FindFirstChild(id) or root[id])
					if type(factory) == "table" then
						return function() return factory[1](check) end
					end
					return factory(environment, check)
				end,
			},
		}
	end
	local snapshot
	local environment = {runtime = "roblox", runId = runId, commit = payload.commit, runner = tostring(game.PlaceId)}
	local function execute(group)
		writes = {}
		local test = bdd.surface({executor="cloud",environment=environment,capabilities={},ambientSource="group",now=clock})
		local original = test.expect
		test.expect = function(...)
			clock()
			return original(...)
		end
		test.module = function() return nil end
		local function clone(value,options,seen)
			if type(value) ~= "table" then return value end
			seen = seen or {}
			if seen[value] then return seen[value] end
			local copy = table.clone(value)
			seen[value] = copy
			for key,item in value do
				local dest = if options and options.cloneKeys then clone(key,options,seen) else key
				if dest ~= key then copy[key] = nil end
				copy[dest] = clone(item,options,seen)
			end
			return copy
		end
		local cache = {Test=test,Json=json,Table={deepClone=clone},Task=task}
		if project then
			for name, value in project do cache[name] = value end
		end
		if folder:FindFirstChild("Adapters") then
			for name, value in require(folder.Adapters)(cache, group) do
				assert(cache[name] == nil, "duplicate cloud adapter " .. name)
				cache[name] = value
			end
		end
		local loaded, loading = {}, {}
		local function load(id)
			clock()
			if loaded[id] or cache[id] then return cache[id] end
			assert(not loading[id], "cyclic group import " .. id)
			loading[id] = true
			if id == "Fixture" and project then
				local loader = registry[src .. "/lute/loader.luau"]
				cache.Fixture = {fixture=load(registry[src .. "/lute/fixture.luau"]),loader=if loader then load(loader) else nil}
			elseif id == "Fixture" then
				local api = load(registry[src .. "/roblox/reflection-snapshot.luau"])
				if not snapshot then
					snapshot = api.decode(json.deserialize(root.Reflection.Value))
				end
				cache.Fixture = { fixture = {
					load = function(path) assert(not path) return snapshot end,
					bridge = function(value, options) return api.bridge(value or snapshot, options) end,
				} }
			else
				local pair = require(folder:FindFirstChild(id) or template(root,id))
				cache[id] = pair[1](check,function(target)
					local child = pair[2][target]
					if not child and type(target) == "string" and config.dynamic and target:sub(1,#config.dynamic) == config.dynamic then
						local base = target:sub(#config.dynamic+1)
						child = registry[base .. ".luau"] or registry[base .. "/init.luau"]
					end
					return load(assert(child, "unresolved import " .. tostring(target) .. " in " .. id))
				end,threads)
			end
			loaded[id], loading[id] = true, nil
			return cache[id]
		end
		if config.seed then math.randomseed(config.seed) end
		if group.journey then
			local harness = core.createHarness({now=clock})
			test.useHarness(harness, function() load(assert(registry[group.paths[1]])) end)
			local reports = {}
			if group.cases then
				for _, id in group.cases do
					table.insert(reports,harness:run({executor="cloud",environment=environment,selection={ids={id}}}))
				end
			else
				table.insert(reports,harness:run({executor="cloud",environment=environment}))
			end
			return core.merge(reports,"cloud",environment)
		end
		local session = core.createSession({executor="cloud",environment=environment,now=clock,prefixCaseIds=true})
		for _, path in group.paths do
			session:open(path)
			test.useHarness(session:harness(), function() load(assert(registry[path])) end)
			session:close()
		end
		return session:run()
	end
	local results, timings = {}, table.clone(environment)
	for index, group in payload.groups do
		task.wait()
		local start = os.clock()
		local ok, report = xpcall(function() return execute(group) end,debug.traceback)
		if not ok then
			local problem = tostring(report)
			local h = core.createHarness({now=clock})
			h:case("registration",function() error(problem) end)
			report = h:run({executor="cloud",environment=environment})
		end
		timings[group.id] = tostring(os.clock()-start)
		for _, row in report.results do
			row.id = index .. "/" .. row.id
		end
		table.insert(results,report)
	end
	return core.merge(results,"cloud",timings)
end
]=]
