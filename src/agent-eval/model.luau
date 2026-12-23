--!strict

local Adapters = require "./adapters"
local Paths = require "../core/path"
local Schema = require "./schema"
local Services = require "./services"

type StudioConfig = { place: string, build: { string }, keep: boolean?, device: string? }
export type Budgets = { maxTurns: number?, maxOutputTokens: number?, maxCostUsd: number?, wallSeconds: number }
export type Rect = { x: number, y: number, width: number, height: number }
export type Device = { id: string, width: number, height: number, scale: number, input: { string }, safeArea: Rect? }
export type ArmSetup = {
	studio: StudioConfig?,
	overlay: { string },
	instructions: { string },
	mcp: string?,
	allowedTools: { string }?,
	disallowedTools: { string }?,
	env: { [string]: string },
}
export type CheckKind = "command" | "verify" | "audit"
export type ReportExpectation = { cases: { string }?, minimum: number?, exact: boolean? }
export type Check = {
	id: string,
	kind: CheckKind,
	argv: { string },
	required: boolean,
	after: { string },
	deadlineSeconds: number?,
	env: { [string]: string },
	perDevice: boolean,
	scores: boolean,
	dump: string?,
	audit: { [string]: unknown },
	report: ReportExpectation?,
}
export type Task = {
	id: string,
	title: string,
	tier: string,
	directory: string,
	brief: string,
	briefText: string,
	starter: string?,
	from: string?,
	arms: { [string]: ArmSetup },
	checks: { Check },
	devices: { Device },
	budgets: Budgets,
	digest: string,
}
export type Arm = { id: string, setup: ArmSetup }
export type Agent = { id: string, adapter: string, model: string?, options: { [string]: unknown } }
export type Suite = {
	id: string,
	directory: string,
	tasks: { Task },
	arms: { Arm },
	agents: { Agent },
	seeds: { number },
	parallelism: number,
	evidence: string?,
	judge: { [string]: unknown },
}
export type RunSpec = {
	id: string,
	path: string,
	task: Task,
	arm: Arm,
	agent: Agent,
	seed: number,
	order: number,
	parent: string?,
	digest: string,
}
export type Loader = { files: Services.Files, hash: (bytes: string) -> string, decodeJson: (text: string) -> unknown }
export type Selection = { tasks: { string }?, arms: { string }?, agents: { string }?, seeds: { number }? }

local SCHEMA_VERSION = 1
local CHECK_KINDS: { [string]: CheckKind } = { command = "command", verify = "verify", audit = "audit" }
local S = Schema
local str, optStr, idOf, num, optNum, flag = S.text, S.optionalText, S.identifier, S.number, S.optionalNumber, S.flag
local strs, optStrs, dict, expect = S.texts, S.optionalTexts, S.dictionary, S.expect

local function requirePath(files: Services.Files, directory: string, rel: string, label: string, kind: string): string
	local resolved = Paths.join(directory, rel)
	expect(
		if kind == "directory" then files.isDirectory(resolved) else files.exists(resolved),
		label,
		("names a missing %s %s"):format(kind, resolved)
	)
	return resolved
end
local function devices(value: unknown, label: string): { Device }
	local seen: { [string]: boolean } = {}
	return S.each(value, label, { "id", "width", "height", "scale", "input", "safeArea" }, function(raw, w): Device
		local id, safeArea: Rect? = idOf(raw.id, w .. ".id"), nil
		S.uniqueKey(seen, id, label)
		if not S.absent(raw.safeArea) then
			local r = S.record(raw.safeArea, w .. ".safeArea")
			S.only(r, w .. ".safeArea", { "x", "y", "width", "height" })
			safeArea = {
				x = num(r.x, w .. ".safeArea.x"),
				y = num(r.y, w .. ".safeArea.y"),
				width = num(r.width, w .. ".safeArea.width", 0),
				height = num(r.height, w .. ".safeArea.height", 0),
			}
		end
		return {
			id = id,
			width = num(raw.width, w .. ".width", 1, true),
			height = num(raw.height, w .. ".height", 1, true),
			scale = optNum(raw.scale, w .. ".scale", 0) or 1,
			input = strs(raw.input, w .. ".input"),
			safeArea = safeArea,
		}
	end)
