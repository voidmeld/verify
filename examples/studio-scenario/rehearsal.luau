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

local FRAME, WALK_SPEED = "iVBORw0KGgp2ZXJpZnktZnJhbWU=", 16
local PIXELS: { number } = table.create(48, 0)
for i = 1, 48 do
	PIXELS[i] = (i * 5) % 256
end
local PIXEL_FRAME: Scenario.PixelFrame = { width = 4, height = 4, channels = 3, data = PIXELS }

local function answer(value: string, isError: boolean?): Lute.StudioExchange
	return { status = "answered", result = { isError = isError, content = { { type = "text", text = value } } } }
end
local function noop() end
local function alwaysTrue(): boolean
	return true
end
local function getFrame(): Scenario.PixelFrame?
	return PIXEL_FRAME
end

local function create(directory: string): Rehearsal
	local bridge, host = Lute.fixture.bridge(), Lute.fixture.host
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
	local position, recordings, tour: thread? = 0, 0, nil
	local poses: { Scenario.MotionSample } = {}
	local sink = Scenario.readback.instances(engine.newInstance, storage)
	local function place(studs: number)
		position = studs
		workspace:SetAttribute("VisitorPosition", studs)
	end
	local function walkContext(waypoint: Scenario.Waypoint<number>): Scenario.WalkContext<number, number>
		local heading = 0
		return {
			now = scheduler.clock,
			wait = function(seconds: number)
				scheduler.wait(seconds)
				place(position + heading * WALK_SPEED * seconds)
				table.insert(poses, { time = scheduler.clock(), position = { X = position, Y = 0, Z = 0 } })
			end,
			sample = function()
				local rem = waypoint.point - position
				return { position = position, direction = if rem >= 0 then 1 else -1, distance = math.abs(rem) }
			end,
			position = function(): number?
				return position
			end,
			advance = noop,
			steer = function(dir: number)
				heading = dir
			end,
			retry = alwaysTrue,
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
					sleep = function(s: number)
						scheduler.wait(s)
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
				frame = getFrame,
				encode = Lute.encode,
			}
		end)
	end
	local function execute(code: string): Lute.StudioExchange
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
		return if not finished or not ok
			then answer(if finished then tostring(reply) else "command did not finish", true)
			else answer(tostring(reply))
	end
	local function call(tool: string, argumentsJson: string): Lute.StudioExchange
		local args = Core.shape.record(Lute.parse(argumentsJson), "tool arguments")
		if tool == "list_roblox_studios" then
			return answer '[{"id":"rehearsal","name":"Rehearsal"}]'
		elseif tool == "execute_luau" then
			return execute(tostring(args.code))
		elseif tool == "start_stop_play" then
			play(args.is_start == true)
		elseif tool == "screen_capture" then
			return {
				status = "answered",
				result = { content = { { type = "image", mimeType = "image/png", data = FRAME } } },
			}
		elseif tool == "video_capture" then
			if args.is_start == true then
				return answer "recording"
			end
			recordings += 1
			local path = directory .. "/rehearsal-recording.mp4"
			fs.writeStringToFile(path, "rehearsal clip " .. recordings)
			return answer(Lute.encode {
				recording_id = "rehearsal-" .. recordings,
				status = "completed",
				artifacts = { video = path },
				warnings = {},
			})
		end
		return answer "ok"
	end
	return {
		transport = { call = call, close = noop },
		now = scheduler.clock,
		wait = runtime.step,
		place = { placeId = "0", localFile = tostring(engine.game.Name) },
		close = function()
			play(false)
			for i = #runtime.closeHandlers, 1, -1 do
				runtime.closeHandlers[i]()
			end
			bridge.close()
		end,
	}
end

return { create = create }
