--!strict

local Enum = require "./enum"
local Float = require "./float"
local Names = require "./names"

local f32 = Float.f32

local Vector2ValueFields: {
	X: number,
	Y: number,
	Magnitude: number,
	Unit: Vector2Value,
	Lerp: (self: Vector2Value, goal: Vector2Value, alpha: number) -> Vector2Value,
	Dot: (self: Vector2Value, other: Vector2Value) -> number,
	Cross: (self: Vector2Value, other: Vector2Value) -> number,
	Abs: (self: Vector2Value) -> Vector2Value,
	Ceil: (self: Vector2Value) -> Vector2Value,
	Floor: (self: Vector2Value) -> Vector2Value,
	Sign: (self: Vector2Value) -> Vector2Value,
	Max: (self: Vector2Value, ...Vector2Value) -> Vector2Value,
	Min: (self: Vector2Value, ...Vector2Value) -> Vector2Value,
	Angle: (self: Vector2Value, other: Vector2Value, isSigned: boolean?) -> number,
	FuzzyEq: (self: Vector2Value, other: Vector2Value, epsilon: number?) -> boolean,
}
local Vector2ValueMeta: {
	__add: (Vector2Value, Vector2Value) -> Vector2Value,
	__sub: (Vector2Value, Vector2Value) -> Vector2Value,
	__mul: (Vector2Value | number, Vector2Value | number) -> Vector2Value,
	__div: (Vector2Value | number, Vector2Value | number) -> Vector2Value,
	__idiv: (Vector2Value, Vector2Value | number) -> Vector2Value,
	__unm: (Vector2Value) -> Vector2Value,
	__eq: (Vector2Value, Vector2Value) -> boolean,
	__tostring: (Vector2Value) -> string,
}

export type Vector2Value = typeof(setmetatable(Vector2ValueFields, Vector2ValueMeta))

local Vector3ValueFields: {
	X: number,
	Y: number,
	Z: number,
	Magnitude: number,
	Unit: Vector3Value,
	Lerp: (self: Vector3Value, goal: Vector3Value, alpha: number) -> Vector3Value,
	Dot: (self: Vector3Value, other: Vector3Value) -> number,
	Cross: (self: Vector3Value, other: Vector3Value) -> Vector3Value,
	Abs: (self: Vector3Value) -> Vector3Value,
	Ceil: (self: Vector3Value) -> Vector3Value,
	Floor: (self: Vector3Value) -> Vector3Value,
	Sign: (self: Vector3Value) -> Vector3Value,
	Max: (self: Vector3Value, ...Vector3Value) -> Vector3Value,
	Min: (self: Vector3Value, ...Vector3Value) -> Vector3Value,
	Angle: (self: Vector3Value, other: Vector3Value, axis: Vector3Value?) -> number,
	FuzzyEq: (self: Vector3Value, other: Vector3Value, epsilon: number?) -> boolean,
}
local Vector3ValueMeta: {
	__add: (Vector3Value, Vector3Value) -> Vector3Value,
	__sub: (Vector3Value, Vector3Value) -> Vector3Value,
	__mul: (Vector3Value | number, Vector3Value | number) -> Vector3Value,
	__div: (Vector3Value | number, Vector3Value | number) -> Vector3Value,
	__idiv: (Vector3Value, Vector3Value | number) -> Vector3Value,
	__unm: (Vector3Value) -> Vector3Value,
	__eq: (Vector3Value, Vector3Value) -> boolean,
	__tostring: (Vector3Value) -> string,
}

export type Vector3Value = typeof(setmetatable(Vector3ValueFields, Vector3ValueMeta))

local Vector2int16ValueFields: { X: number, Y: number }
local Vector2int16ValueMeta: {
	__add: (Vector2int16Value, Vector2int16Value) -> Vector2int16Value,
	__sub: (Vector2int16Value, Vector2int16Value) -> Vector2int16Value,
	__mul: (Vector2int16Value, Vector2int16Value | number) -> Vector2int16Value,
	__div: (Vector2int16Value, Vector2int16Value | number) -> Vector2int16Value,
	__unm: (Vector2int16Value) -> Vector2int16Value,
	__eq: (Vector2int16Value, Vector2int16Value) -> boolean,
	__tostring: (Vector2int16Value) -> string,
}

export type Vector2int16Value = typeof(setmetatable(Vector2int16ValueFields, Vector2int16ValueMeta))

