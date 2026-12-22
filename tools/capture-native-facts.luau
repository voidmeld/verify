--!strict

local process = require "@std/process"
local Lute = require "../src/lute"
local Files = require "../src/lute/files"
local Facts = require "./lib/native-facts"

local directory = process.args[2]
assert(directory and #process.args == 2, "usage: lute run tools/capture-native-facts.luau <capture-directory>")
local place = Files.temporary "Verify-Native-Facts.rbxlx"
Lute.place.build { output = place, roots = Facts.ROOTS, modules = Facts.MODULES, rootName = Facts.ROOT }
local launched, problem = Lute.studio.launch {
	place = place,
	device = "hd_1080",
	launchSeconds = 300,
	callSeconds = 90,
	runSeconds = 7200,
}
local opened = assert(launched, "native capture launch failed: " .. tostring(problem))
local session = Facts.session(opened.session)
local options: Facts.Options = {
	directory = directory,
	log = function(line: string)
		print(line)
	end,
}
local ok, outcome: unknown = pcall(Facts.capture, session, options)
opened.close()
assert(ok, tostring(outcome))
local failures = outcome
assert(type(failures) == "table", "native capture returned no outcome")
if #failures > 0 then
	print(("native facts: INCOMPLETE, %d failure(s); run the same command again to resume"):format(#failures))
	process.exit(1)
end
print("native facts: complete in " .. directory)
