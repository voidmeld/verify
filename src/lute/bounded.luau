--!strict

local process = require "@std/process"
local ExitStatus = require "./exit-status"
local Runtime = require "./runtime"

export type Result = {
	ok: boolean,
	exitcode: number,
	stdout: string,
	stderr: string,
	timedOut: boolean,
	unsupported: boolean,
}
export type Runner = (argv: { string }, options: Runtime.RunOptions?) -> Runtime.ProcessResult
export type Mechanism = Runtime.BoundedMechanism
export type Settings = Runtime.BoundedSettings

local MARKER = "verify_bounded_timeout"
local UNSUPPORTED = "verify_bounded_unsupported"
local WATCHDOG = [[
limit=$1; mode=$2; shift 2
spawn() { case $1 in
  job) set -m 2>/dev/null; shift; "$@" & child=$! ;;
  setsid) shift; setsid "$@" & child=$! ;;
  perl) shift; perl -MPOSIX -e 'POSIX::setsid(); exec { $ARGV[0] } @ARGV' -- "$@" & child=$! ;;
esac; }
probe() {
  spawn $1 sleep 30; pr=$child; i=0; ok=1; patience=50
  [ "$1" = job ] && patience=10
  while ! kill -0 "-$pr" 2>/dev/null; do
    i=$((i + 1)); [ $i -gt $patience ] && { ok=0; break; }; sleep 0.02
  done
  kill -KILL "-$pr" 2>/dev/null; kill -KILL "$pr" 2>/dev/null
  { wait "$pr"; } 2>/dev/null; set +m 2>/dev/null; [ $ok = 1 ]
}
launch=
for m in job setsid perl; do
  [ "$mode" = auto ] || [ "$mode" = "$m" ] || continue
  [ "$m" = job ] || command -v "$m" >/dev/null 2>&1 || continue
  probe $m && { launch=$m; break; }
done
[ -z "$launch" ] && { echo verify_bounded_unsupported >&2; exit 125; }
spawn "$launch" "$@"; target=$child
spawn "$launch" sh -c 'exec 3>&2 2>/dev/null; trap "exit 0" TERM; trap "" PIPE; left=$1
while [ "$left" -gt 0 ]; do sleep 1 >/dev/null; left=$((left - 1))
  if ! kill -0 "$3" || ! kill -0 "$4"; then kill -KILL "-$2"; exit 0; fi
done
if kill -0 "-$2"; then echo verify_bounded_timeout >&3; kill -KILL "-$2"; fi' verify-timer "$limit" "$target" "$PPID" "$$"
dog=$child; { wait "$target"; } 2>/dev/null; status=$?
exec 2>/dev/null; kill -TERM "$dog"; attempt=0
while kill -TERM "-$dog" && [ "$attempt" -lt 5 ]; do
  [ "$attempt" = 0 ] && sleep 0.002 || sleep 0.02; attempt=$((attempt + 1))
done
[ "$attempt" = 5 ] && kill -KILL "-$dog"; wait "$dog"; exit "$status"
]]

local function refused(stderr: string, unsupported: boolean, exitcode: number?): Result
	return {
		ok = false,
		exitcode = exitcode or -1,
		stdout = "",
		stderr = stderr,
		timedOut = false,
		unsupported = unsupported,
	}
end

local function tree(
	argv: { string },
	seconds: number,
	runner: Runner,
	options: Runtime.RunOptions?,
	watchdog: { string }?
): Result
	if watchdog == nil or #watchdog == 0 then
		return refused("no tree watchdog is configured, so no process tree can be bounded", true)
	end
	local command = table.clone(watchdog)
	local n = #command
	command[n + 1], command[n + 2], command[n + 3], command[n + 4] =
		"watch", tostring(math.ceil(seconds)), tostring(process.pid()), "--"
	table.move(argv, 1, #argv, n + 5, command)
	local called, ran = pcall(runner, command, options)
	if not called then
		return refused("the tree watchdog could not be started: " .. tostring(ran), true)
	end
	local status = ExitStatus.code(ran)
	local code, flag, outBytes, errBytes =
		string.match(ran.stdout, "^verify%-tree%-watchdog (%-?%d+) ([01]) (%d+) (%d+)\n")
	local header = string.find(ran.stdout, "\n", 1, true)
	local outLen, errLen = tonumber(outBytes), tonumber(errBytes)
	if not code or not header or not outLen or not errLen or #ran.stdout ~= header + outLen + errLen then
		return refused(
			"the tree watchdog returned no complete result: " .. ran.stderr .. ran.stdout,
			false,
			if status ~= 0 then status else -1
		)
	end
	local exitcode, timedOut = assert(tonumber(code)), flag == "1"
	return {
		ok = exitcode == 0 and not timedOut,
		exitcode = exitcode,
		stdout = string.sub(ran.stdout, header + 1, header + outLen),
		stderr = string.sub(ran.stdout, header + outLen + 1),
		timedOut = timedOut,
		unsupported = false,
	}
end

local function capabilities(settings: Settings?): { string }
	return if settings ~= nil and settings.mechanism == "tree"
		then { "process-tree-kill" }
		else { "posix-process-groups", "process-tree-kill" }
end

local function runWith(
	argv: { string },
	seconds: number,
	runner: Runner,
	options: Runtime.RunOptions?,
	settings: Settings?
): Result
	assert(#argv > 0 and seconds > 0 and seconds < math.huge, "bounded run needs a command and a positive limit")
	local chosen: Settings = settings or {}
	if chosen.mechanism == "tree" then
		return tree(argv, seconds, runner, options, chosen.watchdog)
	end
	local command = {
		chosen.shell or "sh",
		"-c",
		WATCHDOG,
		"verify-bounded",
		tostring(math.ceil(seconds)),
		chosen.mechanism or "auto",
	}
	table.move(argv, 1, #argv, 7, command)
	local called, ran = pcall(runner, command, options)
	if not called then
		return refused(tostring(ran), false)
	end
	local status = ExitStatus.code(ran)
	local stderr = string.gsub(ran.stderr, "%[%d+%][%+%-]?%s+[^\n]*\n?", "")
	if string.find(stderr, UNSUPPORTED, 1, true) ~= nil then
		return refused("no mechanism could create a process group for the command (job control, setsid or perl)", true)
	end
	local timedOut = string.find(stderr, MARKER, 1, true) ~= nil
	return {
		ok = status == 0 and not timedOut,
		exitcode = status,
		stdout = ran.stdout,
		stderr = if timedOut then string.gsub(stderr, MARKER .. "\n?", "") else stderr,
		timedOut = timedOut,
		unsupported = false,
	}
end

local function run(argv: { string }, seconds: number, runner: Runner?, options: Runtime.RunOptions?): Result
	return runWith(argv, seconds, runner or Runtime.process.run, options, Runtime.bounded)
end

return { capabilities = capabilities, run = run, runWith = runWith }