local Vector3int16ValueFields: { X: number, Y: number, Z: number }
local Vector3int16ValueMeta: {
	__add: (Vector3int16Value, Vector3int16Value) -> Vector3int16Value,
	__sub: (Vector3int16Value, Vector3int16Value) -> Vector3int16Value,
	__mul: (Vector3int16Value, Vector3int16Value | number) -> Vector3int16Value,
	__div: (Vector3int16Value, Vector3int16Value | number) -> Vector3int16Value,
	__unm: (Vector3int16Value) -> Vector3int16Value,
	__eq: (Vector3int16Value, Vector3int16Value) -> boolean,
	__tostring: (Vector3int16Value) -> string,
}

export type Vector3int16Value = typeof(setmetatable(Vector3int16ValueFields, Vector3int16ValueMeta))

type Methods = { [unknown]: unknown }
type Build<V> = (x: number, y: number, z: number) -> V
type Expect<V> = (value: unknown, position: number) -> V
type Combine = (number, number) -> number
type Scalars = "none" | "right" | "both"

local DEFAULT_EPSILON = 1e-5

local function sign(value: number): number
	return if value > 0 then 1 elseif value < 0 then -1 else 0
end

local function fuzzy(left: number, right: number, epsilon: number): boolean
	return math.abs(left - right) <= epsilon * math.max(1, math.abs(left), math.abs(right))
end

local function checkEpsilon(epsilon: number?): number
	local value = epsilon or DEFAULT_EPSILON
	if not (value >= 0 and value <= 0.1) then
		error("The eps value provided to FuzzyEq should be a small positive value <= 0.1", 3)
	end
	return value
end

local Vector2Kind = Names.behavior("Vector2", { direct = true })
local Vector3Kind = Names.behavior("Vector3", { direct = true })
local Vector2int16Kind = Names.behavior("Vector2int16", { quoted = true })
local Vector3int16Kind = Names.behavior("Vector3int16", { quoted = true })

local cast2 = Names.lens<<Vector2Value>>()
local cast3 = Names.lens<<Vector3Value>>()

local function make2(x: number, y: number): Vector2Value
	return Names.make(Vector2Kind, { X = f32(x), Y = f32(y) })
end

local function make3(x: number, y: number, z: number): Vector3Value
	return Names.make(Vector3Kind, { X = f32(x), Y = f32(y), Z = f32(z) })
end

local function makeInt2(x: number, y: number): Vector2int16Value
	return Names.make(Vector2int16Kind, { X = Float.int16(x), Y = Float.int16(y) })
end

local function makeInt3(x: number, y: number, z: number): Vector3int16Value
	return Names.make(Vector3int16Kind, { X = Float.int16(x), Y = Float.int16(y), Z = Float.int16(z) })
end

local function components(value: unknown): (number, number, number)
	local fields = Names.fields(value)
	local x, y, z = fields.X, fields.Y, rawget(fields, "Z")
	assert(type(x) == "number" and type(y) == "number")
	if type(z) == "number" then
		return x, y, z
	end
	return x, y, 0
end

local function expect2(value: unknown, position: number): Vector2Value
	if not Names.is(value, Vector2Kind) then
		return Names.argument(position, "Vector2", value)
	end
	return cast2(value)
end

local function expect3(value: unknown, position: number): Vector3Value
	if not Names.is(value, Vector3Kind) then
		return Names.argument(position, "Vector3", value)
	end
	return cast3(value)
end

local function lerp(a: number, b: number, alpha: number): number
	return a + f32(f32(b - a) * alpha)
end

local function sharedMethods<V>(build: Build<V>, expect: Expect<V>): Methods
	local methods: Methods = {
		Lerp = function(self: V, goal: unknown, alpha: number): V
			local bx, by, bz = components(expect(goal, 1))
			local ax, ay, az = components(self)
			local t = f32(alpha)
			return build(lerp(ax, bx, t), lerp(ay, by, t), lerp(az, bz, t))
		end,
		FuzzyEq = function(self: V, other: unknown, epsilon: number?): boolean
			local bx, by, bz = components(expect(other, 1))
			local ax, ay, az = components(self)
			local limit = checkEpsilon(epsilon)
			return fuzzy(ax, bx, limit) and fuzzy(ay, by, limit) and fuzzy(az, bz, limit)
		end,
	}
	local unary: { [string]: (number) -> number } =
		{ Abs = math.abs, Ceil = math.ceil, Floor = math.floor, Sign = sign }
	for name, map in unary do
		methods[name] = function(self: V): V
			local x, y, z = components(self)
			return build(map(x), map(y), map(z))
		end
	end
	local extrema: { [string]: Combine } = { Max = math.max, Min = math.min }
	for name, pick in extrema do
		methods[name] = function(self: V, ...: unknown): V
			local x, y, z = components(self)
			for index, other in { ... } do
				local ox: number, oy: number, oz: number = components(expect(other, index + 1))
				x, y, z = pick(x, ox), pick(y, oy), pick(z, oz)
			end
			return build(x, y, z)
		end
	end
	return methods
