--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local temporary = require "./temporary"
local F = require "./lib/checks-fixture"
local eq, be, lute = F.eq, F.be, F.lute
local fs, process, system, task = require "@std/fs", require "@std/process", require "@std/system", require "@std/task"
local Runtime = require "../src/lute/runtime"
local Bounded = require "../src/lute/bounded"
local ExitStatus = require "../src/lute/exit-status"
local Files = require "../src/lute/files"
local Host = require "../src/lute/host"

local windows = system.win32
local function runner(cmd: { string }): process.ProcessResult
	return process.run(cmd)
end
local function sh(...: string): { string }
	return { "/bin/sh", "-c", ... }
end
local function choose(shell: string, m: Bounded.Mechanism): Bounded.Settings
	return { shell = shell, mechanism = m }
end
local function sleeper(s: number, text: string): { string }
	return if windows
		then { "cmd", "/c", ("ping -n %d 127.0.0.1 >nul & echo %s"):format(s + 1, text) }
		else sh(("sleep %d; echo %s"):format(s, text))
end
local function realTree(): Bounded.Settings
	return { mechanism = "tree", watchdog = { lute, "run", "src/lute/tree-watchdog.luau" } }
end
local function answered(out: string, code: number?): Runtime.ProcessResult
	local c = code or 0
	return { ok = c == 0, exitcode = c, stdout = out, stderr = "" }
end
local function autoSh(cmd: { string }, lim: number, fn: Bounded.Runner?)
	return Bounded.runWith(cmd, lim, fn or runner, nil, choose("sh", "auto"))
end
local function treeRun(cmd: { string }, lim: number?)
	return Bounded.runWith(cmd, lim or 30, runner, nil, realTree())
end
local function readPid(p: string): number
	return assert(tonumber(fs.readFileToString(p)))
end

