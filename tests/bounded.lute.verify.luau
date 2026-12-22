--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local temporary = require "./temporary"

local fs = require "@std/fs"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"

local Runtime = require "../src/lute/runtime"
local Bounded = require "../src/lute/bounded"
local ExitStatus = require "../src/lute/exit-status"
local Files = require "../src/lute/files"
local Host = require "../src/lute/host"

local windows = system.win32

local function runner(command: { string }): process.ProcessResult
	return process.run(command)
end

local function choose(shell: string, mechanism: Bounded.Mechanism): Bounded.Settings
	return { shell = shell, mechanism = mechanism }
end

local function available(path: string): boolean
	return fs.exists(path) or fs.exists("/usr/bin/" .. path) or fs.exists("/bin/" .. path)
end

local function sleeper(seconds: number, text: string): { string }
	if windows then
		return { "cmd", "/c", ("ping -n %d 127.0.0.1 >nul & echo %s"):format(seconds + 1, text) }
	end
	return { "/bin/sh", "-c", ("sleep %d; echo %s"):format(seconds, text) }
end

local function lute(): string
	return tostring(process.execPath())
end

local function realTree(): Bounded.Settings
	return { mechanism = "tree", watchdog = { lute(), "run", "src/lute/tree-watchdog.luau" } }
end

local function answered(stdout: string, exitcode: number?): Runtime.ProcessResult
	local code = exitcode or 0
	return { ok = code == 0, exitcode = code, stdout = stdout, stderr = "" }
end

