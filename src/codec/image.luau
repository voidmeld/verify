--!strict

local PNG_SIGNATURE = "\137PNG\r\n\26\n"

local function mediaType(bytes: string): string?
	if string.sub(bytes, 1, 8) == PNG_SIGNATURE then
		return "image/png"
	end
	if string.sub(bytes, 1, 3) == "\255\216\255" then
		return "image/jpeg"
	end
	if string.sub(bytes, 1, 6) == "GIF87a" or string.sub(bytes, 1, 6) == "GIF89a" then
		return "image/gif"
	end
	if string.sub(bytes, 1, 4) == "RIFF" and string.sub(bytes, 9, 12) == "WEBP" then
		return "image/webp"
	end
	return nil
end

local function pngSize(bytes: string): (number?, number?)
	if #bytes < 24 or string.sub(bytes, 1, 8) ~= PNG_SIGNATURE or string.sub(bytes, 13, 16) ~= "IHDR" then
		return nil, nil
	end
	local width, height = string.unpack(">I4I4", bytes, 17)
	assert(type(width) == "number" and type(height) == "number")
	return width, height
end

local function isSofMarker(marker: number): boolean
	return (marker >= 0xC0 and marker <= 0xC3)
		or (marker >= 0xC5 and marker <= 0xC7)
		or (marker >= 0xC9 and marker <= 0xCB)
		or (marker >= 0xCD and marker <= 0xCF)
end

local function jpegSize(bytes: string): (number?, number?)
	local len = #bytes
	if len < 4 or string.sub(bytes, 1, 2) ~= "\255\216" then
		return nil, nil
	end
	local pos = 3
	while pos <= len do
		if string.byte(bytes, pos) ~= 0xFF then
			return nil, nil
		end
		while pos <= len and string.byte(bytes, pos) == 0xFF do
			pos += 1
		end
		if pos > len then
			return nil, nil
		end
		local marker = string.byte(bytes, pos)
		pos += 1
		if marker == 0xD9 or marker == 0xDA then
			return nil, nil
		end
		if marker == 0x01 or (marker >= 0xD0 and marker <= 0xD8) then
			continue
		end
		if pos + 1 > len then
			return nil, nil
		end
		local segmentLength = string.unpack(">I2", bytes, pos)
		assert(type(segmentLength) == "number")
		if segmentLength < 2 or pos + segmentLength - 1 > len then
			return nil, nil
		end
		if isSofMarker(marker) then
			if segmentLength < 7 then
				return nil, nil
			end
			local height, width = string.unpack(">I2I2", bytes, pos + 3)
			assert(type(width) == "number" and type(height) == "number")
			if width <= 0 or height <= 0 then
				return nil, nil
			end
			return width, height
		end
		pos += segmentLength
	end
	return nil, nil
end

local function size(bytes: string): (number?, number?)
	local width, height = pngSize(bytes)
	if width ~= nil then
		return width, height
	end
	return jpegSize(bytes)
end

return {
	mediaType = mediaType,
	pngSize = pngSize,
	jpegSize = jpegSize,
	size = size,
}
