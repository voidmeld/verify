--!strict

local E = require "../src/agent-eval"
local L = require "../src/lute"

export type Memory = {
	files: E.Files,
	contents: { [string]: string },
	directories: { [string]: boolean },
	put: (path: string, text: string) -> (),
}
export type StreamOptions = {
	session: string,
	turns: number,
	output: number,
	subtype: string?,
	cost: number?,
	result: boolean?,
}

local PNG = "\137PNG\r\n\26\npixels"

local function norm(path: string): string
	local v = path:gsub("\\", "/"):gsub("/+", "/")
	return if #v > 1 and v:sub(-1) == "/" then v:sub(1, -2) else v
end

local function memory(): Memory
	local contents: { [string]: string }, dirs: { [string]: boolean } = {}, { ["/"] = true }
	local function needParent(p: string)
		local parent = p:match "^(.*)/[^/]+$"
		assert(parent == nil or parent == "" or dirs[parent], ("no directory %s for %s"):format(parent or "", p))
	end
	local function mkdir(path: string)
		local built = ""
		for part in norm(path):gmatch "[^/]+" do
			built ..= "/" .. part
			assert(contents[built] == nil, built .. " is a file")
			dirs[built] = true
		end
	end
	local function moveTree<T>(store: { [string]: T }, src: string, dst: string?)
		local pre = src .. "/"
		for p, v in table.clone(store) do
			if p == src or p:sub(1, #pre) == pre then
				store[p] = nil
				if dst ~= nil then
					store[dst .. p:sub(#src + 1)] = v
				end
			end
		end
	end
	local function addEntries<T>(out: { E.Entry }, store: { [string]: T }, pre: string, kind: "file" | "directory")
		for p in store do
			if p:sub(1, #pre) == pre and p:find("/", #pre + 1, true) == nil then
				out[#out + 1] = { name = p:sub(#pre + 1), kind = kind }
			end
		end
	end
	local files: E.Files = {
		read = function(p: string): string
			return assert(contents[norm(p)], "no file " .. p)
		end,
		write = function(p: string, text: string)
			local v = norm(p)
			needParent(v)
			assert(not dirs[v], v .. " is a directory")
			contents[v] = text
		end,
		exists = function(p: string): boolean
			local v = norm(p)
			return contents[v] ~= nil or dirs[v] == true
		end,
		isDirectory = function(p: string): boolean
			return dirs[norm(p)] == true
		end,
		list = function(p: string): { E.Entry }
			local v = norm(p)
			assert(dirs[v], "no directory " .. p)
			local out: { E.Entry }, pre = {}, v .. "/"
			addEntries(out, contents, pre, "file")
			addEntries(out, dirs, pre, "directory")
			table.sort(out, function(a: E.Entry, b: E.Entry): boolean
				return a.name < b.name
			end)
			return out
		end,
		makeDirectory = mkdir,
		remove = function(p: string)
			local v = norm(p)
			moveTree(contents, v, nil)
			moveTree(dirs, v, nil)
		end,
		copy = function(from: string, to: string)
			local src, dst = assert(contents[norm(from)], "no file " .. from), norm(to)
			needParent(dst)
			contents[dst] = src
		end,
		move = function(from: string, to: string)
			local src, dst = norm(from), norm(to)
			needParent(dst)
			if contents[src] ~= nil then
				contents[dst], contents[src] = contents[src], nil
				return
			end
			assert(dirs[src], "no path " .. from)
			moveTree(contents, src, dst)
			moveTree(dirs, src, dst)
		end,
	}
	local function put(p: string, text: string)
		local parent = norm(p):match "^(.*)/[^/]+$"
		if parent ~= nil and parent ~= "" then
			mkdir(parent)
		end
		files.write(p, text)
	end
	return { files = files, contents = contents, directories = dirs, put = put }
end

local function hash(text: string): string
	return ("%08x%08x"):format(E.random.hash(text), E.random.hash("salt:" .. text))
end

local function loader(files: E.Files): E.Loader
	return { files = files, hash = hash, decodeJson = L.parse }
end

local function json(v: unknown): string
	return L.encode(v)
end

local function line(at: number?, body: unknown): E.Line
	return { at = at, text = if type(body) == "string" then body else L.encode(body) }
end

local function flag(argv: { string }, name: string): string
	return argv[assert(table.find(argv, name)) + 1]
end

local function verdict(choice: string, overall: string?): string
	local c: { [string]: unknown } = {}
	for _, item in E.judge.DEFAULT_RUBRIC.criteria do
		c[item.id] = choice
	end
	return json { criteria = c, overall = overall or choice, confidence = 0.8, reasons = { "the spacing is even" } }
end

local function comparison(aImgs: { string }, bImgs: { string }): E.JudgeComparison
	local function side(arm: string, paths: { string })
		local imgs: { { label: string, path: string } } = {}
		for i, p in paths do
			imgs[i] = { label = "screen-" .. i, path = p }
		end
		return { arm = arm, run = arm .. "-run", images = imgs }
	end
	return {
		id = "task/agent/seed-1/phone/treatment~baseline",
		task = "task",
		agent = "agent",
		seed = 1,
		device = "phone",
		deviceText = "phone, 844x390 pixels at scale 1, touch",
		brief = "Build a shop.",
		a = side("treatment", aImgs),
		b = side("baseline", bImgs),
	}
end

local function exec(stdout: string, started: boolean?, timedOut: boolean?, code: number?, err: string?): E.Execution
	return {
		started = if started ~= nil then started else true,
		exitcode = code or 0,
		timedOut = timedOut == true,
		unsupported = false,
		detail = "cannot start",
		stdout = stdout,
		stderr = err or "",
		lines = {},
		seconds = 1,
	}
end

local function stream(o: StreamOptions): { E.Line }
	local out: { E.Line }, at = {}, 0.5
	local function emit(t: number, ev: { [string]: unknown })
		ev.session_id = o.session
		out[#out + 1] = line(t, ev)
	end
	local mcps = { { name = "docs", status = "connected" } }
	emit(0.5, {
		type = "system",
		subtype = "init",
		model = "claude-opus-5-5",
		tools = { "Read", "Write" },
		mcp_servers = mcps,
		claude_code_version = "9.9.9",
	})
	for i = 1, o.turns do
		local id, tool = ("%s-message-%d"):format(o.session, i), ("%s-tool-%d"):format(o.session, i)
		local u = {
			input_tokens = 10,
			cache_creation_input_tokens = 100,
			cache_read_input_tokens = 1000,
			output_tokens = o.output,
		}
		at += 2
		emit(at, {
			type = "assistant",
			message = { id = id, role = "assistant", content = { { type = "text", text = "working" } }, usage = u },
		})
		emit(at + 0.1, {
			type = "assistant",
			message = {
				id = id,
				role = "assistant",
				content = { { type = "tool_use", id = tool, name = "Write", input = {} } },
				usage = u,
			},
		})
		at += 1
		emit(at, {
			type = "user",
			message = { role = "user", content = { { type = "tool_result", tool_use_id = tool, content = "ok" } } },
		})
	end
	if o.result ~= false then
		at += 0.5
		local u = {
			input_tokens = 10 * o.turns,
			cache_creation_input_tokens = 100 * o.turns,
			cache_read_input_tokens = 1000 * o.turns,
			output_tokens = o.output * o.turns,
		}
		emit(at, {
			type = "result",
			subtype = o.subtype or "success",
			is_error = o.subtype ~= nil and o.subtype ~= "success",
			num_turns = o.turns,
			duration_ms = at * 1000,
			duration_api_ms = o.turns * 1500,
			total_cost_usd = o.cost or 0.01 * o.turns,
			result = "done",
			usage = u,
			permission_denials = {},
		})
	end
	return out
end

return {
	PNG = PNG,
	memory = memory,
	loader = loader,
	hash = hash,
	json = json,
	line = line,
	flag = flag,
	verdict = verdict,
	comparison = comparison,
	exec = exec,
	stream = stream,
}
