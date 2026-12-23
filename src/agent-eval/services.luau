--!strict

local Gate = require "../gate"

export type Entry = { name: string, kind: "file" | "directory" }
export type Files = {
	read: (path: string) -> string,
	write: (path: string, contents: string) -> (),
	exists: (path: string) -> boolean,
	isDirectory: (path: string) -> boolean,
	list: (path: string) -> { Entry },
	makeDirectory: (path: string) -> (),
	remove: (path: string) -> (),
	copy: (from: string, to: string) -> (),
	move: (from: string, to: string) -> (),
}
export type Line = { at: number?, text: string }
export type Command = {
	argv: { string },
	cwd: string?,
	env: { [string]: string }?,
	input: string?,
	deadlineSeconds: number,
	stamp: boolean?,
	scratch: string?,
}
export type Execution = {
	started: boolean,
	exitcode: number,
	timedOut: boolean,
	unsupported: boolean?,
	stdout: string,
	stderr: string,
	lines: { Line },
	seconds: number,
	detail: string?,
}
export type HttpRequest = {
	url: string,
	method: string,
	headers: { [string]: string },
	body: string?,
	deadlineSeconds: number,
}
export type HttpResponse = { status: number, body: string }
export type Services = {
	studio: ((
		workspace: string,
		directory: string,
		place: string,
		build: { string },
		seconds: number,
		device: string?
	) -> { config: string, close: (keep: boolean?) -> () })?,
	files: Files,
	execute: (command: Command) -> Execution,
	checks: (gate: Gate.Definition, directory: string, runId: string) -> Gate.Outcome,
	hash: (bytes: string) -> string,
	now: () -> number,
	clock: () -> number,
	spawn: (body: () -> ()) -> (),
	wait: (seconds: number) -> (),
	request: ((request: HttpRequest) -> (HttpResponse?, string?))?,
	environment: (name: string) -> string?,
	print: (line: string) -> (),
	workspaces: string,
}

local function lines(text: string): { Line }
	local result: { Line } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(result, { at = nil, text = line })
	end
	return result
end
local function parallelMap<T, R>(
	items: { T },
	limit: number,
	spawn: ((body: () -> ()) -> ())?,
	wait: ((seconds: number) -> ())?,
	fn: (index: number, item: T) -> R
): { R }
	local results: { R } = {}
	if limit <= 1 or spawn == nil or wait == nil or #items <= 1 then
		for index, item in items do
			results[index] = fn(index, item)
		end
		return results
	end
	local active, completed, nextIndex, failure: unknown, cap = 0, 0, 1, nil, math.min(limit, #items)
	while completed < #items and failure == nil do
		while active < cap and nextIndex <= #items and failure == nil do
			local index = nextIndex
			nextIndex, active = nextIndex + 1, active + 1
			spawn(function()
				local ok, out = pcall(fn, index, items[index])
				if ok then
					results[index] = out
				elseif failure == nil then
					failure = out
				end
				active, completed = active - 1, completed + 1
			end)
		end
		if completed < #items and failure == nil then
			wait(0.02)
		end
	end
	while active > 0 do
		wait(0.02)
	end
	if failure ~= nil then
		error(failure, 0)
	end
	return results
end

return { lines = lines, parallelMap = parallelMap }