end

local methods2 = sharedMethods(make2, expect2)
local methods3 = sharedMethods(make3, expect3)

function methods2.Dot(self: Vector2Value, other: unknown): number
	local vector = expect2(other, 1)
	return f32(self.X * vector.X + self.Y * vector.Y)
end

function methods2.Cross(self: Vector2Value, other: unknown): number
	local vector = expect2(other, 1)
	return f32(self.X * vector.Y - self.Y * vector.X)
end

function methods2.Angle(self: Vector2Value, other: unknown, isSigned: boolean?): number
	local vector = expect2(other, 1)
	local angle = math.atan2(self.X * vector.Y - self.Y * vector.X, self.X * vector.X + self.Y * vector.Y)
	return f32(if isSigned then angle else math.abs(angle))
end

function methods3.Dot(self: Vector3Value, other: unknown): number
	local vector = expect3(other, 1)
	return f32(self.X * vector.X + self.Y * vector.Y + self.Z * vector.Z)
end

function methods3.Cross(self: Vector3Value, other: unknown): Vector3Value
	local v = expect3(other, 1)
	return make3(self.Y * v.Z - self.Z * v.Y, self.Z * v.X - self.X * v.Z, self.X * v.Y - self.Y * v.X)
end

function methods3.Angle(self: Vector3Value, other: unknown, axis: unknown?): number
	local v = expect3(other, 1)
	local cx, cy, cz = self.Y * v.Z - self.Z * v.Y, self.Z * v.X - self.X * v.Z, self.X * v.Y - self.Y * v.X
	local angle = math.atan2(math.sqrt(cx * cx + cy * cy + cz * cz), self.X * v.X + self.Y * v.Y + self.Z * v.Z)
	if axis ~= nil then
		local reference = expect3(axis, 2)
		if cx * reference.X + cy * reference.Y + cz * reference.Z < 0 then
			angle = -angle
		end
	end
	return f32(angle)
end

local function reader<V>(kind: Names.Behavior, methods: Methods, build: Build<V>)
	local axes: { [unknown]: string } = { x = "X", y = "Y" }
	if kind == Vector3Kind then
		axes.z = "Z"
	end
	return function(fields: Names.Fields, key: unknown): unknown
		local axis = axes[key]
		if axis ~= nil then
			return fields[axis]
		end
		local method = methods[key]
		if method ~= nil then
			return method
		elseif key == "Magnitude" or key == "Unit" then
			local x, y, z = components(fields)
			local magnitude = f32(math.sqrt(x * x + y * y + z * z))
			if key == "Magnitude" then
				return magnitude
			end
			local inverse = f32(1 / magnitude)
			return build(x * inverse, y * inverse, z * inverse)
		end
		return Names.invalid(key, kind.name)
	end
end

Vector2Kind.fields.__index = reader(Vector2Kind, methods2, make2)
Vector3Kind.fields.__index = reader(Vector3Kind, methods3, make3)

local function add(a: number, b: number): number
	return a + b
end
local function subtract(a: number, b: number): number
	return a - b
end
local function multiply(a: number, b: number): number
	return a * b
end
local function divide(a: number, b: number): number
	return a / b
end
local function floorDivide(a: number, b: number): number
	return math.floor(f32(a / b))
end

local function operators<V>(kind: Names.Behavior, build: Build<V>)
	local integral = kind.quoted
	local function operator(name: string, combine: Combine, scalars: Scalars, namesArgument: boolean)
		kind.meta["__" .. name] = function(left: unknown, right: unknown): V
			local leftIs, rightIs = Names.is(left, kind), Names.is(right, kind)
			if leftIs and rightIs then
				local ax, ay, az = components(left)
				local bx, by, bz = components(right)
				return build(combine(ax, bx), combine(ay, by), combine(az, bz))
			elseif leftIs and scalars ~= "none" and type(right) == "number" then
				local x, y, z = components(left)
				local scalar = if integral then right else f32(right)
				return build(combine(x, scalar), combine(y, scalar), combine(z, scalar))
			elseif rightIs and scalars == "both" and type(left) == "number" then
				local x, y, z = components(right)
				local scalar = f32(left)
				return build(combine(scalar, x), combine(scalar, y), combine(scalar, z))
			elseif leftIs and namesArgument then
				return Names.argument(2, kind.name, right)
			end
			return Names.arithmetic(name, left, right)
		end
	end
	local sides: Scalars = if integral then "right" else "both"
	operator("add", add, "none", kind ~= Vector3Kind)
	operator("sub", subtract, "none", kind ~= Vector3Kind)
	operator("mul", multiply, sides, integral)
	operator("div", divide, sides, integral)
	if not integral then
		operator("idiv", floorDivide, "right", false)
	end
	kind.meta.__unm = function(value: unknown): V
		local x, y, z = components(value)
		return build(-x, -y, -z)
	end
	kind.meta.__eq = function(left: unknown, right: unknown): boolean
		if not Names.is(left, kind) or not Names.is(right, kind) then
			return false
		end
		local ax, ay, az = components(left)
		local bx, by, bz = components(right)
		return ax == bx and ay == by and az == bz
	end