describe("bounded host commands", function()
	it("stops a command and its children at the limit and reports a timeout", function()
		local result = Bounded.run(sleeper(600, "late"), 1)
		expect(result.ok):toEqual(false)
		expect(result.timedOut):toEqual(true)
		expect(result.stdout):toEqual ""
	end)

	if windows then
		it("kills the descendants of a timed out command through the tree watchdog", function(own)
			local root = Files.claimDirectory ".lute/tmp/verify-bounded-tests"
			own(function()
				fs.removeDirectory(root, { recursive = true })
			end)
			local marker = root .. "/marker"
			local result = Bounded.run({
				"cmd",
				"/c",
				("start /b lute run tests/programs/late-marker.luau %s 2 & ping -n 9 127.0.0.1 >nul"):format(marker),
			}, 1)
			Bounded.run(sleeper(3, "waited"), 6)
			expect(result.ok):toBe(false)
			expect(result.timedOut):toBe(true)
			expect(fs.exists(marker)):toBe(false)
		end)

		it("the descendant marker is observable when nothing kills it", function(own)
			local root = Files.claimDirectory ".lute/tmp/verify-bounded-tests"
			own(function()
				fs.removeDirectory(root, { recursive = true })
			end)
			local marker = root .. "/marker"
			local result = Bounded.run({
				"cmd",
				"/c",
				("start /b lute run tests/programs/late-marker.luau %s 1"):format(marker),
			}, 20)
			expect(result.ok):toBe(true)
			expect(fs.exists(marker)):toBe(true)
		end)
	else
		it("returns immediate exits without waiting for the timeout during timer startup", function()
			for _, status in { 0, 7, 0, 7 } do
				local began = os.clock()
				local result = Bounded.runWith(
					{ "/bin/sh", "-c", "echo early >&2; exit " .. tostring(status) },
					600,
					runner,
					nil,
					choose("sh", "auto")
				)
				expect(result.exitcode):toBe(status)
				expect(result.stderr):toBe "early\n"
				expect(result.timedOut):toBe(false)
				expect(os.clock() - began < 300):toBe(true)
			end
		end)

		local LIMIT, TICK = 9, 1

		local function instrumented(root: string, sleep: string): Bounded.Runner
			local shim = root .. "/sleep"
			fs.writeStringToFile(
				shim,
				'#!/bin/sh\nif [ "$1" = ' .. TICK .. " ]; then " .. sleep .. '; fi\nexec /bin/sleep "$@"\n'
			)
			assert(process.run({ "chmod", "+x", shim }).ok)
			return function(command: { string }, _options: Runtime.RunOptions?): Runtime.ProcessResult
				return process.run {
					"/bin/sh",
					"-c",
					'PATH="$1:$PATH"; shift; exec "$@"',
					"timer",
					root,
					table.unpack(command),
				}
			end
		end

		local function expiresOnce(marker: string): string
			return `while [ ! -s "{marker}" ]; do /bin/sleep 0.02; done; exit 0`
		end

		local function alive(pid: number): boolean
			return process.run({ "/bin/sh", "-c", 'kill -0 "$1" 2>/dev/null', "probe", tostring(pid) }).ok
		end

		local function gone(pid: number): boolean
			for _ = 1, 500 do
				if not alive(pid) then
					return true
				end
				task.wait(0.02)
			end
			return false
		end

		it("reaps the timeout sleeper before returning a completed command's status", function(_, caseContext)
			for _, status in { 0, 7 } do
				local root = temporary(caseContext, "verify-timer")
				local marker = root .. "/timer"
				local instrument = instrumented(root, `echo $$ > "{marker}"`)
				local result = Bounded.runWith({
					"/bin/sh",
					"-c",
					'while [ ! -s "$1" ]; do /bin/sleep 0.02; done; exit "$2"',
					"wait",
					marker,
					tostring(status),
				}, LIMIT, instrument, nil, choose("sh", "auto"))
				expect(result.exitcode):toBe(status)
				expect(result.timedOut):toBe(false)
				expect(alive(assert(tonumber(fs.readFileToString(marker))))):toBe(false)
			end
		end)

		it("kills the descendants of a timed out command under each shell and mechanism", function(_, caseContext)
			local root = temporary(caseContext, "verify-bounded-tests")
			local shells = { "sh" }
			if fs.exists "/bin/bash" then
				table.insert(shells, "/bin/bash")
			end
			if fs.exists "/bin/dash" then
				table.insert(shells, "/bin/dash")
			end
			local mechanisms: { Bounded.Mechanism } = { "auto", "job" }
			if available "perl" then
				mechanisms[#mechanisms + 1] = "perl"
			end
			if available "setsid" then
				mechanisms[#mechanisms + 1] = "setsid"
			end
			local ran = 0
			for _, shell in shells do
				for mechanismIndex = 1, #mechanisms do
					local mechanism: Bounded.Mechanism = mechanisms[mechanismIndex]
					ran += 1
					local settings = choose(shell, mechanism)
					local marker = ("%s/child-%d"):format(root, ran)
					local result = Bounded.runWith({
						"/bin/sh",
						"-c",
						'/bin/sleep 600 & echo $! > "$1.new"; mv "$1.new" "$1"; wait',
						"parent",
						marker,
					}, LIMIT, instrumented(root, expiresOnce(marker)), nil, settings)
					local label = ("%s %s"):format(shell, mechanism)
					expect(result.ok):toBe(false)
					expect(result.timedOut or result.unsupported):toBe(true)
					expect(fs.exists(marker)):toBe(result.timedOut)
					if result.timedOut then
						expect(gone(assert(tonumber(fs.readFileToString(marker))))):toBe(true)
					end
					if
						mechanism == "perl"
						or mechanism == "setsid"
						or (mechanism == "job" and shell == "/bin/bash")
					then
						expect(label .. " timed out " .. tostring(result.timedOut)):toBe(label .. " timed out true")
					end
				end
			end
		end)

		it("kills a command that ignores termination", function(_, caseContext)
			local root = temporary(caseContext, "verify-bounded-tests")
			local marker = root .. "/ready"
			local result = Bounded.runWith({
				"/bin/sh",
				"-c",
				"trap '' TERM; echo ready > \"$1\"; /bin/sleep 600; echo late",
				"stubborn",
				marker,
			}, LIMIT, instrumented(root, expiresOnce(marker)), nil, choose("sh", "auto"))
			expect(result.timedOut):toBe(true)
			expect(result.stdout):toBe ""
		end)

		it("kills the command at the limit although nobody reads the watchdog's errors", function(_, caseContext)
			local root = temporary(caseContext, "verify-bounded-tests")
			local ready, late = root .. "/ready", root .. "/late"
			local run = instrumented(root, expiresOnce(ready))
			local function closed(command: { string }): Runtime.ProcessResult
				return run {
					"/bin/sh",
					"-c",
					'{ "$@"; } 2>&1 >/dev/null | exec true; exit 0',
					"closed",
					table.unpack(command),
				}
			end
			Bounded.runWith({
				"/bin/sh",
				"-c",
				'exec >/dev/null 2>&1; echo "$$" > "$1.new"; mv "$1.new" "$1"; /bin/sleep 12; echo late > "$2"',
				"quiet",
				ready,
				late,
			}, LIMIT, closed, nil, choose("sh", "auto"))
			expect(gone(assert(tonumber(fs.readFileToString(ready))))):toBe(true)
			expect(fs.exists(late)):toBe(false)
		end)
	end

	it("ends the command soon after its gate was killed, alone or with the watchdog shell", function(_, context)
		if windows then
			return
		end
		local root = temporary(context, "verify-bounded-orphans")
		fs.writeStringToFile(root .. "/taskkill", '#!/bin/sh\npkill -KILL -P "$4"\nkill -KILL "$4"\n')
		assert(process.run({ "chmod", "+x", root .. "/taskkill" }).ok)
		local script =
			[[PATH="$1:$PATH"; marker="$1/$3-$4"; "$2" run tests/programs/bounded-run.luau "$3" "$marker" & gate=$!
while [ ! -s "$marker" ]; do sleep 0.05; done
read -r victim shell < "$marker"
if [ "$4" = both ]; then kill -KILL "$gate" "$shell"; else kill -KILL "$gate"; fi
{ wait "$gate"; } 2>/dev/null
tries=0
while kill -0 "$victim" 2>/dev/null && [ "$tries" -lt 150 ]; do sleep 0.1; tries=$((tries + 1)); done
if kill -0 "$victim" 2>/dev/null; then echo alive; kill -KILL "$victim"; else echo ended; fi]]
		for _, case in { { "auto", "gate" }, { "auto", "both" }, { "tree", "gate" } } do
			local ran = process.run { "/bin/sh", "-c", script, "orphan", root, lute(), case[1], case[2] }
			expect(case[1] .. " " .. case[2] .. " " .. ran.stdout):toBe(case[1] .. " " .. case[2] .. " ended\n")
		end
	end)

	it("fails closed when no mechanism may create a process group", function(_, caseContext)
		local calls = 0
		local function counted(command: { string }): Runtime.ProcessResult
			calls += 1
			return process.run(command)
		end
		local absent = Bounded.runWith({ lute(), "--version" }, 5, counted, nil, { mechanism = "tree" })
		expect(absent.unsupported):toBe(true)
		expect(absent.ok):toBe(false)
		expect(absent.timedOut):toBe(false)
		expect(calls):toBe(0)
		local broken = Bounded.runWith(
			{ lute(), "--version" },
			5,
			counted,
			nil,
			{ mechanism = "tree", watchdog = { "verify-no-such-watchdog" } }
		)
		expect(broken.unsupported):toBe(true)
		expect(broken.ok):toBe(false)
		expect(broken.stderr):toContain "could not be started"
		if not windows then
			local root = temporary(caseContext, "verify-bounded-tests")
			local marker = root .. "/never"
			local result = Bounded.runWith(
				{ "/bin/sh", "-c", "echo ran > " .. marker },
				5,
				runner,
				nil,
				{ mechanism = "none" }
			)
			expect(result.unsupported):toBe(true)
			expect(result.ok):toBe(false)
			expect(result.timedOut):toBe(false)
			expect(fs.exists(marker)):toBe(false)
		end
	end)

	it("passes through output and exit codes of commands that finish in time", function()
		if windows then
			local ok = Bounded.run({ "cmd", "/c", "echo fast" }, 5)
			expect(ok.ok):toEqual(true)
			expect(ok.stdout):toEqual "fast\r\n"
			local failed = Bounded.run({ "cmd", "/c", "echo out&(echo err)1>&2&exit 3" }, 5)
			expect(failed.ok):toEqual(false)
			expect(failed.timedOut):toEqual(false)
			expect(failed.exitcode):toEqual(3)
			expect(failed.stdout):toEqual "out\r\n"
			expect(failed.stderr):toEqual "err\r\n"
			return
		end
		local ok = Bounded.run({ "/bin/echo", "fast" }, 5)
		expect(ok.ok):toEqual(true)
		expect(ok.stdout):toEqual "fast\n"
		local failed = Bounded.run({ "/bin/sh", "-c", "echo out; echo err >&2; exit 3" }, 5)
		expect(failed.ok):toEqual(false)
		expect(failed.timedOut):toEqual(false)
		expect(failed.exitcode):toEqual(3)
		expect(failed.stderr):toEqual "err\n"
	end)
end)

describe("processes that a signal ended", function()
	it("reads an exit status the way a shell does", function()
		local function code(ended: ExitStatus.Ended): number
			return ExitStatus.code(ended)
		end
		expect(code { ok = true, exitcode = 0 }):toBe(0)
		expect(code { ok = false, exitcode = 3 }):toBe(3)
		expect(code { ok = false, exitcode = 0, signal = "9" }):toBe(137)
		expect(code { ok = false, exitcode = 0, signal = "15" }):toBe(143)
		expect(code { ok = false, exitcode = 0, signal = "unnamed" }):toBe(128)
		expect(code { ok = false, exitcode = 0, signal = "9", timedOut = true }):toBe(124)
		expect(code { ok = false, exitcode = 0 }):toBe(1)
		expect({ ExitStatus.killed(137), ExitStatus.killed(127), ExitStatus.killed(0) }):toEqual { true, false, false }
	end)

	it("fails a killed child on the host runtime, under the shell watchdog and under the tree watchdog", function()
		if windows then
			return
		end
		local suicide = { "/bin/sh", "-c", "kill -KILL $$" }
		local ended = Runtime.process.run(suicide)
		expect({ ok = ended.ok, exitcode = ended.exitcode }):toEqual { ok = false, exitcode = 137 }
		for _, result in { Bounded.run(suicide, 20), Bounded.runWith(suicide, 20, runner, nil, realTree()) } do
			expect({ result.ok, result.exitcode, result.timedOut }):toEqual { false, 137, false }
		end
	end)

	it("fails a run whose watchdog or reporter was killed", function()
		if windows then
			return
		end
		local parent = { "/bin/sh", "-c", "echo before; kill -KILL $PPID" }
		for _, result in { Bounded.run(parent, 5), Bounded.runWith(parent, 20, runner, nil, realTree()) } do
			expect({ result.ok, result.exitcode, result.timedOut }):toEqual { false, 137, false }
		end
		local settings: Bounded.Settings = { mechanism = "tree", watchdog = { "/bin/sh", "-c", "kill -KILL $$" } }
		local watchdog = Bounded.runWith({ "tool" }, 5, runner, nil, settings)
		expect({ watchdog.ok, watchdog.exitcode }):toEqual { false, 137 }
	end)
end)

describe("bounded process trees", function()
	it("starts the tree watchdog with the limit and decodes its framed result", function()
		local seen: { string } = {}
		local passed: Runtime.RunOptions? = nil
		local function fake(command: { string }, options: Runtime.RunOptions?): Runtime.ProcessResult
			seen = command
			passed = options
			return answered "verify-tree-watchdog 3 0 3 4\noutERR\n"
		end
		local settings: Bounded.Settings = { mechanism = "tree", watchdog = { "lute", "run", "watchdog.luau" } }
		local result = Bounded.runWith({ "tool", "a b" }, 1.5, fake, { cwd = "work" }, settings)
		expect(seen):toEqual {
			"lute",
			"run",
			"watchdog.luau",
			"watch",
			"2",
			tostring(process.pid()),
			"--",
			"tool",
			"a b",
		}
		expect(passed):toEqual { cwd = "work" }
		expect(result):toEqual {
			ok = false,
			exitcode = 3,
			stdout = "out",
			stderr = "ERR\n",
			timedOut = false,
			unsupported = false,
		}
		local timedOut = Bounded.runWith({ "tool" }, 1, function(): Runtime.ProcessResult
			return answered "verify-tree-watchdog 137 1 0 0\n"
		end, nil, settings)
		expect(timedOut.timedOut):toBe(true)
		expect(timedOut.ok):toBe(false)
		expect(timedOut.exitcode):toBe(137)
		local passing = Bounded.runWith({ "tool" }, 1, function(): Runtime.ProcessResult
			return answered "verify-tree-watchdog 0 0 2 0\nok"
		end, nil, settings)
		expect(passing.ok):toBe(true)
		expect(passing.stdout):toBe "ok"
	end)

	it("faults a missing, truncated or malformed tree watchdog result", function()
		local settings: Bounded.Settings = { mechanism = "tree", watchdog = { "watchdog" } }
		for _, stdout in { "", "verify-tree-watchdog 0 0 10 0\nshort", "verify-tree-watchdog zero\n", "late\n" } do
			local result = Bounded.runWith({ "tool" }, 1, function(): Runtime.ProcessResult
				return answered(stdout, 1)
			end, nil, settings)
			expect(result.ok):toBe(false)
			expect(result.timedOut):toBe(false)
			expect(result.unsupported):toBe(false)
			expect(result.stdout):toBe ""
			expect(result.stderr):toContain "no complete result"
		end
	end)

	it("declares process tree kill for both mechanisms and process groups only for POSIX", function()
		expect(Bounded.capabilities(nil)):toEqual { "posix-process-groups", "process-tree-kill" }
		expect(Bounded.capabilities { mechanism = "auto" }):toEqual {
			"posix-process-groups",
			"process-tree-kill",
		}
		expect(Bounded.capabilities { mechanism = "tree" }):toEqual { "process-tree-kill" }
		local declared: { [string]: boolean } = {}
		for _, capability in Host.capabilities(Runtime) do
			declared[capability] = true
		end
		expect(declared["process-tree-kill"]):toBe(true)
		expect(declared["posix-process-groups"] == true):toBe(not windows)
	end)

	it("the tree watchdog passes output, exit codes, arguments and start refusals through", function()
		local result = Bounded.runWith(
			{ lute(), "run", "tests/programs/exit-with.luau", "4", "a b", 'q"uote', "back\\slash\\", "" },
			30,
			runner,
			nil,
			realTree()
		)
		expect(result.exitcode):toBe(4)
		expect(result.ok):toBe(false)
		expect(result.timedOut):toBe(false)
		expect(result.stdout):toBe '[a b][q"uote][back\\slash\\][]'
		local passing =
			Bounded.runWith({ lute(), "run", "tests/programs/exit-with.luau", "0" }, 30, runner, nil, realTree())
		expect(passing.ok):toBe(true)
		local refused = Bounded.runWith({ "verify-no-such-program" }, 30, runner, nil, realTree())
		expect(refused.ok):toBe(false)
		expect(refused.unsupported):toBe(false)
		expect(refused.exitcode):toBe(-1)
		expect(refused.stderr):toContain "the command could not be started"
	end)
end)

return nil
