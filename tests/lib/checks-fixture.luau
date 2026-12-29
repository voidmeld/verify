--!strict

local fs, process = require "@std/fs", require "@std/process"
local Checks = require "../../src/checks"
local Test = require "../harness"

local Temporary, expect = Checks.temporaryDirectory, Test.expect
local lute = tostring(process.execPath())
local scratch = tostring(process.cwd()) .. "/.lute/tmp"

local function noop(...: unknown) end
local function val<T>(v: T): (...unknown) -> T
	return function()
		return v
	end
end
local function eq(a: unknown, b: unknown)
	expect(a):toEqual(b)
end
local function be(a: unknown, b: unknown)
	expect(a):toBe(b)
end
local function hasAll(text: string, needles: { string })
	for _, needle in needles do
		expect(text):toContain(needle)
	end
end
local function write(root: string, rel: string, source: string)
	local parent = string.match(rel, "^(.*)/[^/]+$")
	if parent ~= nil then
		fs.createDirectory(root .. "/" .. parent, { makeParents = true })
	end
	fs.writeStringToFile(root .. "/" .. rel, source)
end
local function writeTree(root: string, files: { [string]: string }, prefix: string?)
	for rel, source in files do
		write(root, rel, if prefix then prefix .. source else source)
	end
end
local function temp(name: string, body: (string) -> (), parent: string?)
	Temporary.run(parent or Temporary.root(), name, function(dir)
		body(dir)
		return true
	end)
end
local function git(root: string, ...: string)
	local r = process.run({ "git", ... }, { cwd = root })
	assert(r.ok, r.stdout .. r.stderr)
end
local function gitInit(root: string, configure: boolean?)
	git(root, "init", "--quiet")
	if configure then
		git(root, "config", "user.name", "voidmeld")
		git(root, "config", "user.email", "158495725+voidmeld@users.noreply.github.com")
	end
end
local function runLute(cwd: string?, ...: string): process.ProcessResult
	return process.run({ lute, "run", ... }, if cwd then { cwd = cwd } else nil)
end

return {
	lute = lute,
	scratch = scratch,
	noop = noop,
	val = val,
	eq = eq,
	be = be,
	hasAll = hasAll,
	write = write,
	writeTree = writeTree,
	temp = temp,
	git = git,
	gitInit = gitInit,
	runLute = runLute,
}
