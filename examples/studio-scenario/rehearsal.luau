--!strict

local fs = require "@std/fs"
local Core = require "../../src/core"
local Lute = require "../../src/lute"
local Roblox = require "../../src/roblox"
local Scenario = require "../../src/scenario"
local Tour = require "./tour"

export type Rehearsal = {
	transport: Lute.StudioTransport,
	now: () -> number,
	wait: (seconds: number) -> (),
	place: Lute.ScenarioPlace,
	close: () -> (),
}

local FRAME = "iVBORw0KGgp2ZXJpZnktZnJhbWU="

local function text(value: string): unknown
	return { content = { { type = "text", text = value } } }
end

local function create(directory: string, visitorPath: string): Rehearsal
	local visitor = Lute.chunk.load(fs.readFileToString(visitorPath), { name = visitorPath })()
	local function ask(member: string, ...: number): number
		local answer: unknown = Roblox.value.invoke(Roblox.value.read(visitor, member), ...)
		assert(type(answer) == "number", member .. " returned no number")
		return answer
	end
	local bridge = Lute.fixture.bridge()
	local host = Lute.fixture.host
	local boot = Roblox.bootPlace({
		projectPath = "examples/place-boot/default.project.json",
		identity = { universeId = 0, placeId = 0, placeVersion = 0 },
		subject = { name = "Visitor", userId = 7, jobId = "studio-scenario-rehearsal" },
		aliases = {},
		firstViewport = { x = 1280, y = 720 },
		finalViewport = { x = 1280, y = 720 },
		frames = 4,
		engineProvidedInput = false,
	}, {
		newEngine = bridge.placeEngine,
		host = host,
		cache = Roblox.createPlaceCache(host),
		files = Lute.fixture.files,
	})
	local engine, runtime = boot.engine, boot.runtime
	local scheduler = engine.environment.scheduler
	local storage, workspace = engine.service "ReplicatedStorage", engine.service "Workspace"
	local position = 0
	local function place(studs: number)
		position = studs
		workspace:SetAttribute("VisitorPosition", studs)
	end
	local tour: thread? = nil
	local recordings = 0
	local poses: { Scenario.MotionSample } = {}
	local pixels: { number } = {}
	for index = 1, 48 do
		pixels[index] = ask("brightness", index)
	end
	local frame: Scenario.PixelFrame = { width = 4, height = 4, channels = 3, data = pixels }

	local sink: Scenario.ReadbackSink<Roblox.Instance> = {
		createFolder = function(name: string): Roblox.Instance
			local folder = storage:FindFirstChild(name) or engine.newInstance "Folder"
			folder.Name, folder.Parent = name, storage
			return folder
		end,
		writeString = function(folder: Roblox.Instance, name: string, value: string)
			local child = folder:FindFirstChild(name) or engine.newInstance "StringValue"
			child.Name, child.Value, child.Parent = name, value, folder
		end,
		writeBool = function(folder: Roblox.Instance, name: string, value: boolean)
			local child = folder:FindFirstChild(name) or engine.newInstance "BoolValue"
			child.Name, child.Value, child.Parent = name, value, folder
		end,
	}

	local function walkContext(waypoint: Scenario.Waypoint<number>): Scenario.WalkContext<number, number>
		local heading = 0
		return {
			now = scheduler.clock,
			wait = function(seconds: number)
				scheduler.wait(seconds)
				place(ask("step", position, heading, seconds))
				table.insert(poses, { time = scheduler.clock(), position = { X = position, Y = 0, Z = 0 } })
			end,
			sample = function()
				local remaining = waypoint.point - position
				return {
					position = position,
					direction = if remaining >= 0 then 1 else -1,
					distance = math.abs(remaining),
				}
			end,
			position = function(): number?
				return position
			end,
			advance = function() end,
			steer = function(direction: number)
				heading = direction
			end,
			retry = function(): boolean
				return true
			end,
			release = function()
				heading = 0
			end,
			continuousSteering = true,
		}
	end

	local function play(start: boolean)
		if tour ~= nil then
			scheduler.cancel(tour)
			tour = nil
		end
		if not start then
			return
		end
		local runId = workspace:GetAttribute(Tour.RUN_ATTRIBUTE)
		assert(type(runId) == "string", "the run was not armed")
		place(0)
		tour = scheduler.spawnTagged({ context = "client", source = "tour" }, function()
			Tour.run {
				runId = runId,
				sink = sink,
				attributes = function(folder: Roblox.Instance): Scenario.CheckpointAttributes
					return Scenario.checkpoints.attributesOf(folder)
				end,
				clock = {
					now = scheduler.clock,
					sleep = function(seconds: number)
						scheduler.wait(seconds)
					end,
				},
				walk = Scenario.route.traversal(
					walkContext,
					{ precisionRadius = 3, maxSeconds = 20, tickWait = 0.05, tolerance = 1 }
				),
				poses = function(): { Scenario.MotionSample }
					local leg = poses
					poses = {}
					return leg
				end,
				frame = function(): Scenario.PixelFrame?
					return frame
				end,
				encode = Lute.encode,
			}
		end)
	end

	local scripted: { [string]: string } = {}
	for _, name in Lute.scenario.viewport.PROFILES do
		local view = Lute.scenario.viewport.profile(name)
		scripted[Lute.scenario.viewport.source(view)] = Lute.scenario.viewport.marker(view)
		scripted[Lute.scenario.viewport.reset(view)] = "viewport-reset"
	end

	local function execute(code: string): Lute.StudioExchange
		local device = scripted[code]
		if device ~= nil then
			return { status = "answered", result = text(device) }
		end
		local finished, ok, reply: unknown = false, false, nil
		scheduler.spawn(function()
			ok, reply = pcall(function(): unknown
				local value = Lute.chunk.load(code, { environment = runtime.globals })()
				return value
			end)
			finished = true
		end)
		for _ = 1, 400 do
			if finished then
				break
			end
			runtime.step(0.05)
		end
		if not finished or not ok then
			return {
				status = "answered",
				result = {
					isError = true,
					content = {
						{ type = "text", text = if finished then tostring(reply) else "command did not finish" },
					},
				},
			}
		end
		return { status = "answered", result = text(tostring(reply)) }
	end

	local function call(tool: string, argumentsJson: string): Lute.StudioExchange
		local arguments = Core.shape.record(Lute.parse(argumentsJson), "tool arguments")
		if tool == "list_roblox_studios" then
			return { status = "answered", result = text '[{"id":"rehearsal","name":"Rehearsal"}]' }
		elseif tool == "execute_luau" then
			return execute(tostring(arguments.code))
		elseif tool == "start_stop_play" then
			play(arguments.is_start == true)
			return { status = "answered", result = text "ok" }
		elseif tool == "screen_capture" then
			return {
				status = "answered",
				result = { content = { { type = "image", mimeType = "image/png", data = FRAME } } },
			}
		elseif tool == "video_capture" then
			if arguments.is_start == true then
				return { status = "answered", result = text "recording" }
			end
			recordings += 1
			local path = directory .. "/rehearsal-recording.mp4"
			fs.writeStringToFile(path, "rehearsal clip " .. recordings)
			return {
				status = "answered",
				result = text(Lute.encode {
					recording_id = "rehearsal-" .. recordings,
					status = "completed",
					artifacts = { video = path },
					warnings = {},
				}),
			}
		end
		return { status = "answered", result = text "ok" }
	end

	return {
		transport = { call = call, close = function() end },
		now = scheduler.clock,
		wait = function(seconds: number)
			runtime.step(seconds)
		end,
		place = { placeId = "0", localFile = tostring(engine.game.Name) },
		close = function()
			play(false)
			for index = #runtime.closeHandlers, 1, -1 do
				runtime.closeHandlers[index]()
			end
			bridge.close()
		end,
	}
end

return { create = create }
