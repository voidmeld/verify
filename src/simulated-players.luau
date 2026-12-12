--!strict

local Core = require "./core"

export type Record = { [string]: unknown }
export type Transition = "respawn" | "disconnect" | "rejoin"

export type Authority = {
	name: string,
	players: number,
	prepare: () -> (),
	act: (player: number, input: Record) -> unknown,
	serve: (input: Record) -> unknown,
	lifecycle: ((player: number, transition: Transition) -> boolean)?,
	project: (player: number) -> Record,
	facts: () -> Record,
	now: () -> number,
}

export type Session = {
	context: Core.Context,
	players: number,
	act: (player: number, input: Record) -> unknown,
	serve: (input: Record) -> unknown,
	lifecycle: (player: number, transition: Transition) -> boolean,
	view: (player: number) -> Record,
	facts: () -> Record,
	note: (name: string, value: number | string) -> (),
}

export type Scenario = {
	id: string,
	name: string,
	world: () -> Authority,
	run: (session: Session) -> (),
	timeoutSeconds: number?,
	limitations: { string }?,
}

export type Run = { report: Core.Report, notes: { [string]: { [string]: number | string } } }

local SimulatedPlayers = {}

SimulatedPlayers.EXECUTOR = "simulated-multiplayer"
SimulatedPlayers.MAX_PLAYERS = 64

local function same(value: unknown): unknown
	return value
end

local function record(value: unknown): Record
	assert(type(value) == "table", "a record is required")
	local out: Record = {}
	for key, item in value do
		if type(key) == "string" then
			out[key] = item
		end
	end
	return out
end

local function field(container: unknown, key: unknown): unknown
	if type(container) ~= "table" then
		return nil
	end
	for candidate, item in container do
		if candidate == key then
			return item
		end
	end
	return nil
end

local function items(value: unknown): { unknown }
	local out: { unknown } = {}
	if type(value) == "table" then
		for _, item in value do
			table.insert(out, item)
		end
	end
	return out
end

local function copy(value: unknown): unknown
	if type(value) ~= "table" then
		return value
	end
	local result: { [unknown]: unknown } = {}
	for key, item in value do
		result[key] = copy(item)
	end
	return result
end

local actOperation = Core.operation { kind = "action", name = "simulated.act", input = record, output = same }
local viewOperation = Core.operation { kind = "query", name = "simulated.view", input = same, output = record }
local factsOperation = Core.operation { kind = "query", name = "simulated.facts", input = same, output = record }
local lifecycleOperation =
	Core.operation { kind = "action", name = "simulated.lifecycle", input = record, output = same }

SimulatedPlayers.operations = table.freeze {
	act = actOperation,
	view = viewOperation,
	facts = factsOperation,
	lifecycle = lifecycleOperation,
}
SimulatedPlayers.record = record
SimulatedPlayers.field = field
SimulatedPlayers.items = items

function SimulatedPlayers.actor(player: number): string
	return "client-" .. tostring(player)
end

function SimulatedPlayers.playerOf(actor: string, players: number): number?
	local digits = string.match(actor, "^client%-(%d+)$")
	local index = if digits ~= nil then tonumber(digits) else nil
	if index == nil or index < 1 or index > players then
		return nil
	end
	return index
end

