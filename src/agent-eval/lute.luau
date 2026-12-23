--!strict

local sha256 = require "../lute/hash"
local fs = require "@std/fs"
local json = require "@std/json"
local net = require "@std/net"
local process = require "@std/process"
local system = require "@std/system"
local task = require "@std/task"
local time = require "@std/time"

local Adapters = require "./adapters"
local Bounded = require "../lute/bounded"
local Files = require "../lute/files"
local Gate = require "../gate"
local LuteGate = require "../lute/gate"
local Model = require "./model"
local Paths = require "../core/path"
local Powershell = require "../lute/powershell"
local Services = require "./services"
local Wire = require "../lute/wire"

export type Options = { workspaces: string?, shell: string?, print: ((line: string) -> ())? }

local STREAM =
	'out=$1; code=$2; input=$3; lute=$4; stamp=$5; err=$6; shift 6\n{ cat "$input" | "$@" 2> "$err"; echo $? > "$code"; } | "$lute" run "$stamp" "$out"'
local PLAIN = 'input=$1; shift\ncat "$input" | "$@"'
local BRIDGE = "$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'\n"
	.. "$spec = [System.IO.File]::ReadAllText($specPath) | ConvertFrom-Json; $utf8 = New-Object System.Text.UTF8Encoding($false)\n"
	.. "try { [Console]::InputEncoding = $utf8 } catch { }\n"
	.. "$info = New-Object System.Diagnostics.ProcessStartInfo; $info.FileName = $spec.file; $info.Arguments = $spec.arguments; $info.UseShellExecute = $false; $info.RedirectStandardInput = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.StandardOutputEncoding = $utf8; $info.StandardErrorEncoding = $utf8; $info.CreateNoWindow = $true\n"
	.. "$watch = [System.Diagnostics.Stopwatch]::StartNew()\n"
	.. "try { $child = [System.Diagnostics.Process]::Start($info) } catch { $m = 'the command could not start: ' + $_.Exception.Message; if ($spec.stamp) { [System.IO.File]::WriteAllText($spec.err, $m); [System.IO.File]::WriteAllText($spec.code, '127') } else { [Console]::Error.WriteLine($m) }; exit 127 }\n"
	.. "$errorSink = if ($spec.stamp) { New-Object System.IO.FileStream($spec.err, [System.IO.FileMode]::Create) } else { [Console]::OpenStandardError() }\n"
	.. "$errors = $child.StandardError.BaseStream.CopyToAsync($errorSink); $source = $null; $feed = $null\n"
	.. "if ($spec.input) { $source = [System.IO.File]::OpenRead($spec.input); $feed = $source.CopyToAsync($child.StandardInput.BaseStream) }\n"
	.. "$script:open = $true; function Close-Input { if ($script:open -and ($feed -eq $null -or $feed.IsCompleted)) { if ($source -ne $null) { $source.Dispose() }; try { $child.StandardInput.Close() } catch { }; $script:open = $false } }\n"
	.. "if ($spec.stamp) { $out = New-Object System.IO.StreamWriter($spec.out, $false, $utf8); $out.AutoFlush = $true; $c = [System.Globalization.CultureInfo]::InvariantCulture; $p = $child.StandardOutput.ReadLineAsync(); while ($true) { Close-Input; if ($p.Wait(20)) { $t = $p.Result; if ($t -eq $null) { break }; $out.Write($watch.Elapsed.TotalSeconds.ToString('F6', $c) + [char]9 + $t + [char]10); $p = $child.StandardOutput.ReadLineAsync() } }; $out.Dispose() } else { $copy = $child.StandardOutput.BaseStream.CopyToAsync([Console]::OpenStandardOutput()); while (-not $copy.Wait(20)) { Close-Input } }\n"
	.. "Close-Input; [void]$errors.Wait(5000); $child.WaitForExit(); $errorSink.Flush()\n"
	.. "if ($spec.stamp) { $errorSink.Dispose(); [System.IO.File]::WriteAllText($spec.code, [string]$child.ExitCode); exit 0 }; exit $child.ExitCode"

local function windowsArgument(word: string): string
	return if word ~= "" and string.find(word, '[%s"]') == nil
		then word
		else '"' .. string.gsub(string.gsub(word, '(\\*)"', '%1%1\\"'), "(\\*)$", "%1%1") .. '"'
end
local function absolute(path: string): string
	local v = Paths.normalize(path)
	return Paths.collapse(if Paths.absolute(v) then v else Paths.normalize(tostring(process.cwd())) .. "/" .. v)
end
local source = debug.info(1, "s")
local STAMP = Paths.join(
	Paths.parent(absolute(if source ~= nil then string.gsub(source, "^@", "") else "src/agent-eval/lute.luau")),
	"stamp.luau"
)
local function isDirectory(path: string): boolean
	return fs.exists(path) and fs.type(path) == "dir"
