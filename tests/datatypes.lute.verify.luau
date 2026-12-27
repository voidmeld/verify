--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local probes = require "./fixtures/datatype-probes"
local Wire = require "../src/lute/wire"

local SNAPSHOT = "tests/fixtures/studio-reflection.json"
local RECORDED = "tests/fixtures/datatype-probes.json"

type Recorded = { engineVersion: string?, results: { [string]: string } }

local function recorded(): Recorded
	local parsed = Wire.record(Lute.parse(fs.readFileToString(RECORDED)))
	local version = parsed.engineVersion
	assert(version == nil or type(version) == "string")
	local results: { [string]: string } = {}
	for key, value in Wire.record(parsed.results) do
		assert(type(key) == "string" and type(value) == "string")
		results[key] = value
	end
	return { engineVersion = version, results = results }
end

local function thrown(body: () -> unknown): string
	local ok, problem = pcall(body)
	return if ok then "" else tostring(problem)
end

local function library(): Roblox.DatatypeLibrary
	return Roblox.reflectionSnapshot.library(Lute.fixture.load())
end

local function environment(types: Roblox.DatatypeLibrary): { [string]: unknown }
	local globals = Wire.record(types)
	local bridge = Lute.fixture.bridge()
	globals.Instance = { new = bridge.environment.createInstance }
	local typeName = bridge.placeEngine().typeName
	globals.typeof = typeName
	globals.type = function(value: unknown): string
		local kind = type(value)
		return if kind == "table" and typeName(value) ~= "table" then "userdata" else kind
	end
	return globals
end

local NUMBER = "[-+]?%d+%.?%d*[eE]?[-+]?%d*"

local function close(expected: string, actual: string, tolerance: number?): boolean
	if expected == actual then
		return true
	elseif tolerance == nil then
		return false
	end
	local left: { string } = {}
	local right: { string } = {}
	for token in string.gmatch(expected, NUMBER) do
		table.insert(left, token)
	end
	for token in string.gmatch(actual, NUMBER) do
		table.insert(right, token)
	end
	local shape = (string.gsub(expected, NUMBER, "#"))
	if shape ~= (string.gsub(actual, NUMBER, "#")) or #left ~= #right then
		return false
	end
	for index, token in left do
		local a, b = assert(tonumber(token)), assert(tonumber(right[index]))
		if math.abs(a - b) > tolerance * math.max(1, math.abs(a), math.abs(b)) then
			return false
		end
	end
	return true
end

