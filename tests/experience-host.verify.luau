--!strict

local Test = require "./harness"
local Brief = require "./brief"
local constant, throws = Brief.constant, Brief.throws
local describe, it, expect = Test.describe, Test.it, Test.expect

local Experience = require "../src/core/operations"
local RobloxHost = require "../src/roblox/experience-host"

local function engine(now: (() -> number)?): RobloxHost.Engine
	return {
		studio = true,
		context = "server",
		placeId = 0,
		gameId = 0,
		version = "test-engine",
		now = now or constant(0),
	}
end

local function identity(value: unknown): unknown
	return value
end

local function acting(name: string, act: (...unknown) -> unknown, requires: { string }?): RobloxHost.Registry
	return { actions = { [name] = RobloxHost.endpoint(identity, act, requires) }, queries = {} }
end

local function server(registry: RobloxHost.Registry, now: (() -> number)?): RobloxHost.Options
	return { engine = engine(now), actor = "server", actors = { server = "server" }, registry = registry }
end

local function wire(actor: string, name: string, payload: unknown): RobloxHost.WireRequest
	return { kind = "action", actor = actor, name = name, payload = payload, remainingSeconds = 1 }
end

local function invocation(actor: string, name: string, payload: unknown): Experience.Request
	return { kind = "action", actor = actor, name = name, payload = payload, deadline = 1 }
end

describe("Roblox experience reference host", function()
	it("dispatches decoded endpoints and validates engine identity", function()
		local visible = true
		local registry: RobloxHost.Registry = {
			actions = {
				visible = RobloxHost.endpoint(function(value: unknown): boolean
					assert(type(value) == "boolean", "expected boolean")
					return value
				end, function(value: boolean): unknown
					visible = value
					return nil
				end, { "native-state" }),
			},
			queries = {
				visible = RobloxHost.endpoint(function(value: unknown): nil
					assert(value == nil, "query takes no payload")
					return nil
				end, function(): unknown
					return visible
				end),
			},
		}
		local options = server(registry)
		options.capabilities = { "native-state" }
		local host = RobloxHost.create(options)
		host.invoke(invocation("server", "visible", false))
		expect(host.invoke { kind = "query", actor = "server", name = "visible", payload = nil, deadline = 1 }):toBe(
			false
		)
		expect(host.environment["roblox.version"]):toBe "test-engine"
		throws("expected boolean", host.invoke, invocation("server", "visible", "false"))
		expect(function()
			RobloxHost.create {
				engine = engine(),
				actor = "client",
				actors = { client = "client" },
				registry = registry,
			}
		end):toThrow "does not match"
	end)

	it("refuses undeclared actors, unavailable operations and capabilities", function()
		local options = server(acting("reserved", constant(nil), { "unavailable" }))
		options.actors.client = "client"
		local host = RobloxHost.create(options)
		throws("unknown actor", host.invoke, invocation("stranger", "missing", nil))
		throws("unavailable action", host.invoke, invocation("server", "missing", nil))
		throws("unavailable capability", host.invoke, invocation("server", "reserved", nil))
		throws("supplied transport", host.invoke, invocation("client", "reserved", nil))
		expect(host.capture):toBe(nil)
		expect(host.judge):toBe(nil)
	end)

	it("correlates remote replies and releases transport once", function()
		local closed = 0
		local wrong = false
		local host = RobloxHost.create {
			engine = engine(),
			actor = "server",
			actors = { server = "server", client = "client" },
			registry = { actions = {}, queries = {} },
			transport = {
				exchange = function(envelope: RobloxHost.Envelope): unknown
					return {
						id = if wrong then "other" else envelope.id,
						actor = "client",
						kind = envelope.request.kind,
						name = envelope.request.name,
						ok = true,
						value = 7,
					}
				end,
				close = function()
					closed += 1
				end,
			},
		}
		expect(host.invoke(invocation("client", "answer", nil))):toBe(7)
		wrong = true
		throws("correlation mismatch", host.invoke, invocation("client", "answer", nil))
		assert(host.close ~= nil)
		host.close()
		host.close()
		expect(closed):toBe(1)
		throws("host is closed", host.invoke, invocation("client", "answer", nil))
	end)

	it("rejects stale work and late responses", function()
		local clock = 1
		local called = 0
		local registry = acting("advance", function(): unknown
			called += 1
			clock = 1
			return nil
		end)
		local host = RobloxHost.create(server(registry, function(): number
			return clock
		end))
		throws("deadline expired", host.invoke, invocation("server", "advance", nil))
		expect(called):toBe(0)
		clock = 0
		throws("exceeded its deadline", host.invoke, invocation("server", "advance", nil))
		expect(called):toBe(1)
	end)

	it("binds remote caller authority separately from request fields", function()
		local trusted = {}
		local calls = 0
		local responder = RobloxHost.remoteResponder(
			acting("act", function(): unknown
				calls += 1
				return "done"
			end),
			{},
			constant(0),
			"server",
			function(caller: unknown): boolean
				return caller == trusted
			end
		)
		local envelope: RobloxHost.Envelope = { id = "client:1", request = wire("server", "act", nil) }
		throws("unauthorized", responder, { caller = trusted }, envelope)
		expect(calls):toBe(0)
		expect(responder(trusted, envelope).value):toBe "done"
		envelope.request.actor = "client"
		throws("wrong actor", responder, trusted, envelope)
		expect(calls):toBe(1)
	end)

	it("uses a receiver-local budget and bounds nested requests", function()
		local registry = acting("act", constant "done")
		local reply = RobloxHost.respond(
			registry,
			{},
			constant(1000),
			"server",
			{ id = "client:1", request = wire("server", "act", nil) }
		)
		expect(reply.value):toBe "done"
		local host: Experience.Host? = nil
		registry.actions.nested = RobloxHost.endpoint(identity, function(): unknown
			return (assert(host)).invoke(invocation("server", "act", nil))
		end)
		local options = server(registry)
		options.maxInFlight = 1
		local created = RobloxHost.create(options)
		host = created
		throws("in-flight", created.invoke, invocation("server", "nested", nil))
		expect(created.invoke(invocation("server", "act", nil))):toBe "done"
		expect(table.find(created.capabilities, "action:act") ~= nil):toBe(true)
	end)

	it("routes RemoteFunction calls by actual server/client direction", function()
		local chosen: unknown = nil
		local remote: RobloxHost.Remote = {
			InvokeServer = function(_: RobloxHost.Remote, envelope: RobloxHost.Envelope): unknown
				return envelope.id
			end,
			InvokeClient = function(_: RobloxHost.Remote, player: unknown, envelope: RobloxHost.Envelope): unknown
				chosen = player
				return envelope.id
			end,
		}
		local actors: { [string]: RobloxHost.Context } = { server = "server", client = "client" }
		local client = RobloxHost.remoteTransport("client", remote, actors)
		expect(client.exchange { id = "client:1", request = wire("server", "act", nil) }):toBe "client:1"
		local misrouted: RobloxHost.Envelope = { id = "client:2", request = wire("client", "act", nil) }
		throws("only routes to the server", client.exchange, misrouted)
		local player = {}
		local server = RobloxHost.remoteTransport("server", remote, actors, function(): unknown
			return player
		end)
		expect(server.exchange { id = "server:1", request = wire("client", "act", nil) }):toBe "server:1"
		expect(chosen):toBe(player)
	end)
end)

return nil