end
local files: Services.Files = {
	read = fs.readFileToString,
	write = fs.writeStringToFile,
	exists = fs.exists,
	isDirectory = isDirectory,
	list = function(path: string): { Services.Entry }
		local result: { Services.Entry } = {}
		for _, entry in fs.listDirectory(path) do
			local item: Services.Entry =
				{ name = entry.name, kind = if entry.type == "dir" then "directory" else "file" }
			table.insert(result, item)
		end
		return result
	end,
	makeDirectory = Files.ensureDirectory,
	remove = function(path: string)
		if isDirectory(path) then
			fs.removeDirectory(path, { recursive = true })
		elseif fs.exists(path) then
			fs.remove(path)
		end
	end,
	copy = fs.copy,
	move = fs.move,
}
local sequence = 0
local function execute(shell: string?): (command: Services.Command) -> Services.Execution
	return function(command: Services.Command): Services.Execution
		local started = time.now()
		sequence += 1
		local dir = Paths.join(
			command.scratch or Paths.join(Paths.normalize(tostring(system.tmpdir())), "verify-agent-eval-io"),
			("io-%d-%d"):format(process.pid(), sequence)
		)
		files.makeDirectory(dir)
		local outPath, codePath, errPath =
			Paths.join(dir, "stdout.stamped"), Paths.join(dir, "exit-code"), Paths.join(dir, "stderr.txt")
		local argv: { string }
		if shell == nil then
			local quoted: { string } = {}
			for i = 2, #command.argv do
				quoted[i - 1] = windowsArgument(command.argv[i])
			end
			local specPath = Paths.join(dir, "command.json")
			fs.writeStringToFile(
				specPath,
				json.serialize {
					file = command.argv[1],
					arguments = table.concat(quoted, " "),
					input = command.input or "",
					stamp = command.stamp == true,
					out = outPath,
					code = codePath,
					err = errPath,
				}
			)
			argv = Powershell.command("$specPath = '" .. string.gsub(specPath, "'", "''") .. "'\n" .. BRIDGE)
		else
			local input = command.input or "/dev/null"
			argv = if command.stamp == true
				then {
					shell,
					"-c",
					STREAM,
					"verify-agent-eval",
					outPath,
					codePath,
					input,
					Paths.normalize(tostring(process.execPath())),
					STAMP,
					errPath,
				}
				else { shell, "-c", PLAIN, "verify-agent-eval", input }
			Adapters.pushAll(argv, command.argv)
		end
		local ran = Bounded.run(argv, command.deadlineSeconds, nil, { env = command.env, cwd = command.cwd })
		local launched = not ran.unsupported and (ran.exitcode ~= -1 or ran.stderr == "" or ran.timedOut)
		local execution: Services.Execution = {
			started = launched,
			exitcode = ran.exitcode,
			timedOut = ran.timedOut,
			unsupported = ran.unsupported,
			stdout = ran.stdout,
			stderr = ran.stderr,
			lines = {},
			seconds = time.since(started),
			detail = if ran.unsupported or not launched then ran.stderr else nil,
		}
		if command.stamp == true then
			if fs.exists(outPath) then
				local text = fs.readFileToString(outPath)
				execution.stdout, execution.lines = text, Adapters.parseStamped(text)
			end
			if fs.exists(errPath) then
				execution.stderr = fs.readFileToString(errPath) .. ran.stderr
			end
			if fs.exists(codePath) then
				local code = tonumber(string.match(fs.readFileToString(codePath), "%-?%d+") or "")
				if code ~= nil then
					execution.exitcode = if code == 0 and not ran.ok then ran.exitcode else code
				end
			elseif not ran.timedOut and execution.started then
				execution.exitcode = -1
			end
		else
			execution.lines = Services.lines(ran.stdout)
		end
		pcall(files.remove, dir)
		return execution
	end
end
local function request(input: Services.HttpRequest): (Services.HttpResponse?, string?)
	local done, response: Services.HttpResponse?, problem: string? = false, nil, nil
	task.spawn(function()
		local metadata: net.Metadata = { method = input.method, headers = input.headers, body = input.body }
		local ok, value = pcall(net.request, input.url, metadata)
		if ok then
			response = { status = value.status, body = value.body }
		else
			problem = tostring(value)
		end
		done = true
	end)
	local started = time.now()
	while not done do
		if time.since(started) > input.deadlineSeconds then
			return nil, ("no answer within %d second(s)"):format(math.ceil(input.deadlineSeconds))
		end
		task.wait(0.05)
	end
	return response, problem
end
local function services(options: Options?): Services.Services
	local given: Options, started = options or {}, time.now()
	return {
		files = files,
		execute = execute(given.shell or (if system.win32 then nil else "sh")),
		checks = function(gate: Gate.Definition, directory: string, runId: string): Gate.Outcome
			return LuteGate.run(gate, { directory = directory, runId = runId })
		end,
		hash = sha256,
		now = function(): number
			return time.since(started)
		end,
		clock = function(): number
			return os.time()
		end,
		spawn = function(body: () -> ())
			task.spawn(body)
		end,
		wait = function(seconds: number)
			task.wait(seconds)
		end,
		request = request,
		environment = function(name: string): string?
			return process.env[name]
		end,
		print = given.print or function(line: string)
			print(line)
		end,
		workspaces = absolute(
			given.workspaces or Paths.join(Paths.normalize(tostring(system.tmpdir())), "verify-agent-eval")
		),
	}
end
local function loader(): Model.Loader
	return { files = files, hash = sha256, decodeJson = Wire.parse }
end

return {
	STAMP = STAMP,
	services = services,
	loader = loader,
	files = files,
	encode = Wire.pretty,
	decode = Wire.parse,
	absolute = absolute,
	sha256 = sha256,
}
