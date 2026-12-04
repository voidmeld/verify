--!strict

local Check = require "../src/checks/spec-source"
local Test = require "./harness"
local fs = require "@std/fs"
local process = require "@std/process"

local describe, it, expect = Test.describe, Test.it, Test.expect

describe("check-spec-value", function()
	it("scans a selected spec without admitting an unselected sibling", function(own)
		local root = ".lute/tmp/spec-source-" .. tostring(process.pid())
		fs.createDirectory(root, { makeParents = true })
		own(function()
			fs.removeDirectory(root, { recursive = true })
		end)
		local selected = root .. "/Selected.lute.verify.luau"
		local sibling = root .. "/Sibling.lute.verify.luau"
		fs.writeStringToFile(selected, 'it("logic", function() end)\n')
		fs.writeStringToFile(sibling, 'fs.readFileToString("shared/Example.luau")\n')
		expect(Check.count { selected }):toEqual {}
		expect(Check.count { sibling }):toEqual { [sibling] = 1 }
		expect(Check.count { root }):toEqual { [sibling] = 1 }
	end)
	it("refuses a specification that reads Luau source as text", function()
		local hits =
			Check.scan("shared/Example.lute.verify.luau", 'local text = fs.readFileToString("shared/Example.luau")\n')
		expect(#hits):toBe(1)
		expect(hits[1].rule):toBe "source-text"
		expect(#Check.scan("shared/Example.lute.verify.luau", 'fs.readFileToString("ops/example.json")\n')):toBe(0)
		local compiled = 'luau.load(luau.compile(\nfs.readFileToString("shared/Example.luau")\n), "fixture", env)()\n'
		expect(#Check.scan("shared/Example.lute.verify.luau", compiled)):toBe(0)
		local mixed = compiled .. 'local source = fs.readFileToString("shared/Other.luau")\n'
		expect(Check.scan("shared/Example.lute.verify.luau", mixed)[1].rule):toBe "source-text"
		local inspected = 'expect(fs.readFileToString("shared/Example.luau")):toContain("luau.compile")\n'
		expect(Check.scan("shared/Example.lute.verify.luau", inspected)[1].rule):toBe "source-text"
	end)

	it("fails only above the recorded allowance", function()
		expect(#Check.compare({ a = 2, b = 1 }, { a = 2 })):toBe(1)
		expect(#Check.compare({ a = 1 }, { a = 2 })):toBe(0)
	end)
end)

return nil