end

operators(Vector2Kind, make2)
operators(Vector3Kind, make3)
operators(Vector2int16Kind, makeInt2)
operators(Vector3int16Kind, makeInt3)

Vector2Kind.meta.__tostring = function(v: Vector2Value): string
	return Float.general(v.X, 9, true) .. ", " .. Float.general(v.Y, 9, true)
end
Vector3Kind.meta.__tostring = function(v: Vector3Value): string
	return Float.shortest(v.X) .. ", " .. Float.shortest(v.Y) .. ", " .. Float.shortest(v.Z)
end
Vector2int16Kind.meta.__tostring = function(v: Vector2int16Value): string
	return ("%d, %d"):format(v.X, v.Y)
end
Vector3int16Kind.meta.__tostring = function(v: Vector3int16Value): string
	return ("%d, %d, %d"):format(v.X, v.Y, v.Z)
end

local Vector2 = {
	new = function(x: unknown?, y: unknown?): Vector2Value
		return make2(Float.coerce(x, 1), Float.coerce(y, 2))
	end,
	zero = make2(0, 0),
	one = make2(1, 1),
	xAxis = make2(1, 0),
	yAxis = make2(0, 1),
}

local NORMALS: { [string]: { number } } = {
	Right = { 1, 0, 0 },
	Top = { 0, 1, 0 },
	Back = { 0, 0, 1 },
	Left = { -1, 0, 0 },
	Bottom = { 0, -1, 0 },
	Front = { 0, 0, -1 },
}
local AXES: { [string]: { number } } = { X = { 1, 0, 0 }, Y = { 0, 1, 0 }, Z = { 0, 0, 1 } }

local function fromItem(table_: { [string]: { number } }, item: unknown, family: string): Vector3Value
	local components = if Enum.isItem(item) and Enum.enumType(item) == family
		then table_[Enum.itemValue(item).Name]
		else nil
	if components == nil then
		return Names.argument(1, "Enum." .. family, item)
	end
	local found = components
	return make3(found[1], found[2], found[3])
end

local Vector3 = {
	new = function(x: unknown?, y: unknown?, z: unknown?): Vector3Value
		return make3(Float.coerce(x, 1), Float.coerce(y, 2), Float.coerce(z, 3))
	end,
	FromNormalId = function(normal: unknown): Vector3Value
		return fromItem(NORMALS, normal, "NormalId")
	end,
	FromAxis = function(axis: unknown): Vector3Value
		return fromItem(AXES, axis, "Axis")
	end,
	zero = make3(0, 0, 0),
	one = make3(1, 1, 1),
	xAxis = make3(1, 0, 0),
	yAxis = make3(0, 1, 0),
	zAxis = make3(0, 0, 1),
}

local Vector2int16 = {
	new = function(x: unknown?, y: unknown?): Vector2int16Value
		return makeInt2(Float.coerce(x, 1), Float.coerce(y, 2))
	end,
}

local Vector3int16 = {
	new = function(x: unknown?, y: unknown?, z: unknown?): Vector3int16Value
		return makeInt3(Float.coerce(x, 1), Float.coerce(y, 2), Float.coerce(z, 3))
	end,
}

return {
	Vector2 = Vector2,
	Vector3 = Vector3,
	Vector2int16 = Vector2int16,
	Vector3int16 = Vector3int16,
	find3 = function(value: unknown): Vector3Value?
		return if not Names.is(value, Vector3Kind) then nil else cast3(value)
	end,
	expect2 = expect2,
	expect3 = expect3,
	isVector2 = function(value: unknown): boolean
		return Names.is(value, Vector2Kind)
	end,
	isVector3 = function(value: unknown): boolean
		return Names.is(value, Vector3Kind)
	end,
}
