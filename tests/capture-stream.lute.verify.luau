--!strict
local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local Stream = require "../src/core/capture-stream"
local Transport = require "../src/core/transport"

describe("captured report streams", function()
	it("reassembles interleaved frames and keeps original source lines", function()
		local segments = Transport.segment("6162", 2)
		local first = "stream|a|" .. "{one}"
		local last = "stream|a|" .. "{two}"
		local input = table.concat({ first, "raw={}", "stream|b|" .. "{two}", last }, "\r\n")
		local captures: { string } = {}
		local lines = 0
		Stream.collect(input, "raw=", "stream|", function(encoded)
			return if encoded == "{one}" then segments[1] else segments[2]
		end, function(payload, source)
			table.insert(captures, payload .. ":" .. source)
		end, function()
			lines += 1
		end)
		expect(captures):toEqual { "{}:raw={}", "ab:" .. first .. "\n" .. last }
		expect(lines):toEqual(4)
	end)
end)
return nil
