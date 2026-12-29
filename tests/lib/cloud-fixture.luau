--!strict

local Brief = require "../brief"
local Verify, Lute, Wire = require "../../src/core", require "../../src/lute", require "../../src/lute/wire"
local Channel = require "../../src/roblox/report-channel"
local OpenCloud = require "../../src/lute/open-cloud"
local asString, constant = Brief.asString, Brief.constant

export type Fake = {
	options: Lute.OpenCloudOptions,
	calls: { Lute.OpenCloudCall },
	clock: { value: number },
	submit: (Lute.OpenCloudCall) -> Lute.OpenCloudExchange,
	states: { Lute.OpenCloudExchange },
	logs: Lute.OpenCloudExchange,
}

local M = {}
local UUID = "123e4567-e89b-12d3-a456-426614174000"
local PATH = "universes/1/places/2/versions/3/luau-execution-sessions/" .. UUID .. "/tasks/" .. UUID
local INPUT_PATH = "universes/1/luau-execution-session-task-binary-inputs/abc"
local OK_AUTH: Lute.StudioAuthorization = { ok = true, reason = nil }
local INPUT: OpenCloud.RunInput = { code = "return 1", runId = "run-1", requires = nil }
M.UUID, M.PATH, M.SECRET, M.INPUT_PATH, M.INPUT = UUID, PATH, "test-header-value", INPUT_PATH, INPUT
M.frozen, M.allow = constant(0), constant(OK_AUTH)

function M.answer(status: number, value: unknown): Lute.OpenCloudExchange
	return { status = "answered", httpStatus = status, body = Wire.encode(value) }
end
function M.report(runId: string, caseId: string, passing: boolean): string
	local h = Verify.createHarness { now = M.frozen }
	h:case(caseId, function(ctx)
		ctx:expect(1):toBe(if passing then 1 else 2)
	end)
	return Wire.encode(Channel.envelope(runId, h:run { executor = "fake-task" }))
end
function M.runIdOf(call: Lute.OpenCloudCall): string
	return assert(asString(Wire.record(Wire.parse(call.body or "{}")).script):match 'local runId = "([^"]+)"')
end
function M.complete(payload: unknown): Lute.OpenCloudExchange
	return M.answer(200, { path = PATH, state = "COMPLETE", output = { results = payload } })
end
function M.fake(caseId: string?, passing: boolean?): Fake
	local self: Fake
	local options: Lute.OpenCloudOptions = {
		universeId = "1",
		placeId = "2",
		versionId = "3",
		authorize = M.allow,
		request = function(call: Lute.OpenCloudCall): Lute.OpenCloudExchange
			table.insert(self.calls, call)
			if call.purpose == "submit" then
				local answered = self.submit(call)
				if answered.status == "answered" and answered.httpStatus == 200 and #self.states == 0 then
					table.insert(
						self.states,
						M.complete { M.report(M.runIdOf(call), caseId or "case", passing ~= false) }
					)
				end
				return answered
			elseif call.purpose == "logs" then
				return self.logs
			end
			local current = self.states[1]
			if #self.states > 1 then
				table.remove(self.states, 1)
			end
			return current
		end,
		requestSeconds = 5,
		pollSeconds = 20,
		pollIntervalSeconds = 2,
		now = function(): number
			return self.clock.value
		end,
		sleep = function(s: number)
			self.clock.value += s
		end,
	}
	self = {
		calls = {},
		clock = { value = 0 },
		submit = function(): Lute.OpenCloudExchange
			return M.answer(200, { path = PATH, state = "QUEUED" })
		end,
		states = {},
		logs = M.answer(200, { luauExecutionSessionTaskLogs = { { messages = { "boot ok", "case done" } } } }),
		options = options,
	}
	return self
end
function M.count(self: Fake, purpose: string): number
	local total = 0
	for _, call in self.calls do
		total += if call.purpose == purpose then 1 else 0
	end
	return total
end
function M.session(self: Fake): Lute.OpenCloudSession
	return Lute.openCloud.connect(self.options)
end
function M.makeCall(body: string?): Lute.OpenCloudCall
	return {
		purpose = if body ~= nil then "submit" else "poll",
		method = if body ~= nil then "POST" else "GET",
		url = "https://apis.roblox.com/cloud/v2/" .. PATH,
		body = body,
		digest = "d",
		universeId = "1",
		placeId = "2",
		versionId = "3",
	}
end
function M.bundled(self: Fake, respond: (Lute.OpenCloudCall) -> Lute.OpenCloudExchange)
	self.options.request = function(call)
		table.insert(self.calls, call)
		if call.purpose == "input" then
			return M.answer(200, { path = INPUT_PATH, uploadUri = "https://files/upload" })
		elseif call.purpose == "upload" then
			return M.answer(200, {})
		elseif call.purpose == "logs" then
			return self.logs
		end
		return respond(call)
	end
	return Lute.openCloud.bundleHost(
		self.options,
		{ { placeId = "2", versionId = "3" }, { placeId = "4", versionId = "5" } }
	)
end
function M.pathFor(call: Lute.OpenCloudCall): string
	return (PATH:gsub("places/2/versions/3", "places/" .. call.placeId .. "/versions/" .. call.versionId))
end
function M.work(n: number): Lute.OpenCloudBundleInput
	local input: Lute.OpenCloudBundleInput = { bundle = "rbxm", entry = 'entry"\n', batches = {} }
	for i = 1, n do
		table.insert(input.batches, { runId = "r" .. i, payload = { shard = i } })
	end
	return input
end
function M.group(id: string, seconds: number, bytes: number): Lute.CloudGroup
	return { id = id, paths = { id .. ".luau" }, proof = { source = "s", ids = "i", seconds = seconds, bytes = bytes } }
end
function M.sample(id: string, run: string?, red: boolean?, source: string?): Verify.Report
	local h = Verify.createHarness { now = os.clock, source = source, prefixIds = false }
	h:case(id, function()
		assert(not red, "failure")
	end)
	return h:run {
		executor = if run then "cloud" else "lute",
		environment = { commit = "rev", runner = "2", runId = run or "local" },
	}
end
function M.journeyReport(ids: { string }, run: string?, prefix: string?, red: string?): Verify.Report
	local h = Verify.createHarness { now = os.clock, prefixIds = false }
	for _, id in ids do
		h:case((prefix or "") .. id, function()
			assert(id ~= red, "failure")
		end)
	end
	return h:run {
		executor = if run then "cloud" else "lute",
		environment = { commit = "rev", runner = "2", runId = run or "local" },
	}
end
function M.worker(unitId: string, locator: string): Verify.PlanBatch
	return {
		id = "worker",
		index = 1,
		units = { { id = unitId, locator = locator, requires = {}, tags = {}, weight = 1 } },
	}
end

return M
