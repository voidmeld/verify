--!strict

require "./lib/native-part" "native-scenario"

local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Conformance = require "./lib/scenario-conformance"

local function batch(opened: Lute.StudioLaunched)
	local session = opened.session
	local name = assert(session.execute("Edit", "return game.Name").text)
	session.close()
	local items: { Lute.ScenarioBatchItem } = {}
	for _, id in { "first", "second" } do
		table.insert(items, {
			runId = id,
			scenarioId = id,
			start = ([[
assert(not workspace:FindFirstChild("TemporaryActor"))
local camera=workspace.CurrentCamera
assert(camera.FieldOfView~=42)
camera.FieldOfView=42
local actor=Instance.new("Folder")
actor.Name="TemporaryActor"
actor.Parent=workspace
warn("inside-%s")
return "started|%s"
]]):format(id, id),
			reset = ('workspace.TemporaryActor:Destroy() return "reset|%s"'):format(id),
			prepare = function(directory: string): Lute.StudioCheckpointOptions
				return {
					directory = directory,
					poll = [[return '{"done":true}']],
					release = function()
						return ""
					end,
				}
			end,
			judge = function(outcome: Lute.StudioCheckpointOutcome): Lute.ScenarioJudgment
				local console = outcome.console or ""
				local other = if id == "first" then "second" else "first"
				return {
					ok = console:find("inside-" .. id, 1, true) ~= nil
						and not console:find("inside-" .. other, 1, true),
				}
			end,
		})
	end
	local starts, stops = 0, 0
	local result = Lute.scenario.batch {
		root = opened.directory,
		place = { placeId = "0", localFile = name },
		attach = {
			studioId = session.studio.id,
			authorize = function(request: Lute.StudioRequest): Lute.StudioAuthorization
				if request.tool == "start_stop_play" then
					if request.fields.is_start then
						starts += 1
					else
						stops += 1
					end
				end
				return { ok = true }
			end,
		},
		install = function()
			return { commit = "fixture", tree = "fixture", clean = true, digest = "native-batch" }
		end,
		scenarios = items,
	}
	for _, entry in result.entries do
		assert(entry.ok, entry.detail)
	end
	assert(starts == 1 and stops == 1, "expected one shared Play session")
end

return function()
	local place = Files.temporary "Verify-Scenario.rbxlx"
	Lute.place.build { output = place, roots = { "src/core", "src/scenario" }, rootName = Conformance.ROOT }
	local launched, problem = Lute.studio.launch { place = place }
	local opened = assert(launched, "scenario launch failed: " .. tostring(problem))
	local ok, outcome =
		pcall(Lute.studio.checkpoints, opened.session, Conformance.options(opened.directory .. "/frames"))
	local shared, reason = pcall(batch, opened)
	opened.close()
	assert(shared, tostring(reason))
	if not ok then
		error(tostring(outcome), 0)
	end
	local problems = Conformance.problems(outcome)
	assert(#problems == 0, "native scenario conformance failed:\n" .. table.concat(problems, "\n"))
	print "native scenario: client and server observers, a held read, a late release and the active clock agree"
end
