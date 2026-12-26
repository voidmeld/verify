--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Base64 = require "../src/codec/base64"
local Image = require "../src/codec/image"
local AgentEval = require "../src/agent-eval"

local PNG_HEADER = "\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\1\44\0\0\0\200\8\6\0\0\0"

local function jpeg(width: number, height: number, marker: number?): string
	local app0 = "\255\224\0\16JFIF\0\1\1\0\0\1\0\1\0\0"
	local comment = "\255\254\0\6test"
	local dht = "\255\196\0\4\0\0"
	local sof = string.pack(">BBHBHHB", 0xFF, marker or 0xC0, 11, 8, height, width, 1) .. "\1\17\0"
	return "\255\216" .. app0 .. comment .. dht .. "\255" .. sof .. "\255\217"
end

describe("base64", function()
	it("encodes every padding length", function()
		expect(AgentEval.base64):toBe(Base64)
		expect(Base64.encode ""):toBe ""
		expect(Base64.encode "M"):toBe "TQ=="
		expect(Base64.encode "Ma"):toBe "TWE="
		expect(Base64.encode "Man"):toBe "TWFu"
		expect(Base64.encode "\0\255\128"):toBe "AP+A"
	end)

	it("decodes what it encodes and refuses malformed text", function()
		local all = buffer.create(256)
		for value = 0, 255 do
			buffer.writeu8(all, value, value)
		end
		expect(Base64.decode(Base64.encode(buffer.tostring(all)))):toBe(buffer.tostring(all))
		expect(Base64.decode "TQ=="):toBe "M"
		expect(Base64.decode "TWF"):toBe(nil)
		expect(Base64.decode "T*Fu"):toBe(nil)
		expect(Base64.decode "T=Fu"):toBe(nil)
		expect(Base64.decode "Zm9v!"):toBe(nil)
		expect(Base64.decode "Zg=a"):toBe(nil)
	end)
end)

describe("image", function()
	it("names the media type from the file signature", function()
		expect(Image.mediaType(PNG_HEADER)):toBe "image/png"
		expect(Image.mediaType "\255\216\255\224"):toBe "image/jpeg"
		expect(Image.mediaType "GIF89a...."):toBe "image/gif"
		expect(Image.mediaType "RIFF\0\0\0\0WEBPVP8 "):toBe "image/webp"
		expect(Image.mediaType "<svg/>"):toBe(nil)
	end)

	it("reads the PNG size from IHDR and refuses other bytes", function()
		local width, height = Image.pngSize(PNG_HEADER)
		expect({ width, height }):toEqual { 300, 200 }
		expect((Image.pngSize(string.sub(PNG_HEADER, 1, 20)))):toBe(nil)
		expect((Image.pngSize((string.gsub(PNG_HEADER, "IHDR", "IDAT", 1))))):toBe(nil)
	end)

	it("reads baseline and progressive JPEG dimensions and dispatches PNG and JPEG in size", function()
		local baseline = jpeg(390, 844, 0xC0)
		local progressive = jpeg(1920, 1080, 0xC2)
		expect({ Image.jpegSize(baseline) }):toEqual { 390, 844 }
		expect({ Image.jpegSize(progressive) }):toEqual { 1920, 1080 }
		expect({ Image.size(PNG_HEADER) }):toEqual { 300, 200 }
		expect({ Image.size(baseline) }):toEqual { 390, 844 }
		expect((Image.jpegSize(PNG_HEADER))):toBe(nil)
		expect((Image.jpegSize "\255\216\255\217")):toBe(nil)
		expect((Image.jpegSize "\255\216\255\218\0\0")):toBe(nil)
		expect((Image.jpegSize(string.sub(baseline, 1, 24)))):toBe(nil)
		expect((Image.jpegSize(jpeg(0, 844)))):toBe(nil)
		expect((Image.size "GIF89a....")):toBe(nil)
	end)
end)

return nil
