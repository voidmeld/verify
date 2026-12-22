--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"

local Lute = require "../src/lute"
local NativeInput = require "../src/roblox/native-input"
local Paths = require "../src/core/path"
local Roblox = require "../src/roblox"
local boot = require "./multiplayer-fixture"

type Client = Roblox.MultiplayerPlaceClient

local ENTRY = "src/roblox/native-input.luau"
local GRAPH = {
	"src/roblox/engine-globals/read.luau",
	"src/roblox/input-controls.luau",
	"src/roblox/input-values.luau",
	ENTRY,
}
local REFUSAL = "The current thread cannot call 'getfenv' - the target uses APIs not available in the current sandbox"
local MODULES = {
	ReplicatedStorage = {
		["$className"] = "ReplicatedStorage",
		Input = { ["$path"] = "src/roblox" },
	},
}

local function graph(entry: string): { string }
	local seen: { [string]: boolean } = {}
	local files: { string } = {}
	local function visit(path: string)
		if seen[path] then
			return
		end
		seen[path] = true
		table.insert(files, path)
		local directory = assert(string.match(path, "^(.*)/[^/]+$"))
		for line in string.gmatch(fs.readFileToString(path), "[^\n]+") do
			if string.find(line, "%f[%w]require%f[%W]") then
				local target =
					assert(string.match(line, 'require%s*%(?%s*"([^"]+)"'), path .. " has a computed require")
				assert(string.sub(target, 1, 1) == ".", path .. " requires " .. target)
				visit(Paths.collapse(directory .. "/" .. target .. ".luau", "a require left the repository"))
			end
		end
	end
	visit(entry)
	table.sort(files)
	return files
end

local COMMAND = "src/roblox/command.luau"
local SOURCE = [[
	local driver = require("./native-input").native()
	driver.key({ code = "E", down = true })
	driver.key({ code = "E", down = false })
	driver.close()
	return select(2, pcall(getfenv, 0))
]]

local function command(globals: { [string]: unknown }): unknown
	local loader = Lute.loader.new {
		globals = globals,
		files = {
			exists = function(path: string): boolean
				return path == COMMAND or fs.exists(path)
			end,
			readFile = function(path: string): string
				return if path == COMMAND then SOURCE else fs.readFileToString(path)
			end,
		},
		transform = function(_path: string, source: string): string
			return ("local function getfenv() error(%q, 0) end\n"):format(REFUSAL) .. source
		end,
	}
	return loader.require(COMMAND)
end

local function keys(client: Client): { string }
	local rows: { string } = {}
	local service = client.engine.service "UserInputService"
	client.engine.environment.event(service, "InputBegan"):Connect(function(value)
		table.insert(rows, tostring(Roblox.assertInstance(value).KeyCode))
	end)
	return rows
end

describe("native input module", function()
	it("reaches neither the simulated engine nor Core", function()
		expect(graph(ENTRY)):toEqual(GRAPH)
		expect(Roblox.inputHost.native == NativeInput.native):toBe(true)
		expect(Roblox.inputHost.device == NativeInput.device):toBe(true)
		expect(Roblox.inputHost.screenCenter == NativeInput.screenCenter):toBe(true)
	end)

	it("drives the engine from a command that may not call getfenv", function(own)
		local place = boot(own, {}, { clients = { { name = "Ada", userId = 1 } } })
		local ada = place.client "client-1"
		local types = ada.engine.datatypes
		local rows = keys(ada)
		local refusal = command { game = ada.engine.game, Enum = types.Enum, Vector2 = types.Vector2 }
		expect(refusal):toBe(REFUSAL)
		place.step()
		expect(rows):toEqual { "Enum.KeyCode.E" }
	end)

	it("explains itself in headless Lute, where no engine exists", function()
		local ok, reason = pcall(function(): unknown
			return NativeInput.native()
		end)
		expect(ok):toBe(false)
		expect(tostring(reason)):toContain "virtual input requires a Roblox engine"
		local target = { AbsolutePosition = { X = 0, Y = 0 }, AbsoluteSize = { X = 1, Y = 1 } }
		local centered, problem = pcall(NativeInput.screenCenter, target)
		expect(centered):toBe(false)
		expect(tostring(problem)):toContain "a GUI target requires a Roblox engine"
	end)

	it("reads the game of the client that calls it, also when clients share a frame", function(own)
		local place = boot(own, {
			["client/probe.client.luau"] = [[
					local input = game:GetService("ReplicatedStorage"):WaitForChild("Input")
					local read = require(input["engine-globals"].read)
					local native = require(input["native-input"]).native
					local player = game:GetService("Players").LocalPlayer
					local driver = native()
					repeat task.wait() until player:GetAttribute("Go")
					local seen = read()
					script:SetAttribute("Name", seen.game:GetService("Players").LocalPlayer.Name)
					script:SetAttribute("Same", seen.game == game and seen.Enum == Enum)
					local code = if player.Name == "Ada" then "A" else "B"
					driver.key({ code = code, down = true })
					task.wait(0.1)
					driver.key({ code = code, down = false })
					driver.close()
				]],
		}, { clients = { { name = "Ada", userId = 1 }, { name = "Bo", userId = 2 } } }, MODULES)
		local ada, bo = place.client "client-1", place.client "client-2"
		local rows = { keys(ada), keys(bo) }
		ada.player:SetAttribute("Go", true)
		bo.player:SetAttribute("Go", true)
		place.sleep(0.5)
		expect(rows):toEqual { { "Enum.KeyCode.A" }, { "Enum.KeyCode.B" } }
		for _, client in place.clients() do
			local probe = assert(client.player:FindFirstChild("probe", true))
			expect(probe:GetAttribute "Name"):toBe(client.subject.name)
			expect(probe:GetAttribute "Same"):toBe(true)
		end
	end)
end)

return nil
