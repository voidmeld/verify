--!strict

local fs = require "@std/fs"
local FrameLuminance = require "../codec/frame-luminance"
local Shape = require "../core/shape"
local Bounded = require "./bounded"
local Files = require "./files"

export type Clip = {
	read name: string,
	read from: string,
	read to: string,
	read status: string,
	read path: string?,
	read leadSeconds: number?,
	read startedAt: number?,
	read stoppedAt: number?,
}
export type Segment = { index: number, clip: Clip }
export type Take = { name: string, segments: { Segment } }
export type Probe = {
	read seconds: number,
	read width: number,
	read height: number,
	read sound: boolean,
	read frames: { buffer },
	read framesPerSecond: number,
}
export type Prober = (path: string) -> (Probe?, string?)
export type WindowOptions = {
	read stillStep: number?,
	read headSeconds: number?,
	read leadSeconds: number?,
	read activeSeconds: number?,
}
export type PlanOptions = {
	read probe: Prober,
	read active: { read [string]: number }?,
	read minimumSeconds: number?,
	read maximumSegmentSeconds: number?,
	read stillStep: number?,
}
export type Part = { path: string, from: number, to: number, seam: number, pause: number? }
export type Plan = { take: string, seconds: number, sound: boolean, parts: { Part } }
export type Encoder = {
	read command: { string },
	read framesPerSecond: number?,
	read video: { string }?,
	read audio: { string }?,
	read seconds: number?,
}

local RATE = 30
local THUMB_WIDTH, THUMB_HEIGHT = 64, 36
local VIDEO = { "-c:v", "libx264", "-crf", "16", "-preset", "veryfast" }
local AUDIO = { "-c:a", "aac", "-b:a", "192k" }