describe("bounded host commands", function()
	it("stops a command and its children at the limit and reports a timeout", function()
		local r = Bounded.run(sleeper(600, "late"), 1)
		eq({ r.ok, r.timedOut, r.stdout }, { false, true, "" })
	end)
	if windows then
		local function winRoot(own: (() -> ()) -> ()): string
			local root = Files.claimDirectory ".lute/tmp/verify-bounded-tests"
			own(function()
				fs.removeDirectory(root, { recursive = true })
			end)
			return root .. "/marker"
		end
		it("kills the descendants of a timed out command through the tree watchdog", function(own)
			local m = winRoot(own)
			local r = Bounded.run(
				{ "cmd", "/c", `start /b lute run tests/programs/late-marker.luau {m} 2 & ping -n 9 127.0.0.1 >nul` },
				1
			)
			Bounded.run(sleeper(3, "waited"), 6)
			eq({ r.ok, r.timedOut, fs.exists(m) }, { false, true, false })
		end)
		it("the descendant marker is observable when nothing kills it", function(own)
			local m = winRoot(own)
			local r = Bounded.run({ "cmd", "/c", `start /b lute run tests/programs/late-marker.luau {m} 1` }, 20)
			eq({ r.ok, fs.exists(m) }, { true, true })
		end)
	else
		local LIMIT, TICK = 9, 1
		local function instrumented(root: string, sleep: string): Bounded.Runner
			local shim = root .. "/sleep"
			fs.writeStringToFile(shim, `#!/bin/sh\nif [ "$1" = {TICK} ]; then {sleep}; fi\nexec /bin/sleep "$@"\n`)
			assert(process.run({ "chmod", "+x", shim }).ok)
			return function(cmd: { string }): Runtime.ProcessResult
				return process.run(sh('PATH="$1:$PATH"; shift; exec "$@"', "timer", root, table.unpack(cmd)))
			end
		end
		local function expiresOnce(m: string): string
			return `while [ ! -s "{m}" ]; do /bin/sleep 0.02; done; exit 0`
		end
		local function alive(pid: number): boolean
			return process.run(sh('kill -0 "$1" 2>/dev/null', "probe", tostring(pid))).ok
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

		it("returns immediate exits without waiting for the timeout during timer startup", function()
			for _, st in { 0, 7, 0, 7 } do
				local began = os.clock()
				local r = autoSh(sh(`echo early >&2; exit {st}`), 600)
				eq({ r.exitcode, r.stderr, r.timedOut, os.clock() - began < 300 }, { st, "early\n", false, true })
			end
		end)
		it("reaps the timeout sleeper before returning a completed command's status", function(_, ctx)
			for _, st in { 0, 7 } do
				local root = temporary(ctx, "verify-timer")
				local m = root .. "/timer"
				local cmd = sh('while [ ! -s "$1" ]; do /bin/sleep 0.02; done; exit "$2"', "wait", m, tostring(st))
				local r = autoSh(cmd, LIMIT, instrumented(root, `echo $$ > "{m}"`))
				eq({ r.exitcode, r.timedOut, alive(readPid(m)) }, { st, false, false })
			end
		end)
		it("kills the descendants of a timed out command under each shell and mechanism", function(_, ctx)
			local root, ran = temporary(ctx, "verify-bounded-tests"), 0
			local shells, mechs: { Bounded.Mechanism } = { "sh" }, { "auto", "job" }
			local extra: { Bounded.Mechanism } = { "perl", "setsid" }
			for _, p in { "/bin/bash", "/bin/dash" } do
				if fs.exists(p) then
					table.insert(shells, p)
				end
			end
			for _, m in extra do
				if fs.exists(m) or fs.exists("/usr/bin/" .. m) or fs.exists("/bin/" .. m) then
					table.insert(mechs, m)
				end
			end
			for _, shell in shells do
				for _, m in mechs do
					ran += 1
					local marker = `{root}/child-{ran}`
					local cmd = sh('/bin/sleep 600 & echo $! > "$1.new"; mv "$1.new" "$1"; wait', "parent", marker)
					local r =
						Bounded.runWith(cmd, LIMIT, instrumented(root, expiresOnce(marker)), nil, choose(shell, m))
					eq({ r.ok, r.timedOut or r.unsupported, fs.exists(marker) }, { false, true, r.timedOut })
					if r.timedOut then
						be(gone(readPid(marker)), true)
					end
					if m == "perl" or m == "setsid" or (m == "job" and shell == "/bin/bash") then
						be(`{shell} {m} timed out {r.timedOut}`, `{shell} {m} timed out true`)
					end
				end
			end
		end)
		it("kills a command that ignores termination", function(_, ctx)
			local root = temporary(ctx, "verify-bounded-tests")
			local m = root .. "/ready"
			local cmd = sh("trap '' TERM; echo ready > \"$1\"; /bin/sleep 600; echo late", "stubborn", m)
			local r = autoSh(cmd, LIMIT, instrumented(root, expiresOnce(m)))
			eq({ r.timedOut, r.stdout }, { true, "" })
		end)
		it("kills the command at the limit although nobody reads the watchdog's errors", function(_, ctx)
			local root = temporary(ctx, "verify-bounded-tests")
			local ready, late = root .. "/ready", root .. "/late"
			local run = instrumented(root, expiresOnce(ready))
			local cmd = sh(
				'exec >/dev/null 2>&1; echo "$$" > "$1.new"; mv "$1.new" "$1"; /bin/sleep 12; echo late > "$2"',
				"quiet",
				ready,
				late
			)
			autoSh(cmd, LIMIT, function(c: { string }): Runtime.ProcessResult
				return run(sh('{ "$@"; } 2>&1 >/dev/null | exec true; exit 0', "closed", table.unpack(c)))
			end)
			eq({ gone(readPid(ready)), fs.exists(late) }, { true, false })
		end)
	end
	it("ends the command soon after its gate was killed, alone or with the watchdog shell", function(_, ctx)
		if windows then
			return
		end
		local root = temporary(ctx, "verify-bounded-orphans")
		fs.writeStringToFile(root .. "/taskkill", '#!/bin/sh\npkill -KILL -P "$4"\nkill -KILL "$4"\n')
		assert(process.run({ "chmod", "+x", root .. "/taskkill" }).ok)
		local script =
			[[PATH="$1:$PATH"; marker="$1/$3-$4"; "$2" run tests/programs/bounded-run.luau "$3" "$marker" & gate=$!
while [ ! -s "$marker" ]; do sleep 0.05; done; read -r victim shell < "$marker"
if [ "$4" = both ]; then kill -KILL "$gate" "$shell"; else kill -KILL "$gate"; fi
{ wait "$gate"; } 2>/dev/null; tries=0
while kill -0 "$victim" 2>/dev/null && [ "$tries" -lt 150 ]; do sleep 0.1; tries=$((tries + 1)); done
if kill -0 "$victim" 2>/dev/null; then echo alive; kill -KILL "$victim"; else echo ended; fi]]
		for _, c in { { "auto", "gate" }, { "auto", "both" }, { "tree", "gate" } } do
			local ran = process.run(sh(script, "orphan", root, lute, c[1], c[2]))
			be(`{c[1]} {c[2]} {ran.stdout}`, `{c[1]} {c[2]} ended\n`)
		end
	end)
	it("fails closed when no mechanism may create a process group", function(_, ctx)
		local calls = 0
		local function counted(cmd: { string }): Runtime.ProcessResult
			calls += 1
			return process.run(cmd)
		end
		local a = Bounded.runWith({ lute, "--version" }, 5, counted, nil, { mechanism = "tree" })
		local untouched = calls
		local b = Bounded.runWith(
			{ lute, "--version" },
			5,
			counted,
			nil,
			{ mechanism = "tree", watchdog = { "verify-no-such-watchdog" } }
		)
		eq({ a.unsupported, a.ok, a.timedOut, untouched, b.unsupported, b.ok }, { true, false, false, 0, true, false })
		expect(b.stderr):toContain "could not be started"
		if not windows then
			local m = temporary(ctx, "verify-bounded-tests") .. "/never"
			local r = Bounded.runWith(sh("echo ran > " .. m), 5, runner, nil, { mechanism = "none" })
			eq({ r.unsupported, r.ok, r.timedOut, fs.exists(m) }, { true, false, false, false })
		end
	end)
	it("passes through output and exit codes of commands that finish in time", function()
		if windows then
			local ok, f =
				Bounded.run({ "cmd", "/c", "echo fast" }, 5),
				Bounded.run({ "cmd", "/c", "echo out&(echo err)1>&2&exit 3" }, 5)
			eq(
				{ ok.ok, ok.stdout, f.ok, f.timedOut, f.exitcode, f.stdout, f.stderr },
				{ true, "fast\r\n", false, false, 3, "out\r\n", "err\r\n" }
			)
			return
		end
		local ok, f = Bounded.run({ "/bin/echo", "fast" }, 5), Bounded.run(sh "echo out; echo err >&2; exit 3", 5)
		eq({ ok.ok, ok.stdout, f.ok, f.timedOut, f.exitcode, f.stderr }, { true, "fast\n", false, false, 3, "err\n" })
	end)
end)

