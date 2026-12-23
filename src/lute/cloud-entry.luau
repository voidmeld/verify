--!strict

return [=[
local encoding, serializer, http = game:GetService("EncodingService"), game:GetService("SerializationService"), game:GetService("HttpService")
local function template(templates, key)
	local node = templates[key]
	local count = node:GetAttribute("CloudParts")
	if not count then return node end
	local chunks = table.create(count)
	for i = 1, count do chunks[i] = node[tostring(i)].Value end
	task.wait()
	local roots = serializer:DeserializeInstancesAsync(encoding:Base64Decode(buffer.fromstring(table.concat(chunks))))
	assert(#roots == 1, "invalid template archive")
	local asset = roots[1].Asset
	node:Destroy()
	asset.Name, asset.Parent = key, templates
	roots[1]:Destroy()
	task.wait()
	return asset
end
return function(payload, runId, root)
	assert(payload.versions[tostring(game.PlaceId)] == tostring(game.PlaceVersion), "unexpected runner")
	local folder = root.VerifyModules
	folder.Parent = game.ReplicatedStorage
	local config, registry, mark = require(folder.CloudConfig), require(folder.Registry), {}
	local core, bdd, src = config.core, config.bdd, config.src
	local function clean(v)
		if type(v) ~= "table" then return v end
		local r = {}
		for k, c in v do if k ~= mark then r[k] = clean(c) end end
		return r
	end
	local json = {
		object = function(v) v[mark] = true return v end,
		serialize = function(v) return http:JSONEncode(clean(v)) end,
		deserialize = function(v) return http:JSONDecode(v) end,
	}
	local owner, pause, last, calls = coroutine.running(), {}, os.clock(), 0
	local yieldable = {[owner] = true}
	local function clock()
		if os.clock() - last > config.slice and coroutine.isyieldable() then
			local cur = coroutine.running()
			if cur == owner then task.wait() last = os.clock() elseif yieldable[cur] then coroutine.yield(pause) end
		end
		return os.clock()
	end
	local threads = table.clone(coroutine)
	threads.resume = function(thread, ...)
		clock()
		yieldable[thread] = yieldable[coroutine.running()] and coroutine.isyieldable()
		local r = table.pack(coroutine.resume(thread, ...))
		while r[1] and r[2] == pause do clock() r = table.pack(coroutine.resume(thread)) end
		yieldable[thread] = nil
		return table.unpack(r, 1, r.n)
	end
	local function check(...)
		calls += 1
		if calls >= 256 then calls = 0 clock() end
		return assert(...)
	end
	local project, writes, snapshot = nil, {}, nil
	if root:FindFirstChild("Project") then
		local index = http:JSONDecode(root.Project.Value)
		for _, id in index.modules do if root:FindFirstChild(id) then require(template(root, id)) end end
		local function read(p)
			if writes[p] then return writes[p] end
			if p == config.reflection then return root.Reflection.Value end
			local doc = root.Documents:FindFirstChild(p)
			if doc then return if doc:GetAttribute("Base64") then buffer.tostring(encoding:Base64Decode(buffer.fromstring(doc.Value))) else doc.Value end
			return assert(index.modules[p], "unbundled project input " .. p)
		end
		local function kind(p)
			if writes[p] then return "file" elseif index.directories[p] then return "dir" elseif index.modules[p] or root.Documents:FindFirstChild(p) then return "file" end
		end
		local function idFn(x) return x end
		local function list(v) if type(v) == "table" then return v end end
		json.asArray, json.asObject = list, list
		project = {
			Unavailable = setmetatable({}, {__index = function() error("unavailable host operation") end}),
			Files = {
				writeStringToFile = function(p, t) assert(index.writable[p] and (writes[p] or not kind(p)), "unexpected project write") writes[p] = t end,
				readFileToString = read, exists = function(p) return kind(p) ~= nil end, type = kind,
				listDirectory = function(p) return assert(index.directories[p]) end,
			},
			Path = { resolve = idFn, format = idFn, dirname = function() return src .. "/lute" end, join = function(a, b) return a .. "/" .. b end },
			Compiler = {
				compile = idFn,
				load = function(tok, name, env)
					if name:sub(1, 3) == "@./" then env.type, env.os, env.utf8, env.print, env.debug = env.type or type, env.os or os, env.utf8 or utf8, env.print or print, env.debug or debug end
					if folder:FindFirstChild("Expressions") then local e = require(folder.Expressions)[tok] if e then return e(env, check) end end
					local p = name:gsub("^@", ""):gsub("^%./", "")
					if not index.modules[p] then for k, v in index.modules do if v == tok then p = k break end end end
					local id = assert(index.modules[p], "missing project factory " .. p)
					assert(tok == read(p), "modified project source " .. p)
					local fac = require(folder:FindFirstChild(id) or root[id])
					return if type(fac) == "table" then function() return fac[1](check) end else fac(env, check)
				end,
			},
		}
	end
	local env = { runtime = "roblox", runId = runId, commit = payload.commit, runner = tostring(game.PlaceId) }
	local function clone(v, o, seen)
		if type(v) ~= "table" then return v end
		seen = seen or {}
		if seen[v] then return seen[v] end
		local c = table.clone(v)
		seen[v] = c
		for k, item in v do
			local d = if o and o.cloneKeys then clone(k, o, seen) else k
			if d ~= k then c[k] = nil end
			c[d] = clone(item, o, seen)
		end
		return c
	end
	local function execute(group)
		writes = {}
		local test = bdd.surface({ executor = "cloud", environment = env, capabilities = {}, ambientSource = "group", now = clock })
		local orig = test.expect
		test.expect = function(...) clock() return orig(...) end
		test.module = function() return nil end
		local cache = { Test = test, Json = json, Table = { deepClone = clone }, Task = task }
		if project then for k, v in project do cache[k] = v end end
		if folder:FindFirstChild("Adapters") then
			for k, v in require(folder.Adapters)(cache, group) do assert(cache[k] == nil, "duplicate cloud adapter " .. k) cache[k] = v end
		end
		local loaded, loading = {}, {}
		local function load(id)
			clock()
			if loaded[id] or cache[id] then return cache[id] end
			assert(not loading[id], "cyclic group import " .. id)
			loading[id] = true
			if id == "Fixture" and project then
				local ldr = registry[src .. "/lute/loader.luau"]
				cache.Fixture = { fixture = load(registry[src .. "/lute/fixture.luau"]), loader = if ldr then load(ldr) else nil }
			elseif id == "Fixture" then
				local api = load(registry[src .. "/roblox/reflection-snapshot.luau"])
				snapshot = snapshot or api.decode(json.deserialize(root.Reflection.Value))
				cache.Fixture = { fixture = { load = function(p) assert(not p) return snapshot end, bridge = function(v, o) return api.bridge(v or snapshot, o) end } }
			else
				local pair = require(folder:FindFirstChild(id) or template(root, id))
				cache[id] = pair[1](check, function(target)
					local child = pair[2][target]
					if not child and type(target) == "string" and config.dynamic and target:sub(1, #config.dynamic) == config.dynamic then
						local base = target:sub(#config.dynamic + 1)
						child = registry[base .. ".luau"] or registry[base .. "/init.luau"]
					end
					return load(assert(child, "unresolved import " .. tostring(target) .. " in " .. id))
				end, threads)
			end
			loaded[id], loading[id] = true, nil
			return cache[id]
		end
		if config.seed then math.randomseed(config.seed) end
		if group.journey then
			local h = core.createHarness({ now = clock })
			test.useHarness(h, function() load(assert(registry[group.paths[1]])) end)
			local reports = {}
			if group.cases then
				for _, id in group.cases do reports[#reports + 1] = h:run({ executor = "cloud", environment = env, selection = { ids = { id } } }) end
			else reports[1] = h:run({ executor = "cloud", environment = env }) end
			return core.merge(reports, "cloud", env)
		end
		local session = core.createSession({ executor = "cloud", environment = env, now = clock, prefixCaseIds = true })
		for _, p in group.paths do session:open(p) test.useHarness(session:harness(), function() load(assert(registry[p])) end) session:close() end
		return session:run()
	end
	local results, timings = table.create(#payload.groups), table.clone(env)
	for i, g in payload.groups do
		task.wait()
		local start = os.clock()
		local ok, rep = xpcall(function() return execute(g) end, debug.traceback)
		if not ok then
			local prob, h = tostring(rep), core.createHarness({ now = clock })
			h:case("registration", function() error(prob) end)
			rep = h:run({ executor = "cloud", environment = env })
		end
		timings[g.id] = tostring(os.clock() - start)
		for _, row in rep.results do row.id = i .. "/" .. row.id end
		results[i] = rep
	end
	return core.merge(results, "cloud", timings)
end
]=]
