--!strict

local fs = require "@std/fs"
local Base64 = require "../codec/base64"
local Media = require "../codec/image"
local Core = require "../core"
local Channel = require "../roblox/report-channel"
local Mcp = require "./studio-mcp"
local Wire = require "./wire"

export type Image = { reference: string, mediaType: string }

export type Video = {
	reference: string,
	mediaType: string,
	recordingId: string?,
	status: "completed" | "partial",
	warnings: { string },
}

local function texts(result: unknown): string
	local content = Mcp.record(result).content
	assert(type(content) == "table", "Studio MCP response has no content")
	local chunks: { string } = {}
	for _, value in content do
		local block = Mcp.record(value)
		if block.type == "text" and type(block.text) == "string" then
			table.insert(chunks, block.text)
		end
	end
	return table.concat(chunks, "\n")
end

local function find(value: unknown, runId: string): Core.Report?
	if type(value) == "string" then
		local parsed, object = pcall(Wire.parse, value)
		if parsed then
			return find(object, runId)
		end
	elseif type(value) == "table" then
		local object = Wire.record(value)
		if object.runId ~= nil then
			return Channel.receive(value, runId)
		end
		for _, child in value do
			local report = find(child, runId)
			if report ~= nil then
				return report
			end
		end
	end
	return nil
end

local function report(payload: string, runId: string): Core.Report?
	return find(Wire.parse(payload), runId)
end

local function decodeBase64(text: string): string
	local decoded = Base64.decode((string.gsub(text, "%s", "")))
	assert(decoded ~= nil, "capture image data is not base64")
	return decoded
end

local function saveCapture(result: unknown, directory: string, stem: string): Image
	local content = Mcp.record(result).content
	assert(type(content) == "table", "capture returned no image content")
	for _, item in content do
		local image = Mcp.record(item)
		if image.type == "image" then
			assert(
				type(image.data) == "string" and (image.mimeType == "image/png" or image.mimeType == "image/jpeg"),
				"capture returned unsupported image data"
			)
			local mediaType = image.mimeType
			local output = directory .. "/" .. stem .. (if mediaType == "image/png" then ".png" else ".jpg")
			fs.writeStringToFile(output, decodeBase64(image.data))
			assert(Media.mediaType(fs.readFileToString(output)) == mediaType, "capture bytes do not match image type")
			return { reference = output, mediaType = mediaType }
		end
	end
	error("Studio capture returned no image", 0)
end

local function videoPath(value: unknown): string?
	if type(value) == "string" then
		return if string.lower(string.sub(value, -4)) == ".mp4" then value else nil
	elseif type(value) == "table" then
		for _, child in value do
			local found = videoPath(child)
			if found ~= nil then
				return found
			end
		end
	end
	return nil
end

local function videoWarnings(fields: { [string]: unknown }): { string }
	local warnings: { string } = {}
	for key, value in fields do
		if string.find(string.lower(key), "warning", 1, true) ~= nil then
			if type(value) == "string" then
				table.insert(warnings, value)
			elseif type(value) == "table" then
				for _, item in value do
					table.insert(warnings, if type(item) == "string" then item else Wire.encode(item))
				end
			end
		end
	end
	table.sort(warnings)
	return warnings
end

local function saveVideo(text: string, directory: string, stem: string): Video
	local parsed, value = pcall(Wire.parse, text)
	assert(parsed and type(value) == "table", "video capture returned no JSON record")
	local fields = Wire.record(value)
	local status = fields.status
	assert(status == "completed" or status == "partial", "video capture returned status " .. tostring(status))
	local source = videoPath(fields)
	assert(source ~= nil, "video capture returned no .mp4 path")
	assert(fs.exists(source), "video capture file is missing: " .. source)
	local output = directory .. "/" .. stem .. ".mp4"
	fs.copy(source, output)
	assert(fs.exists(output) and fs.metadata(output).size > 0, "video capture copy is empty: " .. output)
	local recording = fields.recording_id
	return {
		reference = output,
		mediaType = "video/mp4",
		recordingId = if type(recording) == "string" then recording else nil,
		status = if status == "completed" then "completed" else "partial",
		warnings = videoWarnings(fields),
	}
end

return {
	texts = texts,
	report = report,
	saveCapture = saveCapture,
	saveVideo = saveVideo,
	decodeBase64 = decodeBase64,
}