end
local function budgets(value: unknown, label: string, base: Budgets?): Budgets
	local raw, inh: Budgets = S.optRecord(value, label), base or { wallSeconds = 1800 }
	S.only(raw, label, { "maxTurns", "maxOutputTokens", "maxCostUsd", "wallSeconds" })
	return {
		maxTurns = optNum(raw.maxTurns, label .. ".maxTurns", 1, true) or inh.maxTurns,
		maxOutputTokens = optNum(raw.maxOutputTokens, label .. ".maxOutputTokens", 1, true) or inh.maxOutputTokens,
		maxCostUsd = optNum(raw.maxCostUsd, label .. ".maxCostUsd", 0) or inh.maxCostUsd,
		wallSeconds = optNum(raw.wallSeconds, label .. ".wallSeconds", 1) or inh.wallSeconds,
	}
end
local function armSetup(value: unknown, label: string, directory: string, files: Services.Files): ArmSetup
	local raw = S.optRecord(value, label)
	S.only(raw, label, { "id", "overlay", "instructions", "mcp", "studio", "allowedTools", "disallowedTools", "env" })
	local studio: StudioConfig? = nil
	if not S.absent(raw.studio) then
		local c = S.record(raw.studio, label .. ".studio")
		S.only(c, label .. ".studio", { "place", "build", "keep", "device" })
		local cfg: StudioConfig = {
			place = str(c.place, label .. ".studio.place"),
			build = strs(c.build, label .. ".studio.build"),
			keep = flag(c.keep, label .. ".studio.keep", false),
			device = optStr(c.device, label .. ".studio.device"),
		}
		studio = cfg
	end
	local overlay: { string } = {}
	for i, path in strs(raw.overlay, label .. ".overlay") do
		overlay[i] = requirePath(files, directory, path, ("%s.overlay[%d]"):format(label, i), "path")
	end
	local instructions: { string }, decl, declMcp =
		{}, optStr(raw.instructions, label .. ".instructions"), optStr(raw.mcp, label .. ".mcp")
	if decl ~= nil then
		instructions[1] = files.read(requirePath(files, directory, decl, label .. ".instructions", "file"))
	end
	return {
		overlay = overlay,
		studio = studio,
		instructions = instructions,
		mcp = if declMcp ~= nil then requirePath(files, directory, declMcp, label .. ".mcp", "file") else nil,
		allowedTools = optStrs(raw.allowedTools, label .. ".allowedTools"),
		disallowedTools = optStrs(raw.disallowedTools, label .. ".disallowedTools"),
		env = dict(raw.env, label .. ".env"),
	}
end
local function merge(base: ArmSetup, extra: ArmSetup?): ArmSetup
	if extra == nil then
		return base
	end
	local overlay, instructions, env = table.clone(base.overlay), table.clone(base.instructions), table.clone(base.env)
	Adapters.pushAll(overlay, extra.overlay)
	Adapters.pushAll(instructions, extra.instructions)
	for k, v in extra.env do
		env[k] = v
	end
	return {
		overlay = overlay,
		instructions = instructions,
		mcp = extra.mcp or base.mcp,
		studio = extra.studio or base.studio,
		allowedTools = extra.allowedTools or base.allowedTools,
		disallowedTools = extra.disallowedTools or base.disallowedTools,
		env = env,
	}
