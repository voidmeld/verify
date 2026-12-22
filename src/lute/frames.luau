--!strict

local fs = require "@std/fs"
local Image = require "../codec/image"
local Pixels = require "../scenario/pixels"
local Shape = require "../core/shape"
local Bounded = require "./bounded"
local Files = require "./files"

export type Options = {
	read fps: number?,
	read from: number?,
	read seconds: number?,
	read crop: Pixels.Region?,
	read width: number?,
	read height: number?,
}
export type Request = {
	path: string,
	kind: "still" | "clip",
	fps: number?,
	from: number?,
	seconds: number?,
	crop: Pixels.Region?,
	width: number,
	height: number,
}
export type Decoder = (request: Request) -> { Pixels.Frame }
export type RawOptions = {
	read argv: (request: Request, output: string) -> { string },
	read channels: number,
	read seconds: number?,
}

local function whole(value: number, label: string): number
	assert(value >= 1 and value < math.huge and value % 1 == 0, label .. " must be a positive whole number")
	return value
end

local function resolve(path: string, options: Options): Request
	local fps, from, seconds = options.fps, options.from, options.seconds
	local crop, width, height = options.crop, options.width, options.height
	assert((width == nil) == (height == nil), "frames need both a width and a height, or neither")
	if fps == nil then
		assert(from == nil and seconds == nil, "frames of a clip need fps")
	else
		assert(Shape.finite(fps) and fps > 0, "frames fps must be positive")
		assert(from == nil or Shape.finiteNonnegative(from), "frames from must be a nonnegative number of seconds")
		assert(seconds == nil or (Shape.finite(seconds) and seconds > 0), "frames seconds must be positive")
	end
	if crop ~= nil then
		assert(crop.x >= 0 and crop.y >= 0 and crop.x % 1 == 0 and crop.y % 1 == 0, "frames crop must start inside")
		whole(crop.width, "frames crop width")
		whole(crop.height, "frames crop height")
	end
	if fps == nil then
		local bytes = Files.readArtifact(path)
		assert(Image.mediaType(bytes) ~= nil, path .. " is not an image; give fps to read a clip")
		local wide, high = Image.pngSize(bytes)
		if wide ~= nil and high ~= nil and crop ~= nil then
			assert(
				crop.x + crop.width <= wide and crop.y + crop.height <= high,
				("the crop leaves the %dx%d image %s"):format(wide, high, path)
			)
		end
		if width == nil and crop == nil then
			width, height = wide, high
		end
	else
		local metadata = fs.metadata(Files.absolute(path))
		assert(metadata.type == "file" and metadata.size > 0, path .. " must be a nonempty file")
	end
	if width == nil and crop ~= nil then
		width, height = crop.width, crop.height
	end
	local unknown = ("the size of %s is unknown; give width and height, or a crop"):format(path)
	return {
		path = Files.absolute(path),
		kind = if fps == nil then "still" else "clip",
		fps = fps,
		from = from,
		seconds = seconds,
		crop = crop,
		width = whole(assert(width, unknown), "frames width"),
		height = whole(assert(height, unknown), "frames height"),
	}
end

local function read(path: string, decoder: Decoder, options: Options?): { Pixels.Frame }
	local request = resolve(path, options or {})
	local frames = decoder(request)
	assert(#frames > 0, "the decoder returned no frame for " .. path)
	assert(
		request.kind == "clip" or #frames == 1,
		("the decoder returned %d frames for the still %s"):format(#frames, path)
	)
	if request.fps ~= nil and request.seconds ~= nil then
		local expected = request.fps * request.seconds
		if math.abs(#frames - expected) > 1 then
			error(
				("the decoder returned %d frames for %g seconds of %s at %g fps, expected %g"):format(
					#frames,
					request.seconds,
					path,
					request.fps,
					expected
				),
				0
			)
		end
	end
	for index, frame in frames do
		if frame.width ~= request.width or frame.height ~= request.height then
			error(
				("frame %d of %s is %dx%d, expected %dx%d"):format(
					index,
					path,
					frame.width,
					frame.height,
					request.width,
					request.height
				),
				0
			)
		end
		local data = frame.data
		local held = if type(data) == "buffer" then buffer.len(data) else #data
		local expected = frame.width * frame.height * frame.channels
		if held ~= expected then
			error(("frame %d of %s holds %d values, expected %d"):format(index, path, held, expected), 0)
		end
	end
	return frames
end

local function raw(options: RawOptions): Decoder
	local channels = options.channels
	assert(channels == 3 or channels == 4, "raw frames have 3 or 4 channels")
	local limit = options.seconds or 60
	assert(Shape.finite(limit) and limit > 0, "the time limit of a raw decoder must be positive")
	return function(request: Request): { Pixels.Frame }
		local directory = Files.claimDirectory(Files.temporary "verify-frames")
		local ok, decoded = pcall(function(): { Pixels.Frame }
			local output = directory .. "/frames.raw"
			local argv = options.argv(request, output)
			local result = Bounded.run(argv, limit)
			if not result.ok then
				local reason = if result.timedOut
					then ("did not finish in %g seconds"):format(limit)
					else ("failed: %s"):format(result.stderr:sub(-600))
				error(("%s %s"):format(argv[1], reason), 0)
			end
			assert(fs.exists(output), argv[1] .. " wrote no frame data for " .. request.path)
			local bytes = fs.readFileToString(output)
			local size = request.width * request.height * channels
			if #bytes == 0 or #bytes % size ~= 0 then
				error(
					("%s wrote %d bytes for %s, not whole frames of %d bytes"):format(
						argv[1],
						#bytes,
						request.path,
						size
					),
					0
				)
			end
			local frames: { Pixels.Frame } = {}
			for start = 1, #bytes, size do
				table.insert(frames, {
					width = request.width,
					height = request.height,
					channels = channels,
					data = buffer.fromstring(bytes:sub(start, start + size - 1)),
				})
			end
			return frames
		end)
		pcall(function()
			fs.removeDirectory(directory, { recursive = true })
		end)
		if not ok then
			error(tostring(decoded), 0)
		end
		return decoded
	end
end

return table.freeze { read = read, raw = raw }
