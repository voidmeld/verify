--!strict

local fs = require "@std/fs"
local io = require "@std/io"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"
local ExitStatus = require "./exit-status"

local function command(from: number): { string }
	assert(process.args[from] == "--", "the tree watchdog needs -- before the command")
	local argv: { string } = {}
	table.move(process.args, from + 1, #process.args, 1, argv)
	assert(#argv > 0, "the tree watchdog needs a command")
	return argv
end

local function emit(exitcode: number, timedOut: boolean, stdout: string, stderr: string)
	io.write(
		("verify-tree-watchdog %d %d %d %d\n"):format(exitcode, if timedOut then 1 else 0, #stdout, #stderr),
		stdout,
		stderr
	)
end

local function readIfPresent(path: string): string?
	local read, contents = pcall(fs.readFileToString, path)
	return if read then contents else nil
end

local function alive(pid: string): boolean
	local windows = system.win32
	local asked, answer = pcall(
		process.run,
		if windows then { "tasklist", "/FI", "PID eq " .. pid, "/FO", "CSV", "/NH" } else { "kill", "-0", pid },
		nil
	)
	if not asked or not windows then
		return not asked or answer.ok
	end
	return not answer.ok or string.find(answer.stdout, '"' .. pid .. '"', 1, true) ~= nil
end

local function watch(seconds: number, owner: string, argv: { string })
	local pidPath = ("%s/verify-tree-%d-%d.pid"):format(
		(string.gsub(tostring(system.tmpdir()), "\\", "/")),
		process.pid(),
		math.floor(os.clock() * 1e6)
	)
	local reporter = { tostring(process.execPath()), "run", process.args[1], "report", pidPath, "--" }
	table.move(argv, 1, #argv, 7, reporter)
	local finished: process.ProcessResult?, failure: string? = nil, nil
	task.spawn(function()
		local ran, value = pcall(process.run, reporter, nil)
		if ran then
			finished = value
		else
			failure = tostring(value)
		end
	end)
	local deadline, checkAt = os.clock() + seconds, os.clock() + 2
	while finished == nil and failure == nil and os.clock() < deadline do
		task.wait(0.02)
		if os.clock() >= checkAt then
			if not alive(owner) then
				break
			end
			checkAt = os.clock() + 2
		end
	end
	local refusal = readIfPresent(pidPath .. ".refused")
	if finished ~= nil or failure ~= nil then
		pcall(fs.remove, pidPath)
		pcall(fs.remove, pidPath .. ".refused")
		if failure ~= nil then
			emit(-1, false, "", "the tree watchdog could not start its reporter: " .. failure)
		elseif refusal ~= nil then
			emit(-1, false, "", "the command could not be started: " .. refusal)
		else
			local result = assert(finished)
			emit(ExitStatus.code(result), false, result.stdout, result.stderr)
		end
		process.exit(0)
	end
	local detail, pid = "", readIfPresent(pidPath)
	if pid ~= nil and string.match(pid, "^%d+$") ~= nil then
		local killed, result = pcall(process.run, { "taskkill", "/T", "/F", "/PID", pid }, nil)
		detail = if not killed
			then "taskkill could not be started: " .. tostring(result)
			elseif not result.ok then ("taskkill exited %d: %s%s"):format(
				ExitStatus.code(result),
				result.stdout,
				result.stderr
			)
			else ""
	end
	pcall(fs.remove, pidPath)
	pcall(fs.remove, pidPath .. ".refused")
	emit(137, true, "", detail)
	process.exit(0)
end

local role = process.args[2]
if role == "watch" then
	local seconds = tonumber(process.args[3])
	assert(seconds ~= nil and seconds > 0 and seconds < math.huge, "the tree watchdog needs a positive limit")
	local owner = process.args[4]
	assert(type(owner) == "string" and string.match(owner, "^%d+$") ~= nil, "the tree watchdog needs its owner's id")
	watch(seconds, owner, command(5))
elseif role == "report" then
	local path = process.args[3]
	assert(type(path) == "string" and path ~= "", "the tree reporter needs a process id path")
	fs.writeStringToFile(path, tostring(process.pid()))
	local inherited: process.ProcessRunOptions = { stdio = "inherit" }
	local started, result = pcall(process.run, command(4), inherited)
	if not started then
		fs.writeStringToFile(path .. ".refused", tostring(result))
		process.exit(127)
	end
	process.exit(ExitStatus.code(result))
end

return nil
