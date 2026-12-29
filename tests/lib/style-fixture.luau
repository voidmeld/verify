--!strict

local Brief = require "../brief"
local expect = require("../harness").expect

local constant = Brief.constant

local Roblox = require "../../src/roblox"

local Lute = require "../../src/lute"

local function fixture(own: (() -> ...unknown) -> (), shared: boolean?)
	local roots: { Roblox.Instance } = {}
	local reads: { [Roblox.Instance]: number } = {}
	local layoutReads: { [Roblox.Instance]: number } = {}
	local styleVisits: { [Roblox.Object]: number } = {}
	local readStyled: (Roblox.Instance, string) -> unknown = function()
		error "style reader unavailable"
	end
	local bridge = Lute.fixture.bridge(nil, {
		ui = { measureBounds = false, measureText = false },
		layout = {
			read = function(object, property)
				layoutReads[object] = (layoutReads[object] or 0) + 1
				if property == "Size" then
					reads[object] = (reads[object] or 0) + 1
				end
				return readStyled(object, property)
			end,
			roots = constant(roots),
			viewport = constant { X = 800, Y = 600 },
		},
	})
	own(bridge.close)
	local env, ui, layout = bridge.environment, assert(bridge.ui), assert(bridge.layout)
	local types = bridge.placeEngine().datatypes
	readStyled = ui.styled
	local selectors: { [Roblox.Object]: number } = {}
	local isAlive = env.isAlive
	env.isAlive = function(object)
		styleVisits[object] = (styleVisits[object] or 0) + 1
		return isAlive(object)
	end
	local propertyOf = env.propertyOf
	env.propertyOf = function(object, property)
		if property == "Selector" then
			selectors[object] = (selectors[object] or 0) + 1
		end
		return propertyOf(object, property)
	end
	local function set(object: Roblox.Instance, name: string, value: unknown)
		env.method(object, "SetProperty")(object, name, value)
	end
	local function resize(rule: Roblox.Instance, width: number, height: number)
		set(rule, "Size", types.UDim2.fromOffset(width, height))
	end
	local function sized(object: Roblox.Instance, width: number, height: number)
		expect(object.AbsoluteSize):toEqual(types.Vector2.new(width, height))
	end
	local function lays(object: Roblox.Instance, width: number, height: number)
		layout.step()
		sized(object, width, height)
	end
	local container = if shared then env.createInstance "Folder" else nil
	if container then
		table.insert(roots, container)
	end
	local function mount()
		local root = env.createInstance("ScreenGui", { Parent = container })
		local frame = env.createInstance("Frame", { Parent = root })
		local sheet = env.createInstance "StyleSheet"
		local rule = env.createInstance("StyleRule", { Parent = sheet, Selector = "Frame" })
		resize(rule, 200, 100)
		local link = env.createInstance("StyleLink", { Parent = root, StyleSheet = sheet })
		if container == nil then
			table.insert(roots, root)
		end
		return { root = root, frame = frame, sheet = sheet, rule = rule, link = link }
	end
	local function settle()
		layout.step()
		layout.step()
		table.clear(reads)
		table.clear(selectors)
		table.clear(layoutReads)
		table.clear(styleVisits)
	end
	return {
		env = env,
		ui = ui,
		layout = layout,
		types = types,
		mount = mount,
		set = set,
		resize = resize,
		sized = sized,
		lays = lays,
		settle = settle,
		reads = reads,
		layoutReads = layoutReads,
		styleVisits = styleVisits,
		selectors = selectors,
		roots = roots,
		close = bridge.close,
	}
end

return { fixture = fixture }
