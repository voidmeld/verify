--!strict

local VM = require "../roblox/value"
local fs = require "@std/fs"
local Path = require "@std/path"
local luau = require "@lute/luau"
local PlaceBoot = require "../roblox/place-boot"
local FixtureBridge = require "../roblox/fixture-bridge"
local Snapshot = require "../roblox/reflection-snapshot"
local Wire = require "./wire"
local TextMetrics = require "./text-metrics"
local UiFakes = require "../roblox/ui-fakes"
local Enum = require "../roblox/datatypes/enum"
local Values = require "../roblox/ui-values"

export type Options = Snapshot.Options
export type Snapshot = Snapshot.Snapshot
export type PlaceHost = PlaceBoot.Host<luau.Bytecode, () -> VM.Value>

local loadBytecode: (luau.Bytecode, string, { [string]: unknown }) -> () -> VM.Value = luau.load
local host: PlaceHost = {
	readFile = fs.readFileToString,
	compile = luau.compile,
	load = loadBytecode,
	encodeJson = Wire.encode,
	decodeJson = Wire.parse,
}
local files: PlaceBoot.Files = {
	exists = fs.exists,
	fileType = fs.type,
	listDirectory = function(path: string): { { name: string, type: string } }
		local raw = fs.listDirectory(path)
		local entries: { { name: string, type: string } } = {}
		for i, entry in raw do
			local kind: string = entry.type
			entries[i] = { name = entry.name, type = kind }
		end
		return entries
	end,
}

local DEFAULT_PATH =
	Path.format(Path.join(Path.dirname(Path.resolve(debug.info(1, "s"))), "fixtures/roblox-0.744.0.7441077.json"))
local defaultSnapshot: Snapshot.Snapshot? = nil

local function decode(path: string): Snapshot.Snapshot
	local decoded = Wire.parse(fs.readFileToString(path))
	assert(type(decoded) == "table", "reflection snapshot is not a JSON object: " .. path)
	return Snapshot.decode(decoded)
end

local function load(source: string?): Snapshot.Snapshot
	if source ~= nil then
		return decode(source)
	end
	defaultSnapshot = defaultSnapshot or decode(DEFAULT_PATH)
	return assert(defaultSnapshot)
end

local function bridge(snapshot: (string | Snapshot.Snapshot)?, options: Options?): FixtureBridge.Bridge
	local defaults: Options = {}
	local settings = table.clone(options or defaults)
	local captured = if type(snapshot) == "table" then snapshot else load(snapshot)
	if settings.ui ~= false then
		local defaultUi: UiFakes.Options = {}
		local ui = table.clone(settings.ui or defaultUi)
		if ui.measureBounds == nil then
			ui.measureBounds = TextMetrics.create()
			ui.measureLineHeight = ui.measureLineHeight or TextMetrics.heights()
			ui.truncateBounds = ui.truncateBounds or TextMetrics.truncator()
		end
		if ui.measureText == nil then
			local measure, height, library = TextMetrics.create(), TextMetrics.heights(), Snapshot.library(captured)
			ui.measureText = function(text: string, size: number, value: Enum.EnumItem, bounds: Values.Vector): unknown
				local params: Values.TextParameters =
					{ Text = text, Size = size, Font = Values.font(library.Font.fromEnum(value)), Width = bounds.X }
				local measured = Values.vector(measure(params))
				local low, high = 1, math.round(measured.Y / height(params, 1, 1))
				while low < high do
					local mid = math.ceil((low + high) / 2)
					if height(params, mid, 1) <= bounds.Y then
						low = mid
					else
						high = mid - 1
					end
				end
				return library.Vector2.new(measured.X, height(params, low, 1))
			end
		end
		settings.ui = ui
	end
	return Snapshot.bridge(captured, settings)
end

return { host = table.freeze(host), files = table.freeze(files), load = load, bridge = bridge }
