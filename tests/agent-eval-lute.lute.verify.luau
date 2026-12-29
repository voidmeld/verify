--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local process = require "@std/process"
local system = require "@std/system"
local E = require "../src/agent-eval"
local B = E.lute

local ROOT = B.absolute ".lute/tmp/agent-eval-lute"
local LUTE = B.absolute(tostring(process.execPath()))

local AGENT = table.concat({
	'local fs, io, p, t = require("@std/fs"), require("@lute/io"), require("@std/process"), require("@std/task")',
	"local ok, inp = pcall(io.read)",
	'io.write(\'{"echo":"\' .. (if ok then inp:gsub("%s+$", "") else "") .. \'"}\\n\')',
	"local s = p.args[2]",
	'while s do for _, e in fs.listDirectory(s) do local f = s .. "/" .. e.name .. "/stdout.stamped"',
	'if fs.exists(f) and fs.readFileToString(f):find("echo", 1, true) then s = nil break end end t.wait(0.01) end',
	't.wait(0.4) io.write(\'{"type":"result"}\\n\') p.exit(3)',
}, "\n")
local SLEEPER = 'require("@std/task").wait(600) print("late")'
local ECHO_ARGS = 'local p = require("@std/process") for i = 2, #p.args do print("<" .. p.args[i] .. ">") end'

local function prepare()
	local files = B.files
	if files.exists(ROOT) then
		files.remove(ROOT)
	end
	files.makeDirectory(ROOT .. "/scratch")
	files.write(ROOT .. "/agent.luau", AGENT)
	files.write(ROOT .. "/sleeper.luau", SLEEPER)
	files.write(ROOT .. "/arguments.luau", ECHO_ARGS)
	files.write(ROOT .. "/prompt.md", "hello")
	return ROOT, B.services { workspaces = ROOT .. "/live" }
end

local function cmd(root: string, argv: { string }, stamp: boolean, deadline: number, input: string?): E.Command
	return {
		argv = argv,
		cwd = root,
		input = input,
		deadlineSeconds = deadline,
		stamp = stamp,
		scratch = root .. "/scratch",
	}
end

describe("agent evaluation Lute binding", function()
	it("stamps each output line, feeds the prompt file and keeps the exit code", function()
		local root, svc = prepare()
		local ex = svc.execute(
			cmd(root, { LUTE, "run", root .. "/agent.luau", root .. "/scratch" }, true, 300, root .. "/prompt.md")
		)
		local a, b = assert(ex.lines[1].at), assert(ex.lines[2].at)
		expect({ ex.started, ex.timedOut, ex.exitcode, #ex.lines }):toEqual { true, false, 3, 2 }
		expect({ ex.lines[1].text, ex.lines[2].text }):toEqual { '{"echo":"hello"}', '{"type":"result"}' }
		expect({ b - a >= 0.3, ex.seconds >= b }):toEqual { true, true }
	end)

	it("fails a run whose recorder was killed although the command succeeded", function()
		if system.win32 then
			return
		end
		local root, svc = prepare()
		local kill = 'group=$(ps -o ppid= -p "$PPID"); pkill -KILL -P "$((group))" lute; exit 0'
		local ex = svc.execute(cmd(root, { "/bin/sh", "-c", kill }, true, 60))
		expect({ ex.timedOut, ex.exitcode }):toEqual { false, 137 }
	end)

	it("captures plain output and stops a command at its deadline", function()
		local root, svc = prepare()
		local plain = svc.execute(cmd(root, { LUTE, "run", root .. "/agent.luau" }, false, 300))
		local late = svc.execute(cmd(root, { LUTE, "run", root .. "/sleeper.luau" }, true, 1))
		expect({ plain.exitcode, plain.lines[1].at, #late.lines }):toEqual { 3, nil, 0 }
		expect({ plain.lines[1].text, late.timedOut }):toEqual { '{"echo":""}', true }
	end)

	it("passes arguments with spaces, quotes and backslashes unchanged", function()
		local root, svc = prepare()
		local argv, expected, echoed: { string } = { LUTE, "run", root .. "/arguments.luau" }, {}, {}
		for _, w in { "plain", "two words", 'say "hi"', "trailing\\", 'back\\"quote', "", "tab\tand" } do
			argv[#argv + 1], expected[#expected + 1] = w, "<" .. w .. ">"
		end
		local ex = svc.execute(cmd(root, argv, false, 300))
		for i, line in ex.lines do
			echoed[i] = line.text
		end
		expect({ ex.exitcode, echoed }):toEqual { 0, expected }
	end)

	it("copies, lists, moves and removes trees through the file binding", function()
		local root = prepare()
		local files = B.files
		files.makeDirectory(root .. "/tree/a/b")
		files.write(root .. "/tree/a/b/c.txt", "c")
		files.write(root .. "/tree/top.txt", "t")
		local listed = files.list(root .. "/tree")
		table.sort(listed, function(a: { name: string }, b: { name: string }): boolean
			return a.name < b.name
		end)
		files.copy(root .. "/tree/top.txt", root .. "/tree/a/copy.txt")
		local copied = files.read(root .. "/tree/a/copy.txt")
		files.move(root .. "/tree", root .. "/moved")
		local movedOk, gone = files.isDirectory(root .. "/moved/a/b"), files.exists(root .. "/tree")
		files.remove(root .. "/moved")
		expect(listed):toEqual { { name = "a", kind = "directory" }, { name = "top.txt", kind = "file" } }
		expect({ copied, movedOk, gone, files.exists(root .. "/moved") }):toEqual { "t", true, false, false }
		expect({ B.absolute "/x/./y/../z", B.absolute "C:\\a\\b" }):toEqual { "/x/z", "C:/a/b" }
		expect({ B.STAMP:sub(-10), #B.sha256 "abc" }):toEqual { "stamp.luau", 64 }
		expect(B.sha256 "abc"):toBe "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	end)
end)

return nil