describe("processes that a signal ended", function()
	it("reads an exit status the way a shell does", function()
		local c = ExitStatus.code
		local cases: { ExitStatus.Ended } = {
			{ ok = true, exitcode = 0 },
			{ ok = false, exitcode = 3 },
			{ ok = false, exitcode = 0, signal = "9" },
			{ ok = false, exitcode = 0, signal = "15" },
			{ ok = false, exitcode = 0, signal = "unnamed" },
			{ ok = false, exitcode = 0, signal = "9", timedOut = true },
			{ ok = false, exitcode = 0 },
		}
		local got = {}
		for i, item in cases do
			got[i] = c(item)
		end
		eq(got, { 0, 3, 137, 143, 128, 124, 1 })
		eq({ ExitStatus.killed(137), ExitStatus.killed(127), ExitStatus.killed(0) }, { true, false, false })
	end)
	it("fails a killed child on the host runtime, under the shell watchdog and under the tree watchdog", function()
		if windows then
			return
		end
		local suicide = sh "kill -KILL $$"
		local ended = Runtime.process.run(suicide)
		eq({ ended.ok, ended.exitcode }, { false, 137 })
		for _, r in { Bounded.run(suicide, 20), treeRun(suicide, 20) } do
			eq({ r.ok, r.exitcode, r.timedOut }, { false, 137, false })
		end
	end)
	it("fails a run whose watchdog or reporter was killed", function()
		if windows then
			return
		end
		local parent = sh "echo before; kill -KILL $PPID"
		for _, r in { Bounded.run(parent, 5), treeRun(parent, 20) } do
			eq({ r.ok, r.exitcode, r.timedOut }, { false, 137, false })
		end
		local wd = Bounded.runWith({ "tool" }, 5, runner, nil, { mechanism = "tree", watchdog = sh "kill -KILL $$" })
		eq({ wd.ok, wd.exitcode }, { false, 137 })
	end)
end)

