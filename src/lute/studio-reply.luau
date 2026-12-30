--!strict

local fs = require "@std/fs"
local Base64 = require "../codec/base64"
local Media = require "../codec/image"
local Core = require "../core"
local Channel = require "../roblox/report-channel"
local Common = require "./studio-common"
local Wire = require "./wire"

export type Clip = { name: string, from: string, to: string, path: string?, seconds: number?, detail: string? }
export type Image = { reference: string, mediaType: string }
export type Video = {
	reference: string,
	mediaType: string,
	recordingId: string?,
	status: "completed" | "partial",
	warnings: { string },
}

local function texts(result: unknown): string
	local content = Wire.record(result).content
	assert(type(content) == "table", "Studio MCP response has no content")
	local chunks: { string } = {}
	for _, value in content do
		local block = Wire.record(value)
		if block.type == "text" and type(block.text) == "string" then
			table.insert(chunks, block.text)
		end
	end
	return table.concat(chunks, "\n")
end

local function find(value: unknown, runId: string): Core.Report?
	if type(value) == "string" then
		local ok, obj = pcall(Wire.parse, value)
		return if ok then find(obj, runId) else nil
	elseif type(value) == "table" then
		if Wire.record(value).runId ~= nil then
			return Channel.receive(value, runId)
		end
		for _, child in value do
			local found = find(child, runId)
			if found ~= nil then
				return found
			end
		end
	end
	return nil
end

local function report(payload: string, runId: string): Core.Report?
	return find(Wire.parse(payload), runId)
end

local function decodeBase64(text: string): string
	return assert(Base64.decode((string.gsub(text, "%s", ""))), "capture image data is not base64")
end

local function saveCapture(result: unknown, directory: string, stem: string): Image
	local content = Wire.record(result).content
	assert(type(content) == "table", "capture returned no image content")
	for _, item in content do
		local img = Wire.record(item)
		if img.type == "image" then
			local mime = img.mimeType
			assert(
				type(img.data) == "string" and (mime == "image/png" or mime == "image/jpeg"),
				"capture returned unsupported image data"
			)
			local out = directory .. "/" .. stem .. (if mime == "image/png" then ".png" else ".jpg")
			local bytes = decodeBase64(img.data)
			assert(Media.mediaType(bytes) == mime, "capture bytes do not match image type")
			fs.writeStringToFile(out, bytes)
			return { reference = out, mediaType = mime }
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

local function saveVideo(text: string, directory: string, stem: string): Video
	local fields = assert(Common.parseRecord(text), "video capture returned no JSON record")
	local status = fields.status
	assert(status == "completed" or status == "partial", "video capture returned status " .. tostring(status))
	local source = assert(videoPath(fields), "video capture returned no .mp4 path")
	assert(fs.exists(source), "video capture file is missing: " .. source)
	local out = directory .. "/" .. stem .. ".mp4"
	fs.copy(source, out)
	assert(fs.exists(out) and fs.metadata(out).size > 0, "video capture copy is empty: " .. out)
	local warnings: { string } = {}
	for k, v in fields do
		if string.find(string.lower(k), "warning", 1, true) ~= nil then
			if type(v) == "string" then
				table.insert(warnings, v)
			elseif type(v) == "table" then
				for _, item in v do
					table.insert(warnings, if type(item) == "string" then item else Wire.encode(item))
				end
			end
		end
	end
	table.sort(warnings)
	local rec = fields.recording_id
	return {
		reference = out,
		mediaType = "video/mp4",
		recordingId = if type(rec) == "string" then rec else nil,
		status = if status == "completed" then "completed" else "partial",
		warnings = warnings,
	}
end

return { texts = texts, report = report, saveCapture = saveCapture, saveVideo = saveVideo, decodeBase64 = decodeBase64 }
