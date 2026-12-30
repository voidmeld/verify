--!strict

local Datatypes = require "./datatypes"
local Names = require "./datatypes/names"
local Enum = require "./datatypes/enum"
local Float = require "./datatypes/float"
local UDim = require "./datatypes/udim"

export type Vector = { X: number, Y: number }
export type Dimension = { Scale: number, Offset: number }
export type Dimensions = { X: Dimension, Y: Dimension }
export type Font = { Family: string, Weight: unknown, Style: unknown }
export type TextShape = { whole: boolean, ink: number }
export type TextParameters =
	{ Text: string, Size: number, Font: Font, Width: number, RichText: boolean?, Gui: boolean? }
export type Measure = (parameters: TextParameters, unwrappedWidth: number?) -> (unknown, ...TextShape)
export type MeasureLineHeight = (parameters: TextParameters, lines: number, spacing: number) -> number
export type Truncate = (
	parameters: TextParameters,
	mode: string,
	lines: number,
	wrapped: boolean
) -> (number?, ...number?)

local function weak<K, V>(): { [K]: V }
	local values: { [K]: V } = {}
	setmetatable(values, { __mode = "ks" })
	return values
end

local function number(value: unknown): number
	assert(type(value) == "number", "expected a number")
	return value
end

local function string(value: unknown): string
	assert(type(value) == "string", "expected a string")
	return value
end

local function fields(value: unknown, kind: string): Names.Fields
	assert(Datatypes.typeName(value) == kind, "expected " .. kind)
	return Names.fields(value)
end

local function vector(value: unknown): Vector
	local valueFields = fields(value, "Vector2")
	return { X = number(valueFields.X), Y = number(valueFields.Y) }
end

local function isVector(value: unknown, x: number, y: number): boolean
	if Names.of(value) ~= "Vector2" then
		return false
	end
	local known = Names.fields(value)
	return known.X == Float.f32(x) and known.Y == Float.f32(y)
end

local function dimension(value: unknown): Dimension
	local valueFields = fields(value, "UDim")
	return { Scale = number(valueFields.Scale), Offset = number(valueFields.Offset) }
end

local function dimensions(value: unknown): Dimensions
	local xs, xo, ys, yo = UDim.fieldParts(fields(value, "UDim2"))
	return { X = { Scale = xs, Offset = xo }, Y = { Scale = ys, Offset = yo } }
end

local function font(value: unknown): Font
	local valueFields = fields(value, "Font")
	return { Family = string(valueFields.Family), Weight = valueFields.Weight, Style = valueFields.Style }
end

local function enumText(value: unknown, fallback: string): string
	if value == nil then
		return fallback
	elseif Enum.isItem(value) then
		return string(Names.fields(value)[1])
	end
	return tostring(value):match "([^%.]+)$" or fallback
end

local function enumName(value: unknown, family: string): string
	assert(Enum.isItem(value) and Enum.enumType(value) == family, "expected Enum." .. family)
	return string(Names.fields(value)[1])
end

return {
	weak = weak,
	number = number,
	string = string,
	vector = vector,
	isVector = isVector,
	dimension = dimension,
	dimensions = dimensions,
	font = font,
	enumName = enumName,
	enumText = enumText,
}