describe("bounded process trees", function()
	it("starts the tree watchdog with the limit and decodes its framed result", function()
		local seen: { string }, passed: Runtime.RunOptions? = {}, nil
		local cfg: Bounded.Settings = { mechanism = "tree", watchdog = { "lute", "run", "watchdog.luau" } }
		local r = Bounded.runWith({ "tool", "a b" }, 1.5, function(cmd, opt)
			seen, passed = cmd, opt
			return answered "verify-tree-watchdog 3 0 3 4\noutERR\n"
		end, { cwd = "work" }, cfg)
		eq(seen, { "lute", "run", "watchdog.luau", "watch", "2", tostring(process.pid()), "--", "tool", "a b" })
		eq(passed, { cwd = "work" })
		eq(r, { ok = false, exitcode = 3, stdout = "out", stderr = "ERR\n", timedOut = false, unsupported = false })
		local to = Bounded.runWith({ "tool" }, 1, F.val(answered "verify-tree-watchdog 137 1 0 0\n"), nil, cfg)
		local ok = Bounded.runWith({ "tool" }, 1, F.val(answered "verify-tree-watchdog 0 0 2 0\nok"), nil, cfg)
		eq({ to.timedOut, to.ok, to.exitcode, ok.ok, ok.stdout }, { true, false, 137, true, "ok" })
	end)
	it("faults a missing, truncated or malformed tree watchdog result", function()
		local cfg: Bounded.Settings = { mechanism = "tree", watchdog = { "watchdog" } }
		for _, out in { "", "verify-tree-watchdog 0 0 10 0\nshort", "verify-tree-watchdog zero\n", "late\n" } do
			local r = Bounded.runWith({ "tool" }, 1, F.val(answered(out, 1)), nil, cfg)
			eq({ r.ok, r.timedOut, r.unsupported, r.stdout }, { false, false, false, "" })
			expect(r.stderr):toContain "no complete result"
		end
	end)
	it("declares process tree kill for both mechanisms and process groups only for POSIX", function()
		local both, tree = { "posix-process-groups", "process-tree-kill" }, { "process-tree-kill" }
		eq({
			Bounded.capabilities(nil),
			Bounded.capabilities { mechanism = "auto" },
			Bounded.capabilities { mechanism = "tree" },
		}, { both, both, tree })
		local caps = Host.capabilities(Runtime)
		eq(
			{ table.find(caps, "process-tree-kill") ~= nil, table.find(caps, "posix-process-groups") ~= nil },
			{ true, not windows }
		)
	end)
	it("the tree watchdog passes output, exit codes, arguments and start refusals through", function()
		local r = treeRun { lute, "run", "tests/programs/exit-with.luau", "4", "a b", 'q"uote', "back\\slash\\", "" }
		local ok = treeRun { lute, "run", "tests/programs/exit-with.luau", "0" }
		local ref = treeRun { "verify-no-such-program" }
		eq({ r.exitcode, r.ok, r.timedOut, r.stdout }, { 4, false, false, '[a b][q"uote][back\\slash\\][]' })
		eq({ ok.ok, ref.ok, ref.unsupported, ref.exitcode }, { true, false, false, -1 })
		expect(ref.stderr):toContain "the command could not be started"
	end)
end)
return nil
