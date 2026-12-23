--!strict
local Shape = require "../core/shape"
local Experience = require "../core/operations"
local Registries = require "./experience-registry"
local Types = require "../core/types"
local engineGlobals = require "./engine-globals/read"

export type Context = "server" | "client"
export type Engine = {
	studio: boolean,
	context: Context,
	placeId: number,
	gameId: number,
	version: string,
	now: () -> number,
	simulated: boolean?,
}
export type Endpoint = Registries.Endpoint
export type Registry = Registries.Registry
export type WireRequest = {
	kind: "action" | "query",
	actor: string,
	name: string,
	payload: unknown,
	remainingSeconds: number,
}
export type Envelope = { id: string, request: WireRequest }
export type Response = {
	id: string,
	actor: string,
	kind: "action" | "query",
	name: string,
	ok: boolean,
	value: unknown,
	error: string?,
}
export type Transport = { exchange: (Envelope) -> unknown, close: (() -> ())? }
export type Remote = {
	InvokeServer: (self: Remote, envelope: Envelope) -> unknown,
	InvokeClient: (self: Remote, player: unknown, envelope: Envelope) -> unknown,
}
export type Options = {
	engine: Engine,
	actor: string,
	actors: { [string]: Context },
	registry: Registry,
	capabilities: { string }?,
	transport: Transport?,
	maxInFlight: number?,
	sleep: ((number) -> ())?,
	capture: ((actor: string, checkpoint: string) -> { Types.Artifact })?,
	judge: ((Experience.JudgmentRequest) -> Experience.Judgment)?,
}
type RunService = {
	IsStudio: (self: RunService) -> boolean,
	IsRunning: (self: RunService) -> boolean,
	IsServer: (self: RunService) -> boolean,
	IsClient: (self: RunService) -> boolean,
}
type DataModel = { PlaceId: number, GameId: number, GetService: (self: DataModel, name: string) -> RunService }
type Globals = { game: DataModel?, version: (() -> string)? }

local fin, P = Shape.finite, "experience-host: "
local function rec(v: unknown): { [string]: unknown }
	assert(type(v) == "table", P .. "expected a request or response record")
	return Shape.record(v, "experience-host record")
end
local function nativeEngine(): Engine
	local g: Globals = engineGlobals()
	local dm, ver = g.game, g.version
	assert(dm ~= nil and ver ~= nil, P .. "Roblox engine is unavailable")
	local svc = dm:GetService "RunService"
	assert(svc:IsRunning(), P .. "Roblox simulation is not running")
	local srv, cli = svc:IsServer(), svc:IsClient()
	assert(srv ~= cli, P .. "run in a live Roblox server or client context")
	return {
		studio = svc:IsStudio(),
		context = if srv then "server" else "client",
		placeId = dm.PlaceId,
		gameId = dm.GameId,
		version = ver(),
		now = os.clock,
	}
end
local function endpoint<T>(
	decode: (unknown) -> T,
	body: (T, Experience.Request) -> unknown,
	requires: { string }?
): Endpoint
	return {
		requires = requires,
		run = function(payload: unknown, req: Experience.Request): unknown
			return body(decode(payload), req)
		end,
	}
end
local function request(v: unknown): Experience.Request
	local f = rec(v)
	assert(f.kind == "action" or f.kind == "query", P .. "invalid operation kind")
	assert(type(f.actor) == "string" and f.actor ~= "", P .. "missing actor")
	assert(type(f.name) == "string" and f.name ~= "", P .. "missing operation name")
	assert(type(f.deadline) == "number" and fin(f.deadline), P .. "invalid request deadline")
	return {
		kind = if f.kind == "action" then "action" else "query",
		actor = f.actor,
		name = f.name,
		payload = f.payload,
		deadline = f.deadline,
	}
end
local function wireRequest(v: unknown, now: number): Experience.Request
	local f = rec(v)
	assert(
		type(f.remainingSeconds) == "number" and fin(f.remainingSeconds) and f.remainingSeconds > 0,
		P .. "invalid remaining request budget"
	)
	return request {
		kind = f.kind,
		actor = f.actor,
		name = f.name,
		payload = f.payload,
		deadline = now + f.remainingSeconds,
	}
end
local function capSet(caps: { string }): { [string]: true }
	local out: { [string]: true } = {}
	for _, c in caps do
		out[c] = true
	end
	return out
end
local function respondReq(
	reg: Registry,
	avail: { [string]: true },
	now: () -> number,
	actor: string,
	v: unknown,
	inv: Experience.Request
): Response
	local f = rec(v)
	assert(type(f.id) == "string" and f.id ~= "", P .. "missing request identity")
	assert(inv.actor == actor, P .. "request reached the wrong actor")
	local ok, res: unknown = pcall(function(): unknown
		assert(now() < inv.deadline, P .. "request deadline expired")
		local out = Registries.dispatch(reg, avail, inv)
		assert(now() < inv.deadline, P .. "request exceeded its deadline")
		return out
	end)
	return {
		id = f.id,
		actor = actor,
		kind = inv.kind,
		name = inv.name,
		ok = ok,
		value = if ok then res else nil,
		error = if ok then nil else tostring(res),
	}
end
local function respond(reg: Registry, caps: { string }, now: () -> number, actor: string, v: unknown): Response
	return respondReq(reg, capSet(caps), now, actor, v, wireRequest(rec(v).request, now()))
