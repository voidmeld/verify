--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"

local Files = require "../src/lute/files"
local Lute = require "../src/lute"
local Launch = require "../src/lute/studio-launch"
local Mcp = require "../src/lute/studio-mcp"
local Processes = require "../src/lute/studio-processes"
local Wire = require "../src/lute/wire"
local SF = require "./lib/studio-fake"

local PLACE = '<roblox version="4"><Item class="Workspace" referent="RBX0"></Item></roblox>'
local STUDIO = "C:/Roblox/RobloxStudioBeta.exe"

type World = {
	transport: Lute.StudioTransport,
	deps: Processes.Deps,
	studios: { Lute.StudioInfo },
	procs: { Processes.Proc },
	signals: { string },
	closes: number,
	listing: boolean,
}

local function answered(text: string): Mcp.Exchange
	return { status = "answered", result = SF.text(text) }
end

local function world(): World
	local processes = SF.procFake {
		{ pid = 10, ppid = 1, command = STUDIO .. " -task EditFile -localPlaceFile C:\\x\\Mine.rbxlx" },
	}
	local studios: { Lute.StudioInfo } = { { id = "earlier", name = "Mine.rbxlx" } }
	local self: World
	local transport: Lute.StudioTransport = {
		call = function(tool: string, argumentsJson: string, _: number, _: boolean?): Mcp.Exchange
			if tool == "list_roblox_studios" then
				return if self.listing
					then answered(Lute.encode { studios = self.studios })
					else { status = "unsent", detail = "the server did not start" }
			end
			local arguments = Wire.record(Wire.parse(argumentsJson), "arguments")
			return answered(tool .. ":" .. tostring(arguments.studio_id))
		end,
		close = function()
			self.closes += 1
		end,
	}
	self = {
		transport = transport,
		deps = processes.deps,
		studios = studios,
		procs = processes.procs,
		signals = processes.signals,
		closes = 0,
		listing = true,
	}
	return self
end

local function placeFile(contents: string): string
	local directory = Files.claimDirectory ".lute/tmp/studio-launch-places"
	local path = directory .. "/game.rbxlx"
	fs.writeStringToFile(path, contents)
	return path
end

type Start = (place: string, name: string, deadline: number) -> number