local function serve(authority: Authority)
	assert(
		authority.players >= 1 and authority.players <= SimulatedPlayers.MAX_PLAYERS and authority.players % 1 == 0,
		"a simulated world needs between 1 and " .. SimulatedPlayers.MAX_PLAYERS .. " players"
	)
	authority.prepare()
	local views: { [number]: Record } = {}
	local offline: { [number]: boolean } = {}
	local replications = 0
	local function replicate()
		replications += 1
		for player = 1, authority.players do
			if offline[player] then
				views[player] = nil
			else
				views[player] = record(copy(authority.project(player)))
			end
		end
	end
	replicate()
	local capabilities = { "action:simulated.act", "query:simulated.view", "query:simulated.facts" }
	if authority.lifecycle ~= nil then
		table.insert(capabilities, "action:simulated.lifecycle")
	end
	local environment: { [string]: string } =
		{ host = "simulator", authority = authority.name, players = tostring(authority.players) }
	return {
		capabilities = capabilities,
		environment = environment,
		invoke = function(actor: string, name: string, payload: unknown): unknown
			if name == factsOperation.name then
				assert(actor == "server", "only the server reads authority facts")
				local facts = record(copy(authority.facts()))
				facts.replications = replications
				return facts
			end
			if name == viewOperation.name then
				local player = SimulatedPlayers.playerOf(actor, authority.players)
				assert(player ~= nil, "a replicated view belongs to a simulated client, not " .. actor)
				assert(not offline[player], "disconnected client " .. actor)
				return copy(views[player])
			end
			if name == lifecycleOperation.name then
				assert(actor == "server", "only the server changes client lifecycle")
				local lifecycle = assert(authority.lifecycle, "the world does not support lifecycle transitions")
				local input = record(payload)
				local player, transition = input.player, input.transition
				assert(
					type(player) == "number" and player % 1 == 0 and player >= 1 and player <= authority.players,
					"unknown simulated player"
				)
				assert(
					transition == "respawn" or transition == "disconnect" or transition == "rejoin",
					"unknown transition"
				)
				if (transition == "rejoin") ~= (offline[player] == true) or not lifecycle(player, transition) then
					return false
				end
				offline[player] = transition == "disconnect"
				replicate()
				return true
			end
			assert(name == actOperation.name, "unknown simulated operation " .. tostring(name))
			local input = record(payload)
			local result: unknown
			if actor == "server" then
				result = authority.serve(input)
			else
				local player = SimulatedPlayers.playerOf(actor, authority.players)
				assert(player ~= nil, "unknown simulated actor " .. actor)
				assert(not offline[player], "disconnected client " .. actor)
				result = authority.act(player, input)
			end
			replicate()
			return result
		end,
	}
end

local function format(notes: { [string]: number | string }): string
	local names: { string } = {}
	for name in notes do
		table.insert(names, name)
	end
	table.sort(names)
	local lines: { string } = {}
	for _, name in names do
		table.insert(lines, name .. "=" .. tostring(notes[name]))
	end
	return table.concat(lines, "\n")
end

function SimulatedPlayers.run(scenarios: { Scenario }, clock: (() -> number)?): Run
	local byId: { [string]: Scenario } = {}
	local cases: { Core.NamedCase } = {}
	local notes: { [string]: { [string]: number | string } } = {}
	local worlds: { [string]: Authority } = {}
	for _, scenario in scenarios do
		assert(byId[scenario.id] == nil, "duplicate simulated scenario " .. scenario.id)
		byId[scenario.id] = scenario
		notes[scenario.id] = {}
		table.insert(cases, {
			id = scenario.id,
			name = scenario.name,
			timeoutSeconds = scenario.timeoutSeconds or 600,
			limitations = scenario.limitations
				or {
					"Simulated clients act through the real server authority and read replicated views; no native client, rendering or network latency.",
				},
			run = function(context)
				local own = assert(notes[scenario.id])
				local session: Session = {
					context = context,
					players = assert(worlds[scenario.id], "the simulated world was not bound").players,
					act = function(player: number, input: Record): unknown
						return context:perform(SimulatedPlayers.actor(player), actOperation, input)
					end,
					serve = function(input: Record): unknown
						return context:perform("server", actOperation, input)
					end,
					lifecycle = function(player: number, transition: Transition): boolean
						return context:perform(
							"server",
							lifecycleOperation,
							{ player = player, transition = transition }
						) == true
					end,
					view = function(player: number): Record
						return record(context:perform(SimulatedPlayers.actor(player), viewOperation, nil))
					end,
					facts = function(): Record
						return record(context:perform("server", factsOperation, nil))
					end,
					note = function(name: string, value: number | string)
						own[name] = value
					end,
				}
				scenario.run(session)
				if next(own) ~= nil then
					context:attach("readings.txt", "text/plain", format(own))
				end
			end,
		})
	end
	local report = Core.runCases(cases, {
		executor = SimulatedPlayers.EXECUTOR,
		bind = function(context)
			local scenario = assert(byId[context.id], "no simulated scenario " .. context.id)
			local world = scenario.world()
			worlds[context.id] = world
			local served = serve(world)
			return {
				name = SimulatedPlayers.EXECUTOR,
				capabilities = served.capabilities,
				environment = served.environment,
				now = world.now,
				invoke = function(request): unknown
					return served.invoke(request.actor, request.name, request.payload)
				end,
			}
		end,
	}, clock or os.clock)
	return { report = report, notes = notes }
end

function SimulatedPlayers.failures(run: Run): { string }
	local messages: { string } = {}
	for _, result in run.report.results do
		for _, failure in result.failures do
			table.insert(messages, result.id .. ": " .. failure.message)
		end
		if result.status ~= "passed" and #result.failures == 0 then
			table.insert(messages, result.id .. ": " .. result.status)
		end
	end
	return messages
end

return table.freeze(SimulatedPlayers)