end
local function checks(value: unknown, label: string): { Check }
	local known: { [string]: Check } = {}
	return S.each(value, label, {
		"id",
		"kind",
		"argv",
		"required",
		"after",
		"deadlineSeconds",
		"env",
		"perDevice",
		"scores",
		"dump",
		"audit",
		"report",
	}, function(raw, w): Check
		local kind = S.enum(raw.kind, w .. ".kind", CHECK_KINDS, "must be command, verify or audit")
		local argv, dump = strs(raw.argv, w .. ".argv"), optStr(raw.dump, w .. ".dump")
		if kind == "audit" then
			expect(dump ~= nil, w .. ".dump", "is required for an audit check")
			expect(#argv == 0, w .. ".argv", "is not used by an audit check")
		else
			expect(#argv > 0, w .. ".argv", "must name a command")
		end
		if kind == "verify" then
			local mentioned = false
			for _, word in argv do
				if string.find(word, "{report}", 1, true) ~= nil then
					mentioned = true
					break
				end
			end
			expect(mentioned, w .. ".argv", "must pass {report} to a verify check")
		end
		local id = idOf(raw.id, w .. ".id")
		expect(known[id] == nil, label, ("repeats %q"):format(id))
		local rep: ReportExpectation? = nil
		if not S.absent(raw.report) then
			local r = S.record(raw.report, w .. ".report")
			S.only(r, w .. ".report", { "cases", "minimum", "exact" })
			local parsed: ReportExpectation = {
				cases = optStrs(r.cases, w .. ".report.cases"),
				minimum = optNum(r.minimum, w .. ".report.minimum", 0, true),
				exact = if S.absent(r.exact) then nil else flag(r.exact, w .. ".report.exact", false),
			}
			rep = parsed
		elseif kind == "verify" then
			local defaultRep: ReportExpectation = { cases = nil, minimum = 1, exact = nil }
			rep = defaultRep
		end
		local check: Check = {
			id = id,
			kind = kind,
			argv = argv,
			required = flag(raw.required, w .. ".required", true),
			after = strs(raw.after, w .. ".after"),
			deadlineSeconds = optNum(raw.deadlineSeconds, w .. ".deadlineSeconds", 1),
			env = dict(raw.env, w .. ".env"),
			perDevice = flag(raw.perDevice, w .. ".perDevice", false),
			scores = flag(raw.scores, w .. ".scores", false),
			dump = dump,
			audit = S.optRecord(raw.audit, w .. ".audit"),
			report = rep,
		}
		for _, depId in check.after do
			local dep = known[depId]
			expect(
				dep ~= nil,
				("%s.%s.after"):format(label, id),
				("names %q, which is not an earlier check"):format(depId)
			)
			expect(
				assert(dep).kind ~= "audit" or kind == "audit",
				("%s.%s.after"):format(label, id),
				"cannot run a command after an audit check"
			)
		end
		known[id] = check
		return check
	end)
end
local function manifest(files: Services.Files, hash: (string) -> string, root: string): string
	local entries: { string } = {}
	local function walk(directory: string, prefix: string)
		local listed = files.list(directory)
		table.sort(listed, function(l: Services.Entry, r: Services.Entry)
			return l.name < r.name
		end)
		for _, entry in listed do
			local path, rel =
				Paths.join(directory, entry.name), if prefix == "" then entry.name else prefix .. "/" .. entry.name
			if entry.kind == "directory" then
				walk(path, rel)
			else
				table.insert(entries, rel .. ":" .. hash(files.read(path)))
			end
		end
	end
	if files.isDirectory(root) then
		walk(root, "")
	else
		table.insert(entries, Paths.leaf(root) .. ":" .. hash(files.read(root)))
	end
	return table.concat(entries, "\n")
end
local function appendSetupPieces(pieces: { string }, setup: ArmSetup, files: Services.Files, hash: (string) -> string)
	for _, path in setup.overlay do
		table.insert(pieces, manifest(files, hash, path))
	end
	Adapters.pushAll(pieces, setup.instructions)
	if setup.mcp ~= nil then
		table.insert(pieces, files.read(setup.mcp))
	end
end
local function decodeTask(
	value: unknown,
	directory: string,
	defaults: { budgets: Budgets, devices: { Device }, arms: { [string]: boolean } },
	loader: Loader
): Task
	local files, raw = loader.files, S.record(value, "task")
	local label = "task " .. tostring(raw.id)
	S.only(
		raw,
		label,
		{ "schemaVersion", "id", "title", "tier", "brief", "starter", "from", "arms", "checks", "devices", "budgets" }
	)
	expect(
		num(raw.schemaVersion, label .. ".schemaVersion", 1, true) == SCHEMA_VERSION,
		label .. ".schemaVersion",
		("must be %d"):format(SCHEMA_VERSION)
	)
	local id, brief =
		idOf(raw.id, label .. ".id"),
		requirePath(files, directory, str(raw.brief, label .. ".brief"), label .. ".brief", "file")
	local starterName, from =
		optStr(raw.starter, label .. ".starter"), if S.absent(raw.from) then nil else idOf(raw.from, label .. ".from")
	expect((starterName == nil) ~= (from == nil), label, "must declare exactly one of starter or from")
	local starter, arms: { [string]: ArmSetup } =
		if starterName ~= nil then requirePath(files, directory, starterName, label .. ".starter", "directory") else nil,
		{}
	if not S.absent(raw.arms) then
		for armId, setup in S.record(raw.arms, label .. ".arms") do
			expect(defaults.arms[armId] == true, label .. ".arms", ("names an undeclared arm %q"):format(armId))
			arms[armId] = armSetup(setup, ("%s.arms.%s"):format(label, armId), directory, files)
		end
	end
	local declaredDevices, taskChecks =
		devices(raw.devices, label .. ".devices"), checks(raw.checks, label .. ".checks")
	local taskDevices = if #declaredDevices > 0 then declaredDevices else defaults.devices
	if #taskDevices == 0 then
		for _, check in taskChecks do
			expect(not check.perDevice, label .. ".checks", "uses perDevice checks but the task has no devices")
		end
	end
	local briefText = files.read(brief)
	local pieces: { string } = { S.canonical(raw), briefText }
	if starter ~= nil then
		table.insert(pieces, manifest(files, loader.hash, starter))
	end
	for _, armId in S.sortedKeys(arms) do
		appendSetupPieces(pieces, arms[armId], files, loader.hash)
	end
	return {
		id = id,
		title = str(raw.title, label .. ".title"),
		tier = optStr(raw.tier, label .. ".tier") or "default",
		directory = directory,
		brief = brief,
		briefText = briefText,
		starter = starter,
		from = from,
		arms = arms,
		checks = taskChecks,
		devices = taskDevices,
		budgets = budgets(raw.budgets, label .. ".budgets", defaults.budgets),
		digest = loader.hash(table.concat(pieces, "\n\0\n")),
	}
end
local function order(tasks: { Task }): { Task }
	local byId: { [string]: Task }, result: { Task }, state: { [string]: string }, trail: { string } = {}, {}, {}, {}
	for _, task in tasks do
		expect(byId[task.id] == nil, "suite.tasks", ("repeats task %q"):format(task.id))
		byId[task.id] = task
	end
	local function visit(task: Task)
		if state[task.id] == "done" then
			return
		end
		expect(
			state[task.id] ~= "active",
			"suite.tasks",
			("has a follow-up cycle: %s"):format(table.concat(trail, " -> "))
		)
		state[task.id] = "active"
		if task.from ~= nil then
			local parent = byId[task.from]
			expect(parent ~= nil, "task " .. task.id .. ".from", ("names an unknown task %q"):format(task.from))
			table.insert(trail, assert(parent).id)
			visit(assert(parent))
			table.remove(trail)
		end
		state[task.id] = "done"
		table.insert(result, task)
	end
	for _, task in tasks do
		trail[1] = task.id
		visit(task)
	end
	return result
end
local function decodeSuite(value: unknown, path: string, loader: Loader): Suite
	local files, directory, raw = loader.files, Paths.parent(path), S.record(value, "suite")
	S.only(raw, "suite", {
		"schemaVersion",
		"id",
		"tasks",
		"arms",
		"agents",
		"seeds",
		"parallelism",
		"evidence",
		"budgets",
		"devices",
		"judge",
	})
	expect(
		num(raw.schemaVersion, "suite.schemaVersion", 1, true) == SCHEMA_VERSION,
		"suite.schemaVersion",
		("must be %d"):format(SCHEMA_VERSION)
	)
	local armIds: { [string]: boolean }, agentIds: { [string]: boolean } = {}, {}
	local arms = S.each(raw.arms, "suite.arms", nil, function(rec, w): Arm
		local id = idOf(rec.id, w .. ".id")
		S.uniqueKey(armIds, id, "suite.arms", ("repeats arm %q"):format(id))
		return { id = id, setup = armSetup(rec, w, directory, files) }
	end)
	expect(#arms > 0, "suite.arms", "must declare at least one arm")
	local agents = S.each(raw.agents, "suite.agents", { "id", "adapter", "model", "options" }, function(rec, w): Agent
		local id = idOf(rec.id, w .. ".id")
		S.uniqueKey(agentIds, id, "suite.agents")
		return {
			id = id,
			adapter = str(rec.adapter, w .. ".adapter"),
			model = optStr(rec.model, w .. ".model"),
			options = S.optRecord(rec.options, w .. ".options"),
		}
	end)
	expect(#agents > 0, "suite.agents", "must declare at least one agent")
	local seeds: { number }, seenSeeds: { [number]: boolean } = {}, {}
	for i, item in S.list(raw.seeds, "suite.seeds") do
		local seed = num(item, ("suite.seeds[%d]"):format(i), 0, true)
		S.uniqueKey(seenSeeds, seed, "suite.seeds", ("repeats seed %d"):format(seed))
		seeds[i] = seed
	end
	if #seeds == 0 then
		seeds = { 1 }
	end
	local defaults, tasks: { Task } =
		{
			budgets = budgets(raw.budgets, "suite.budgets", nil),
			devices = devices(raw.devices, "suite.devices"),
			arms = armIds,
		}, {}
	for i, item in strs(raw.tasks, "suite.tasks") do
		local taskDir = Paths.join(directory, item)
		local taskFile = Paths.join(taskDir, "task.json")
		expect(files.exists(taskFile), ("suite.tasks[%d]"):format(i), ("has no task.json at %s"):format(taskFile))
		tasks[i] = decodeTask(loader.decodeJson(files.read(taskFile)), taskDir, defaults, loader)
	end
	expect(#tasks > 0, "suite.tasks", "must list at least one task directory")
	local evidence = optStr(raw.evidence, "suite.evidence")
	return {
		id = idOf(raw.id, "suite.id"),
		directory = directory,
		tasks = order(tasks),
		arms = arms,
		agents = agents,
		seeds = seeds,
		parallelism = optNum(raw.parallelism, "suite.parallelism", 1, true) or 1,
		evidence = if evidence ~= nil then Paths.join(directory, evidence) else nil,
		judge = S.optRecord(raw.judge, "suite.judge"),
	}
end
local function runPath(task: string, arm: string, agent: string, seed: number): string
	return ("runs/%s/%s/%s/seed-%d"):format(task, arm, agent, seed)
end
local function plan(suite: Suite, loader: Loader, selection: Selection?): { RunSpec }
	local chosen: Selection = selection or {}
	local function wanted(list: { string }?, id: string): boolean
		return list == nil or table.find(list, id) ~= nil
	end
	local armDigests: { [string]: string }, agentDigests: { [string]: string } = {}, {}
	for _, arm in suite.arms do
		local pieces: { string } = {}
		appendSetupPieces(pieces, arm.setup, loader.files, loader.hash)
		table.insert(
			pieces,
			S.canonical {
				studio = arm.setup.studio,
				allowedTools = arm.setup.allowedTools,
				disallowedTools = arm.setup.disallowedTools,
				env = arm.setup.env,
			}
		)
		armDigests[arm.id] = loader.hash(table.concat(pieces, "\n\0\n"))
	end
	for _, agent in suite.agents do
		agentDigests[agent.id] =
			S.canonical { id = agent.id, adapter = agent.adapter, model = agent.model, options = agent.options }
	end
	local result: { RunSpec }, byKey: { [string]: RunSpec }, counter = {}, {}, 0
	for seedIndex, seed in suite.seeds do
		if chosen.seeds ~= nil and table.find(chosen.seeds, seed) == nil then
			continue
		end
		local seedText = tostring(seed)
		for _, task in suite.tasks do
			local keepTask = wanted(chosen.tasks, task.id)
			for _, agent in suite.agents do
				if not wanted(chosen.agents, agent.id) then
					continue
				end
				for offset = 0, #suite.arms - 1 do
					local arm = suite.arms[(offset + seedIndex - 1) % #suite.arms + 1]
					if not wanted(chosen.arms, arm.id) then
						continue
					end
					local key = ("%s/%s/%s/%d"):format(task.id, arm.id, agent.id, seed)
					local parent = if task.from ~= nil
						then byKey[("%s/%s/%s/%d"):format(task.from, arm.id, agent.id, seed)]
						else nil
					local spec: RunSpec = {
						id = key,
						path = runPath(task.id, arm.id, agent.id, seed),
						task = task,
						arm = { id = arm.id, setup = merge(arm.setup, task.arms[arm.id]) },
						agent = agent,
						seed = seed,
						order = 0,
						parent = if parent ~= nil then parent.id else nil,
						digest = loader.hash(table.concat({
							key,
							task.digest,
							armDigests[arm.id],
							agentDigests[agent.id],
							seedText,
							if parent ~= nil then parent.digest else "",
						}, "\n")),
					}
					byKey[key] = spec
					if keepTask then
						counter += 1
						spec.order = counter
						table.insert(result, spec)
					end
				end
			end
		end
	end
	return result
end

return {
	SCHEMA_VERSION = SCHEMA_VERSION,
	decodeSuite = decodeSuite,
	plan = plan,
	runPath = runPath,
	merge = merge,
	manifest = manifest,
	devices = devices,
	checks = checks,
}