end
local function remoteTransport(
	ctx: Context,
	remote: Remote,
	actors: { [string]: Context },
	playerFor: ((string) -> unknown)?
): Transport
	assert(ctx == "client" or playerFor ~= nil, P .. "server routing requires a player resolver")
	return {
		exchange = function(env: Envelope): unknown
			if ctx == "client" then
				assert(actors[env.request.actor] == "server", P .. "client transport only routes to the server")
				return remote:InvokeServer(env)
			end
			assert(actors[env.request.actor] == "client", P .. "server transport only routes to a client")
			local player = assert(playerFor, P .. "server routing requires a player resolver")(env.request.actor)
			assert(player ~= nil, P .. "target player is unavailable")
			return remote:InvokeClient(player, env)
		end,
	}
end
local function remoteResponder(
	reg: Registry,
	caps: { string },
	now: () -> number,
	actor: string,
	auth: (unknown, Experience.Request) -> boolean
): (unknown, unknown) -> Response
	local avail = capSet(caps)
	return function(caller: unknown, env: unknown): Response
		local inv = wireRequest(rec(env).request, now())
		assert(auth(caller, inv), P .. "remote caller is unauthorized")
		return respondReq(reg, avail, now, actor, env, inv)
	end
end
local function create(opts: Options): Experience.Host
	local eng = opts.engine
	assert(eng.context == "server" or eng.context == "client", P .. "invalid engine context")
	assert(type(eng.studio) == "boolean", P .. "missing Studio or Player identity")
	assert(fin(eng.placeId) and eng.placeId >= 0, P .. "invalid place identity")
	assert(fin(eng.gameId) and eng.gameId >= 0, P .. "invalid game identity")
	assert(type(eng.version) == "string" and eng.version ~= "", P .. "missing engine version")
	assert(opts.actors[opts.actor] == eng.context, P .. "local actor does not match engine context")
	for a, c in opts.actors do
		assert(a ~= "" and (c == "server" or c == "client"), P .. "invalid actor context")
	end
	assert(type(eng.now) == "function" and fin(eng.now()), P .. "invalid engine clock")
	local limit = opts.maxInFlight or 16
	assert(fin(limit) and limit >= 1 and limit % 1 == 0, P .. "invalid in-flight limit")
	local caps = table.clone(opts.capabilities or {})
	local hostName = if eng.simulated then "roblox-simulator" elseif eng.studio then "roblox-studio" else "roblox-player"
	caps[#caps + 1], caps[#caps + 1] = "roblox-" .. eng.context, hostName
	if opts.capture ~= nil then
		caps[#caps + 1] = "capture"
	end
	if opts.judge ~= nil then
		caps[#caps + 1] = "judgment"
	end
	for _, c in Registries.capabilities(opts.registry) do
		caps[#caps + 1] = c
	end
	local avail: { [string]: true } = {}
	for _, c in caps do
		assert(c ~= "", P .. "empty capability")
		assert(c ~= "capture" or opts.capture ~= nil, P .. "capture capability needs a supplied capture")
		assert(c ~= "judgment" or opts.judge ~= nil, P .. "judgment capability needs a supplied reviewer")
		avail[c] = true
	end
	local closed, seq, inFlight, capFn, judgeFn = false, 0, 0, opts.capture, opts.judge
	local function ready(actor: string)
		assert(not closed, P .. "host is closed")
		assert(opts.actors[actor] ~= nil, P .. "unknown actor " .. actor)
	end
	return {
		name = hostName,
		capabilities = caps,
		now = eng.now,
		sleep = opts.sleep,
		environment = {
			["roblox.context"] = eng.context,
			["roblox.version"] = eng.version,
			["roblox.placeId"] = tostring(eng.placeId),
			["roblox.gameId"] = tostring(eng.gameId),
		},
		invoke = function(inv: Experience.Request): unknown
			ready(inv.actor)
			inv = request(inv)
			assert(eng.now() < inv.deadline, P .. "request deadline expired")
			assert(inFlight < limit, P .. "in-flight request limit exceeded")
			inFlight += 1
			local ok, out: unknown = pcall(function(): unknown
				if inv.actor == opts.actor then
					return Registries.dispatch(opts.registry, avail, inv)
				end
				local tr = assert(opts.transport, P .. "another actor requires a supplied transport")
				seq += 1
				local id = opts.actor .. ":" .. tostring(seq)
				local f = rec(tr.exchange {
					id = id,
					request = {
						kind = inv.kind,
						actor = inv.actor,
						name = inv.name,
						payload = inv.payload,
						remainingSeconds = inv.deadline - eng.now(),
					},
				})
				assert(f.id == id and f.actor == inv.actor, P .. "response correlation mismatch")
				assert(f.kind == inv.kind and f.name == inv.name, P .. "response operation mismatch")
				assert(type(f.ok) == "boolean", P .. "invalid response status")
				assert(f.ok, if type(f.error) == "string" then f.error else P .. "remote operation failed")
				return f.value
			end)
			inFlight -= 1
			if not ok then
				error(out, 0)
			end
			assert(eng.now() < inv.deadline, P .. "request exceeded its deadline")
			return out
		end,
		capture = if capFn == nil
			then nil
			else function(a: string, cp: string): { Types.Artifact }
				ready(a)
				return capFn(a, cp)
			end,
		judge = if judgeFn == nil
			then nil
			else function(j: Experience.JudgmentRequest): Experience.Judgment
				ready(j.actor)
				return judgeFn(j)
			end,
		close = function()
			if not closed then
				closed = true
				local tr = opts.transport
				if tr and tr.close then
					tr.close()
				end
			end
		end,
	}
end

return {
	create = create,
	nativeEngine = nativeEngine,
	endpoint = endpoint,
	respond = respond,
	remoteTransport = remoteTransport,
	remoteResponder = remoteResponder,
}