local function takes(clips: { read [number]: Clip }): { Take }
	local byName: { [string]: Take }, order: { Take } = {}, {}
	for _, clip in clips do
		local name, digits = string.match(clip.from, "^(.+)_(%d+)_from$")
		local index = tonumber(digits)
		if name == nil or index == nil or clip.to ~= ("%s_%s_to"):format(name, tostring(digits)) then
			continue
		end
		local take = byName[name]
		if take == nil then
			take = { name = name, segments = {} }
			byName[name] = take
			order[#order + 1] = take
		end
		table.insert(take.segments, { index = index, clip = clip })
	end
	for _, take in order do
		table.sort(take.segments, function(a: Segment, b: Segment): boolean
			return a.index < b.index
		end)
	end
	return order
end

local function window(probe: Probe, options: WindowOptions?): (number, number)
	local settings: WindowOptions = options or {}
	local still = Shape.nonnegativeNumber(settings.stillStep or 0.35, "clip stillStep")
	local head = Shape.nonnegativeNumber(settings.headSeconds or 3, "clip headSeconds")
	local rate, frames = probe.framesPerSecond, probe.frames
	assert(rate > 0, "a probe needs positive frames per second")
	local from = settings.leadSeconds or 0
	for index = 2, math.min(#frames, math.floor(head * rate) + 1) do
		if FrameLuminance.step(frames[index - 1], frames[index]) > still then
			from = (index - 2) / rate
			break
		end
	end
	from = math.clamp(from, 0, probe.seconds)
	local to = probe.seconds
	if settings.activeSeconds ~= nil then
		to = from + Shape.nonnegativeNumber(settings.activeSeconds, "clip activeSeconds")
	else
		for index = #frames, 2, -1 do
			if FrameLuminance.step(frames[index - 1], frames[index]) > still then
				to = index / rate
				break
			end
		end
	end
	return from, math.clamp(to, from, probe.seconds)
end

local function plan(take: Take, options: PlanOptions): (Plan, { string })
	local result: Plan = { take = take.name, seconds = 0, sound = true, parts = {} }
	local problems: { string } = {}
	local shape: string?, stopped: number? = nil, nil
	if #take.segments == 0 then
		problems[1] = take.name .. " has no segment"
	end
	for position, segment in take.segments do
		local clip = segment.clip
		if segment.index ~= position then
			problems[#problems + 1] = ("%s has segment %d where %d belongs"):format(take.name, segment.index, position)
			break
		elseif clip.status ~= "completed" or clip.path == nil then
			problems[#problems + 1] = ("%s is %s"):format(clip.name, clip.status)
			continue
		end
		local seen, issue = options.probe(clip.path)
		if seen == nil then
			problems[#problems + 1] = ("%s: %s"):format(clip.name, issue or "could not be read")
			continue
		end
		local size = ("%dx%d"):format(seen.width, seen.height)
		if shape ~= nil and shape ~= size then
			problems[#problems + 1] = ("%s is %s, the take is %s"):format(clip.name, size, shape)
		end
		shape = shape or size
		if options.maximumSegmentSeconds ~= nil and seen.seconds > options.maximumSegmentSeconds then
			problems[#problems + 1] = ("%s runs %.1f s, over the limit of %g s"):format(
				clip.name,
				seen.seconds,
				options.maximumSegmentSeconds
			)
		end
		local wanted = if options.active ~= nil then options.active[clip.to] else nil
		local from, to = window(seen, {
			stillStep = options.stillStep,
			leadSeconds = clip.leadSeconds,
			activeSeconds = wanted,
		})
		if wanted ~= nil and to - from < wanted - 0.5 then
			problems[#problems + 1] = ("%s keeps %.1f of %.1f active seconds"):format(clip.name, to - from, wanted)
		elseif to <= from then
			problems[#problems + 1] = clip.name .. " holds no motion"
			continue
		end
		table.insert(result.parts, {
			path = clip.path,
			from = from,
			to = to,
			seam = result.seconds,
			pause = if stopped ~= nil and clip.startedAt ~= nil then clip.startedAt - stopped else nil,
		})
		result.seconds += to - from
		result.sound = result.sound and seen.sound
		stopped = clip.stoppedAt
	end
	result.sound = result.sound and #result.parts > 0
	local least = options.minimumSeconds or 0
	if #problems == 0 and result.seconds < least then
		problems[1] = ("%s holds %.1f s, %g s are wanted"):format(take.name, result.seconds, least)
	end
	return result, problems
end

local function append(target: { string }, items: { string })
	table.move(items, 1, #items, #target + 1, target)
end

local function arguments(source: Plan, output: string, encoder: Encoder): { string }
	assert(#encoder.command > 0, "an encoder needs a command")
	assert(#source.parts > 0, "a stitch plan needs at least one part")
	local rate = encoder.framesPerSecond or RATE
	local argv = table.clone(encoder.command)
	append(argv, { "-nostdin", "-hide_banner", "-loglevel", "error", "-y" })
	local chains: { string }, joins = {}, ""
	for index, part in source.parts do
		append(argv, { "-i", part.path })
		local input, cut = index - 1, ("start=%.3f:end=%.3f"):format(part.from, part.to)
		chains[#chains + 1] = ("[%d:v:0]trim=%s,setpts=PTS-STARTPTS,fps=%g,format=yuv420p[v%d]"):format(
			input,
			cut,
			rate,
			input
		)
		joins ..= ("[v%d]"):format(input)
		if source.sound then
			chains[#chains + 1] = ("[%d:a:0]atrim=%s,asetpts=PTS-STARTPTS[a%d]"):format(input, cut, input)
			joins ..= ("[a%d]"):format(input)
		end
	end
	chains[#chains + 1] = ("%sconcat=n=%d:v=1:a=%d[v]%s"):format(
		joins,
		#source.parts,
		if source.sound then 1 else 0,
		if source.sound then "[a]" else ""
	)
	append(argv, { "-filter_complex", table.concat(chains, ";"), "-map", "[v]" })
	if source.sound then
		append(argv, { "-map", "[a]" })
		append(argv, encoder.audio or AUDIO)
	end
	append(argv, encoder.video or VIDEO)
	argv[#argv + 1] = output
	return argv
end

local function describe(report: string): (number?, number?, number?, boolean)
	local hours, minutes, seconds = string.match(report, "Duration: (%d+):(%d+):([%d.]+)")
	local width, height = string.match(report, "Video: [^\n]-, (%d+)x(%d+)")
	local h, m, s = tonumber(hours), tonumber(minutes), tonumber(seconds)
	return if h ~= nil and m ~= nil and s ~= nil then h * 3600 + m * 60 + s else nil,
		tonumber(width),
		tonumber(height),
		string.match(report, "Stream #[^\n]*Audio:") ~= nil
end

local function prober(encoder: Encoder): Prober
	assert(#encoder.command > 0, "a prober needs a command")
	local rate = encoder.framesPerSecond or RATE
	return function(path: string): (Probe?, string?)
		local directory = Files.claimDirectory(Files.temporary "verify-clip")
		local ok, probe, issue = pcall(function(): (Probe?, string?)
			local output = directory .. "/frames.raw"
			local argv = table.clone(encoder.command)
			append(argv, { "-nostdin", "-hide_banner", "-y", "-i", path, "-map", "0:v:0", "-vf" })
			append(argv, {
				("fps=%g,scale=%d:%d,format=gray"):format(rate, THUMB_WIDTH, THUMB_HEIGHT),
				"-f",
				"rawvideo",
				output,
			})
			local ran = Bounded.run(argv, encoder.seconds or 120)
			local seconds, width, height, sound = describe(ran.stderr)
			if not ran.ok or seconds == nil or width == nil or height == nil or not fs.exists(output) then
				return nil, "is not a readable clip: " .. string.sub(ran.stderr, -300)
			end
			local bytes, size = fs.readFileToString(output), THUMB_WIDTH * THUMB_HEIGHT
			if #bytes == 0 or #bytes % size ~= 0 then
				return nil, ("decoded to %d bytes, not whole frames"):format(#bytes)
			end
			local frames: { buffer } = {}
			for at = 1, #bytes, size do
				frames[#frames + 1] = buffer.fromstring(string.sub(bytes, at, at + size - 1))
			end
			return {
				seconds = seconds,
				width = width,
				height = height,
				sound = sound,
				frames = frames,
				framesPerSecond = rate,
			},
				nil
		end)
		pcall(function()
			fs.removeDirectory(directory, { recursive = true })
		end)
		if not ok then
			return nil, tostring(probe)
		end
		return probe, issue
	end
end

local function stitch(source: Plan, output: string, encoder: Encoder)
	assert(not fs.exists(output), "the stitched clip already exists: " .. output)
	local ran = Bounded.run(arguments(source, output, encoder), encoder.seconds or 600)
	if not ran.ok then
		error(
			("%s was not joined: %s"):format(
				source.take,
				if ran.timedOut then "the encoder ran out of time" else string.sub(ran.stderr, -600)
			),
			0
		)
	end
	local written = fs.exists(output) and fs.metadata(output).size > 0
	assert(written, "the encoder wrote no clip at " .. output)
end

return table.freeze {
	takes = takes,
	window = window,
	plan = plan,
	arguments = arguments,
	prober = prober,
	stitch = stitch,
}
