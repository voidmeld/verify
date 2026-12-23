--!strict

local fs = require "@std/fs"
local task = require "@std/task"
local Files = require "./files"
local Attach = require "./studio-attach"
local Common = require "./studio-common"
local Device = require "./studio-device"
local Install = require "./studio-install"
local Processes = require "./studio-processes"
local Reply = require "./studio-reply"

export type Options = {
	place: string,
	device: string?,
	directory: string?,
	studioExecutable: string?,
	mcpExecutable: string?,
	launchSeconds: number?,
	callSeconds: number?,
	runSeconds: number?,
	cleanupSeconds: number?,
	authorize: ((Attach.Request) -> Attach.Authorization)?,
	transport: Attach.Transport?,
	start: ((place: string, name: string, deadline: number) -> number)?,
	processes: Processes.Deps?,
}
export type Closed = { session: Attach.Cleanup, terminated: { number }, survivors: { number } }
export type Launched = {
	session: Attach.Session,
	directory: string,
	place: string,
	name: string,
	pid: number,
	close: () -> Closed,
}

local function allow(_: Attach.Request): Attach.Authorization
	return { ok = true }
end

local function listed(transport: Attach.Transport, deadline: number): ({ Attach.StudioInfo }?, string?)
	local ex = transport.call("list_roblox_studios", "{}", deadline)
	if ex.status ~= "answered" or ex.detail ~= nil then
		return nil, ex.detail or ex.status
	end
	local ok, val = pcall(function(): { Attach.StudioInfo }
		return Attach.discovered(Reply.texts(ex.result))
	end)
	return if ok then val else nil, if ok then nil else tostring(val)
end

local function open(
	options: Options,
	directory: string,
	place: string,
	name: string,
	deadline: number
): (Launched?, string?)
	local transport = options.transport or Attach.transport(assert(options.mcpExecutable), directory .. "/mcp")
	local before, pid: number? = Processes.snapshot(options.processes), nil
	local function abandon(detail: string): (Launched?, string?)
		pcall(transport.close)
		local reaped = Processes.reap(before, { root = pid, markers = { name } }, options.processes)
		return nil, detail .. Common.survivorNotice(reaped.survivors)
	end
	local previous, problem = listed(transport, deadline)
	if previous == nil then
		return abandon("the Studio MCP server did not list the open Studios: " .. tostring(problem))
	end
	local known: { [string]: boolean } = {}
	for _, s in previous do
		known[s.id] = true
	end
	local started, value = pcall(function(): number
		return if options.start ~= nil
			then options.start(place, name, deadline)
			else Processes.start(
				assert(options.studioExecutable),
				place,
				name,
				deadline,
				directory .. "/studio.log"
			)
	end)
	if not started then
		return abandon("Studio did not start: " .. tostring(value))
	end
	pid = value
	local selected: Attach.StudioInfo?, last = nil, "no listing arrived"
	while selected == nil and os.clock() < deadline do
		local studios, failure = listed(transport, deadline)
		if studios == nil then
			last = tostring(failure)
		else
			local matches: { Attach.StudioInfo } = {}
			for _, s in studios do
				if not known[s.id] and s.name == name then
					table.insert(matches, s)
				end
			end
			if #matches > 1 then
				return abandon "several new Studios opened the launched place; refusing to choose one"
			end
			selected = matches[1]
			if selected == nil then
				local names: { string } = {}
				for _, s in studios do
					table.insert(names, ("%s (%s)"):format(s.name, if known[s.id] then "open before" else "new"))
				end
				last = ("the list held %d Studio(s): %s"):format(#studios, table.concat(names, ", "))
			end
		end
		if selected == nil then
			task.wait(0.5)
		end
	end
	if selected == nil then
		return abandon("the launched Studio did not appear before its launch deadline; " .. last)
	end
	local session, refusal = Attach.attach {
		authorize = options.authorize or allow,
		studioId = selected.id,
		transport = transport,
		mode = "edit",
		callSeconds = options.callSeconds,
		runSeconds = options.runSeconds,
		cleanupSeconds = options.cleanupSeconds,
	}
	if session == nil then
		local why = assert(refusal)
		return abandon(("attach %s: %s"):format(why.kind, why.detail))
	end
	local owner, closed: Closed? = assert(pid), nil
	return {
		session = session,
		directory = directory,
		place = place,
		name = name,
		pid = owner,
		close = function(): Closed
			if closed ~= nil then
				return closed
			end
			local cleanup = session.close()
			local reaped = Processes.reap(before, { root = owner, markers = { name } }, options.processes)
			local res: Closed = { session = cleanup, terminated = reaped.terminated, survivors = reaped.survivors }
			closed = res
			return res
		end,
	},
		nil
end

local function extension(source: string): string?
	if string.sub(source, 1, 8) == "<roblox!" then
		return if string.sub(source, 1, 14) == "<roblox!\137\255\r\n\26\n" then ".rbxl" else nil
	end
	return if string.find(source, "<roblox", 1, true) ~= nil then ".rbxlx" else nil
end

local function launch(options: Options): (Launched?, string?)
	if type(options) ~= "table" or type(options.place) ~= "string" or options.place == "" then
		return nil, "launch requires the path of a Roblox place"
	elseif not fs.exists(options.place) then
		return nil, "no place exists at " .. options.place
	elseif options.device ~= nil and not Device.valid(options.device) then
		return nil, Device.INVALID
	end
	local source = fs.readFileToString(options.place)
	local fmt = extension(source)
	if fmt == nil then
		return nil, "launch requires a Roblox XML or binary place"
	end
	local studioExe, mcpExe = options.studioExecutable, options.mcpExecutable
	if (options.start == nil and studioExe == nil) or (options.transport == nil and mcpExe == nil) then
		local installed, missing = Install.locate()
		if installed == nil then
			return nil, "Roblox Studio was not found: " .. tostring(missing)
		end
		studioExe, mcpExe = studioExe or installed.studio, mcpExe or installed.mcp
	end
	local launchSeconds = options.launchSeconds or 180
	if not Common.positiveFinite(launchSeconds) then
		return nil, "the launch deadline must be finite and positive"
	end
	local dir = Files.claimDirectory(options.directory or Files.temporary "verify-studio-launch")
	local name = Common.placeName(dir, fmt)
	local place = dir .. "/" .. name
	fs.writeStringToFile(place, source)
	local settings = table.clone(options)
	settings.studioExecutable, settings.mcpExecutable = studioExe, mcpExe
	local launched, failure = open(settings, dir, place, name, os.clock() + launchSeconds)
	if launched == nil or options.device == nil then
		return launched, failure
	end
	local applied, problem = pcall(Device.apply, launched.session, options.device)
	if not applied then
		launched.close()
		return nil, tostring(problem)
	end
	return launched, nil
end

return { launch = launch, open = open, extension = extension }