local function start(self: World, pid: number, place: string, studios: { Lute.StudioInfo }): number
	table.insert(self.procs, { pid = pid, ppid = 1, command = STUDIO .. " -task EditFile -localPlaceFile " .. place })
	table.move(studios, 1, #studios, #self.studios + 1, self.studios)
	return pid
end

local function opened(self: World, copies: number?): Start
	return function(place: string, name: string, _deadline: number): number
		assert(fs.exists(place) and fs.readFileToString(place) == PLACE, "the launcher copies the place")
		local studios: { Lute.StudioInfo } = {}
		for index = 1, copies or 1 do
			table.insert(studios, { id = "launched-" .. index, name = name })
		end
		return start(self, 4242, place, studios)
	end
end

local function launch(self: World, patch: ((Launch.Options) -> ())?): (Lute.StudioLaunched?, string?)
	local options: Launch.Options = {
		place = placeFile(PLACE),
		transport = self.transport,
		start = opened(self),
		processes = self.deps,
		launchSeconds = 5,
	}
	if patch ~= nil then
		patch(options)
	end
	return Lute.studio.launch(options)
end

local function launched(self: World, patch: ((Launch.Options) -> ())?): Lute.StudioLaunched
	local session, problem = launch(self, patch)
	expect(problem):toBe(nil)
	return assert(session, "the launch returned no session")
end

local function refused(self: World, needle: string, patch: ((Launch.Options) -> ())?)
	local session, problem = launch(self, patch)
	expect(session):toBe(nil)
	expect(string.find(problem or "", needle, 1, true) ~= nil):toBe(true)
end

describe("launched Studio sessions", function()
	it("copies the place, waits for the new Studio, attaches and reaps it on close", function()
		local self = world()
		local session = launched(self, function(options)
			options.directory = ".lute/tmp/studio-launch"
		end)
		expect(session.session.studio.id):toBe "launched-1"
		expect(session.pid):toBe(4242)
		expect(string.match(session.name, "^Verify%-%d+%-.+%.rbxlx$") ~= nil):toBe(true)
		expect(fs.readFileToString(session.place)):toBe(PLACE)
		local reply = session.session.execute("Edit", "return 1")
		expect(reply.text):toBe "execute_luau:launched-1"
		local closed = session.close()
		expect(closed.session.acknowledged):toBe(true)
		expect(closed.terminated):toEqual { 4242 }
		expect(closed.survivors):toEqual {}
		expect(self.signals):toEqual { "TERM:4242" }
		expect(self.closes):toBe(1)
		expect(session.close()):toBe(closed)
	end)

	it("sets the named device in Edit and refuses a launch whose device does not read back", function()
		local self = world()
		local answer = self.transport.call
		local codes: { string } = {}
		self.transport.call = function(tool: string, argumentsJson: string, deadline: number): Mcp.Exchange
			if tool == "execute_luau" then
				local arguments = Wire.record(Wire.parse(argumentsJson), "arguments")
				local code = tostring(arguments.code)
				table.insert(codes, code)
				local device = string.match(code, 'SetDeviceAsync%("([%w_]+)"%)')
				if device == "hd_1080" then
					return answered("verify-studio-device:" .. device)
				end
			end
			return answer(tool, argumentsJson, deadline)
		end
		local session = launched(self, function(options)
			options.directory, options.device = ".lute/tmp/studio-launch", "hd_1080"
		end)
		expect(#codes):toBe(1)
		expect(string.find(codes[1], 'SetDeviceAsync("hd_1080")', 1, true) ~= nil):toBe(true)
		session.close()

		local other = world()
		refused(other, "did not acknowledge device phone_portrait", function(options)
			options.directory, options.device = ".lute/tmp/studio-launch", "phone_portrait"
		end)
		expect(other.signals):toEqual { "TERM:4242" }

		local invalid, reason = Lute.studio.launch { place = placeFile(PLACE), device = "phone portrait" }
		expect(invalid):toBe(nil)
		expect(reason):toBe "Studio device must be a simulator device id such as hd_1080"
	end)

	it("selects the new Studio by its place file when the list names the DataModel", function()
		local self = world()
		table.insert(self.studios, { id = "cloud", name = "Game" })
		local session = launched(self, function(options)
			options.directory = ".lute/tmp/studio-launch"
			options.start = function(place: string, name: string): number
				return start(self, 4242, place, { { id = "launched-1", name = "Game", file = name } })
			end
		end)
		expect(session.session.studio.id):toBe "launched-1"
		expect(session.session.studio.name):toBe(session.name)
		expect(session.session.studio.file):toBe(session.name)
		session.close()
	end)

	it("never selects or stops a Studio that was open before the launch", function()
		local self = world()
		table.insert(self.studios, { id = "other", name = "Verify-1-run.rbxlx" })
		local session = launched(self)
		expect(session.session.studio.id):toBe "launched-1"
		session.close()
		expect(#self.procs):toBe(1)
		expect(self.procs[1].pid):toBe(10)
	end)

	it("reaps the Studio and reports when it never appears in the list", function()
		local self = world()
		refused(self, "did not appear", function(options)
			options.launchSeconds = 1
			options.start = function(place: string): number
				return start(self, 77, place, {})
			end
		end)
		expect(self.signals):toEqual { "TERM:77" }
		expect(self.closes >= 1):toBe(true)
	end)

	it("refuses two new Studios with the launched place", function()
		local self = world()
		refused(self, "refusing to choose", function(options)
			options.start = opened(self, 2)
		end)
		expect(self.signals):toEqual { "TERM:4242" }
	end)

	it("copies binary place bytes with the native extension and preserves cleanup", function()
		local self = world()
		local contents = "<roblox!\137\255\r\n\26\n" .. string.rep("\0", 18)
		local session = launched(self, function(options)
			options.place, options.launchSeconds = placeFile(contents), nil
			options.start = function(place: string, name: string): number
				expect(fs.readFileToString(place)):toBe(contents)
				expect(string.sub(name, -5)):toBe ".rbxl"
				table.insert(self.procs, { pid = 4242, ppid = 1, command = STUDIO .. " " .. place })
				table.insert(self.studios, { id = "binary", name = name })
				return 4242
			end
		end)
		expect(session.session.studio.id):toBe "binary"
		expect(session.close().survivors):toEqual {}
		expect(self.signals):toEqual { "TERM:4242" }
	end)

	it("refuses an invalid place and a missing MCP server before it starts Studio", function()
		local self = world()
		local started = false
		local function refuses(contents: string, needle: string)
			refused(self, needle, function(options)
				options.place, options.launchSeconds = placeFile(contents), nil
				options.start = function(): number
					started = true
					return 1
				end
			end)
		end
		for _, contents in { "<rbxl!\137\255 binary", "<roblox!\137\254\r\n\26\n", "<roblox!" } do
			refuses(contents, "XML")
		end
		self.listing = false
		refuses(PLACE, "did not list")
		expect(started):toBe(false)
	end)
end)

return nil