describe("Roblox datatypes compared with Studio", function()
	it("every probe gives the result that Studio recorded", function()
		local recorded = recorded()
		expect(type(recorded.engineVersion)):toBe "string"
		local globals = environment(library())
		local local_: { [string]: string } = {}
		for _, probe in probes do
			local ok, value = pcall(function(): unknown
				local result = Lute.chunk.load(probe.source, { name = "probe", environment = globals })()
				return result
			end)
			local_[probe.name] = if ok
				then "ok: " .. tostring(value)
				else "error: " .. (string.gsub(tostring(value), "^[^%s:]+:%d+: ", "", 1))
		end
		local mismatches: { string } = {}
		for _, probe in probes do
			local expected = recorded.results[probe.name]
			local actual = local_[probe.name]
			if expected == nil or not close(expected, actual, probe.tolerance) then
				table.insert(
					mismatches,
					("%s\n  studio: %s\n  verify: %s"):format(probe.name, tostring(expected), actual)
				)
			end
		end
		expect(table.concat(mismatches, "\n")):toBe ""
	end)

	it("the recorded results name exactly the current probes", function()
		local recorded = recorded()
		local names: { [string]: boolean } = {}
		for _, probe in probes do
			expect(names[probe.name]):toBe(nil)
			names[probe.name] = true
		end
		local stale: { string } = {}
		for name in recorded.results do
			if not names[name] then
				table.insert(stale, name)
			end
		end
		expect(stale):toEqual {}
		expect(#probes > 100):toBe(true)
	end)
end)

describe("DateTime", function()
	local DateTime = Roblox.datatypes.DateTime

	it("compares immutable values across constructors at millisecond precision", function()
		local epoch = DateTime.fromUnixTimestamp()
		local same = library().DateTime.fromUnixTimestampMillis(0)
		local later = DateTime.fromUnixTimestampMillis(1)
		expect(type(epoch)):toBe "userdata"
		expect(Roblox.typeName(epoch)):toBe "DateTime"
		expect(Roblox.datatypes.typeof(DateTime.now())):toBe "DateTime"
		expect(epoch:ToIsoDate()):toBe "1970-01-01T00:00:00Z"
		expect(epoch == same and epoch <= same and epoch >= same):toBe(true)
		expect(epoch ~= later and epoch < later and later > same):toBe(true)
		expect(later.UnixTimestamp):toBe(0)
		expect(DateTime.fromUnixTimestamp(1.5).UnixTimestampMillis):toBe(1000)
		expect(thrown(function(): unknown
			epoch.UnixTimestamp = 1
			return nil
		end)):toContain "read-only"
	end)

	it("round trips UTC instants across the epoch, leap days and supported year limits", function()
		local samples: { [string]: number } = {
			["1400-01-01T00:00:00Z"] = -17987443200000,
			["1969-12-31T23:59:59.999Z"] = -1,
			["2001-09-09T01:46:40Z"] = 1000000000000,
			["2024-02-29T13:05:09.007Z"] = 1709211909007,
			["9999-12-31T23:59:59.999Z"] = 253402300799999,
		}
		for iso, ms in samples do
			local value = assert(DateTime.fromIsoDate(iso))
			expect(value.UnixTimestampMillis):toBe(ms)
			expect(DateTime.fromUnixTimestampMillis(ms):ToIsoDate()):toBe(iso)
		end
		local leap = assert(DateTime.fromIsoDate "2000-02-29T01:02:03.4Z")
		expect(leap:ToUniversalTime()):toEqual {
			Year = 2000,
			Month = 2,
			Day = 29,
			Hour = 1,
			Minute = 2,
			Second = 3,
			Millisecond = 400,
		}
	end)

	it("formats UTC tokens, literals and composite dates", function()
		local value = DateTime.fromUnixTimestampMillis(1709211909007)
		expect(value:FormatUniversalTime("YYYY-MM-DD[T]HH:mm:ss.SSS[Z]", "en-us")):toBe(value:ToIsoDate())
		expect(value:FormatUniversalTime("ddd DDDD hh:mm a", "en-us")):toBe "Thu 060 01:05 pm"
		expect(value:FormatUniversalTime("LLLL", "en-us")):toBe "Thursday, February 29, 2024 1:05 PM"
		expect(value:FormatUniversalTime("L LTS", "en-gb")):toBe "29/02/2024 13:05:09"
		expect(value:ToLocalTime()):toEqual(value:ToUniversalTime())
		expect(value:FormatLocalTime("YYYY-MM-DD HH:mm:ss", "en-us")):toBe "2024-02-29 13:05:09"
		expect(DateTime.fromUniversalTime(2024, 2, 29, 13, 5, 9, 7)):toEqual(value)
		expect(DateTime.fromLocalTime(2024, 2, 29, 13, 5, 9, 7)):toEqual(value)
		expect(DateTime.fromUniversalTime().UnixTimestampMillis):toBe(0)
		expect((pcall(function(): unknown
			return DateTime.fromUniversalTime(1900, 2, 29)
		end))):toBe(false)
	end)

	it("returns nil for malformed dates and rejects out-of-range timestamps", function()
		local invalid = {
			"invalid",
			"1900-02-29T00:00:00Z",
			"2024-04-31T00:00:00Z",
			"2024-01-01T24:00:00Z",
			"2024-01-01T00:00:00.Z",
			"2024-01-01T00:00:00Zextra",
		}
		for _, iso in invalid do
			expect(DateTime.fromIsoDate(iso)):toBeNil()
		end
		for _, ms in { -17987443200001, 253402300800000, math.huge, math.nan } do
			expect((pcall(DateTime.fromUnixTimestampMillis, ms))):toBe(false)
		end
	end)
end)

describe("datatype values", function()
	it("are userdata that Verify names like the engine does", function()
		local types = library()
		local values: { unknown } = {
			types.Vector2.zero,
			types.Vector3.one,
			types.CFrame.new(),
			types.Color3.new(),
			types.UDim.new(),
			types.UDim2.new(),
			types.Rect.new(),
			types.NumberRange.new(1),
			types.NumberSequence.new(1),
			types.ColorSequence.new(types.Color3.new()),
			types.BrickColor.new(1),
			types.Font.new "x",
			types.TweenInfo.new(),
			types.Content.none,
			types.Enum.FontWeight.Bold,
			types.Enum.FontWeight,
			types.Enum,
		}
		local names: { string } = {}
		for _, value in values do
			expect(type(value)):toBe "userdata"
			table.insert(names, Roblox.typeName(value))
		end
		expect(names):toEqual {
			"Vector2",
			"Vector3",
			"CFrame",
			"Color3",
			"UDim",
			"UDim2",
			"Rect",
			"NumberRange",
			"NumberSequence",
			"ColorSequence",
			"BrickColor",
			"Font",
			"TweenInfo",
			"Content",
			"EnumItem",
			"Enum",
			"Enums",
		}
		expect(types.typeof(5)):toBe "number"
		expect(types.typeName {}):toBe(nil)
		expect(thrown(function(): unknown
			return (Lute.chunk.load("return table.clone(value)", { environment = { value = types.Vector2.zero } })())
		end) ~= ""):toBe(true)
	end)

	it("keep their constructors readonly, as one place shares them between its actors", function()
		local globals = environment(library())
		for _, name in { "Vector3", "CFrame", "Color3", "UDim2", "Font", "TweenInfo", "DateTime" } do
			local write = Lute.chunk.load(name .. ".extra = 1", { environment = globals })
			expect(thrown(function(): unknown
				write()
				return nil
			end)):toContain "readonly"
		end
	end)

	it("share enum items between the snapshot defaults and the bound library", function()
		local snapshot = Lute.fixture.load(SNAPSHOT)
		local types = Roblox.reflectionSnapshot.library(snapshot)
		local database = Roblox.reflectionSnapshot.database(snapshot)
		local label = assert(database:GetClass "TextLabel")
		local alignment = label.DefaultProperties.TextXAlignment
		expect(rawequal(alignment, types.Enum.TextXAlignment.Center)):toBe(true)
		expect(Roblox.reflectionSnapshot.library(snapshot) == types):toBe(true)
		expect(types.Enum.TextXAlignment:FromValue(0)):toBe(types.Enum.TextXAlignment.Left)
		expect(thrown(function(): unknown
			return types.Enum.KeyCode
		end)):toContain 'KeyCode is not a valid member of "Enum"'
	end)

	it("keep the permissive default library and refuse catalog data it lacks", function()
		local types = Roblox.datatypes
		expect(tostring(types.Enum.Material.Plastic)):toBe "Enum.Material.Plastic"
		expect(types.Enum.Material.Plastic == types.Enum.Material.Plastic):toBe(true)
		expect(types.enumType(types.Enum.KeyCode.A)):toBe "KeyCode"
		expect(thrown(function(): unknown
			return types.BrickColor.new(1)
		end)):toContain "requires a reflection snapshot with brickColors"
		expect(thrown(function(): unknown
			return types.Font.fromEnum(types.Enum.Font.Gotham)
		end)):toContain "requires a reflection snapshot with fonts"
	end)

	it("bind a library to a catalog that the caller supplies", function()
		local types = Roblox.datatypes.create {
			enums = { Shape = { { name = "Round", value = 2 }, { name = "Square", value = 5 } } },
		}
		local shape = types.Enum.Shape
		expect(#shape:GetEnumItems()):toBe(2)
		expect(shape:FromValue(5)):toBe(shape.Square)
		expect(shape.Round.Value):toBe(2)
		expect(shape.Round:IsA "Shape"):toBe(true)
		expect(#types.Enum:GetEnums()):toBe(1)
	end)
end)

local REPEATED_PIVOT = [==[
local model, root = Instance.new("Model"), Instance.new("Part")
root.Parent, model.PrimaryPart = model, root
local goal
for degree = 1, 360 do
	local angle = math.rad(degree)
	local candidate = CFrame.lookAt(Vector3.zero, Vector3.new(math.cos(angle), 0, math.sin(angle)))
	if candidate.UpVector.Y > 1 then
		goal = candidate
		break
	end
end
if goal == nil then
	return "no lookAt target rounds past unit length"
end
root.CFrame = goal
for _ = 1, 200 do
	model:PivotTo(goal)
end
local frame = root.CFrame
for _, value in { frame:GetComponents() } do
	if value ~= value or math.abs(value) == math.huge then
		return "non-finite " .. tostring(frame)
	end
end
if (frame.Position - goal.Position).Magnitude > 1e-4 then
	return "moved " .. tostring(frame)
end
for _, axis in { frame.RightVector, frame.UpVector, frame.LookVector } do
	if math.abs(axis.Magnitude - 1) > 1e-5 then
		return "not orthonormal " .. tostring(frame)
	end
end
if math.abs(frame.LookVector:Dot(goal.LookVector) - 1) > 1e-5 then
	return "turned " .. tostring(frame)
end
return "ok"
]==]

describe("spatial fakes", function()
	it("keep a model finite and orthonormal when PivotTo repeats one target", function()
		expect(Lute.chunk.load(REPEATED_PIVOT, { environment = environment(library()) })()):toBe "ok"
	end)
end)

return nil
