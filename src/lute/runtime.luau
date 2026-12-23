--!strict

local fs = require "@std/fs"
local path = require "@std/path"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"
local ExitStatus = require "./exit-status"

export type Fs = {
	read: (path: string) -> string,
	write: (path: string, contents: string) -> (),
	exists: (path: string) -> boolean,
	createDirectory: (path: string) -> (),
	remove: (path: string) -> (),
}
export type ProcessResult = {
	ok: boolean,
	exitcode: number,
	stdout: string,
	stderr: string,
	read signal: string?,
	read timedOut: boolean?,
}
export type RunOptions = { env: { [string]: string }?, cwd: string? }
export type Process = {
	arguments: { string },
	exit: (code: number) -> (),
	run: (argv: { string }, options: RunOptions?) -> ProcessResult,
}
export type Time = { clock: () -> number, spawn: (task: () -> ()) -> (), wait: (seconds: number) -> () }
export type Stdio = { print: (line: string) -> () }
export type BoundedMechanism = "auto" | "job" | "setsid" | "perl" | "tree" | "none"
export type BoundedSettings = { shell: string?, mechanism: BoundedMechanism?, watchdog: { string }? }
export type Runtime = { fs: Fs, process: Process, time: Time, stdio: Stdio, bounded: BoundedSettings? }

local args: { string } = {}
table.move(process.args, 2, #process.args, 1, args)

local bounded: BoundedSettings? = if system.win32
	then {
		mechanism = "tree",
		watchdog = {
			path.format(process.execPath()),
			"run",
			path.format(path.join(path.dirname(path.resolve(debug.info(1, "s"))), "tree-watchdog.luau")),
		},
	}
	else nil

local runtime: Runtime = {
	fs = {
		read = fs.readFileToString,
		write = fs.writeStringToFile,
		exists = fs.exists,
		createDirectory = function(p: string)
			fs.createDirectory(p)
		end,
		remove = fs.remove,
	},
	process = {
		arguments = args,
		exit = function(code: number)
			process.exit(code)
		end,
		run = function(argv: { string }, options: RunOptions?): ProcessResult
			local settings: process.ProcessRunOptions =
				{ cwd = if options then options.cwd else nil, stdio = nil, env = nil, timeout = nil }
			if options and options.env then
				local merged: { [string]: string } = {}
				for k, v in process.env do
					merged[k] = v
				end
				for k, v in options.env do
					merged[k] = v
				end
				settings.env = merged
			end
			local ended = process.run(argv, settings)
			return { ok = ended.ok, exitcode = ExitStatus.code(ended), stdout = ended.stdout, stderr = ended.stderr }
		end,
	},
	time = {
		clock = os.clock,
		spawn = function(body: () -> ())
			task.spawn(body)
		end,
		wait = function(seconds: number)
			task.wait(seconds)
		end,
	},
	stdio = {
		print = function(line: string)
			print(line)
		end,
	},
	bounded = bounded,
}

return runtime
