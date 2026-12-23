--!strict
type CallableExpectation = { read actual: () -> ...unknown }
type Value = { read actual: unknown }

local function view(v: unknown): { [unknown]: unknown }
	assert(type(v) == "table")
	return setmetatable({}, { __index = v })
end
local function render(v: unknown, depth: number, seen: { [unknown]: boolean }): string
	if type(v) == "string" then
		return string.format("%q", v)
	elseif type(v) ~= "table" then
		return tostring(v)
	elseif seen[v] then
		return "<cycle>"
	elseif depth == 0 then
		return "<table>"
	end
	seen[v] = true
	local vals, keys: { unknown } = view(v), {}
	for k in v do
		keys[#keys + 1] = k
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local pieces: { string } = {}
	for i, k in keys do
		pieces[i] = ("[%s] = %s"):format(render(k, depth - 1, seen), render(vals[k], depth - 1, seen))
	end
	seen[v] = nil
	return "{ " .. table.concat(pieces, ", ") .. " }"
end
local function describe(v: unknown): string
	return render(v, 4, {})
end
local function deepEqual(l: unknown, r: unknown, visited: { [unknown]: { [unknown]: boolean } }?): boolean
	if l == r then
		return true
	elseif type(l) ~= "table" or type(r) ~= "table" then
		return false
	end
	local seen: { [unknown]: { [unknown]: boolean } } = visited or {}
	local m = seen[l]
	if m == nil then
		m = {}
		seen[l] = m
	elseif m[r] then
		return true
	end
	m[r] = true
	local lt, rt = view(l), view(r)
	for k, v in l do
		if not deepEqual(v, rt[k], seen) then
			return false
		end
	end
	for k in r do
		if lt[k] == nil and rt[k] ~= nil then
			return false
		end
	end
	return true
end
local function fail(neg: boolean, verb: string, actual: unknown, expected: unknown?, detail: string?): never
	local msg = (if neg then "expected NOT " else "expected ") .. verb
	if expected ~= nil then
		msg ..= " " .. describe(expected)
	end
	msg ..= "\n     actual: " .. describe(actual) .. (if detail ~= nil then "\n     " .. detail else "")
	return error(msg, 0)
end
local f32 = buffer.create(4)
local function float32(v: number): number
	buffer.writef32(f32, 0, v)
	return buffer.readf32(f32, 0)
end
local function numVal(actual: unknown): number
	if type(actual) ~= "number" then
		return error("numeric expectation received " .. describe(actual), 3)
	end
	return actual
end
local function contain(actual: unknown, expected: unknown, exact: boolean): (boolean, string, unknown)
	if type(actual) == "string" then
		local needle = if type(expected) == "string" then expected else tostring(expected)
		return string.find(actual, needle, 1, true) ~= nil, "to contain substring", needle
	end
	assert(type(actual) == "table", "containment expectation requires a string or table")
	local verb = if exact then "to contain the identical member" else "to contain a deeply equal member"
	for _, item in actual do
		if if exact then item == expected else deepEqual(item, expected, nil) then
			return true, verb, expected
		end
	end
	return false, verb, expected
end

local methods = setmetatable({}, {
	__index = function(_: unknown, k: unknown)
		if k == "actual" then
			return nil
		end
		return error(("unknown matcher %q"):format(tostring(k)), 2)
	end,
})
local positiveMeta, negativeMeta = { __index = methods }, { __index = methods }

local function check(self: Value, cond: boolean, verb: string, expected: unknown?, detail: string?)
	local neg = getmetatable(self) == negativeMeta
	if cond == neg then
		fail(neg, verb, self.actual, expected, detail)
	end
end
local function checkThrow(self: CallableExpectation, expected: string?, plain: boolean, verb: string)
	if type(self.actual) ~= "function" then
		error("throw expectation requires a function", 3)
	end
	local ok, thrown: unknown = pcall(self.actual)
	local matched = not ok and (expected == nil or string.find(tostring(thrown), expected, 1, plain) ~= nil)
	local neg = getmetatable(self) == negativeMeta
	if matched == neg then
		fail(neg, verb, self.actual, expected, if ok then "caught: (no error)" else "caught: " .. tostring(thrown))
	end
end

function methods.toBe(self: Value, e: unknown)
	check(self, self.actual == e, "to be", e)
end
function methods.toEqual(self: Value, e: unknown)
	check(self, deepEqual(self.actual, e, nil), "to deeply equal", e)
end
function methods.toBeNil(self: Value)
	check(self, self.actual == nil, "to be nil")
end
function methods.toBeOk(self: Value)
	check(self, self.actual ~= nil, "to be non-nil")
end
function methods.toBeTruthy(self: Value)
	check(self, not not self.actual, "to be truthy")
end
function methods.toBeFalsy(self: Value)
	check(self, not self.actual, "to be falsy")
end
function methods.toBeCloseTo(self: Value, e: number, tol: number?)
	check(self, math.abs(numVal(self.actual) - e) <= (tol or 1e-9), "to be close to", e)
end
function methods.toBeNear(self: Value, e: number, tol: number)
	if type(e) ~= "number" or type(tol) ~= "number" then
		error("toBeNear requires an expected number and a tolerance", 2)
	end
	local obs = if type(self.actual) == "number" then self.actual else nil
	local neg = getmetatable(self) == negativeMeta
	if (obs ~= nil and math.abs(obs - e) < tol) == neg then
		local det = if obs ~= nil
			then ("%.17g is off %.17g by %.17g (tolerance %g)"):format(obs, e, math.abs(obs - e), tol)
			else "not a number, so no distance exists"
		fail(neg, "to be near", self.actual, e, det)
	end
end
function methods.toBeFloat32(self: Value, authored: number)
	if type(authored) ~= "number" then
		error("toBeFloat32 requires the authored number to compare against", 2)
	end
	local stored, rounded = float32(authored), if type(self.actual) == "number" then float32(self.actual) else nil
	local neg = getmetatable(self) == negativeMeta
	if (rounded == stored) == neg then
		fail(
			neg,
			"to be equal at float32 precision",
			self.actual,
			authored,
			("stored: %s vs %.17g"):format(if rounded ~= nil then ("%.17g"):format(rounded) else "not a number", stored)
		)
	end
end
function methods.toBeTrueWith(self: Value, detail: string)
	check(self, self.actual == true, "to be true: " .. detail)
end
function methods.toBeLessThan(self: Value, e: number)
	check(self, numVal(self.actual) < e, "to be less than", e)
end
function methods.toBeGreaterThan(self: Value, e: number)
	check(self, numVal(self.actual) > e, "to be greater than", e)
end
function methods.toBeLessThanOrEqual(self: Value, e: number)
	check(self, numVal(self.actual) <= e, "to be at most", e)
end
function methods.toBeGreaterThanOrEqual(self: Value, e: number)
	check(self, numVal(self.actual) >= e, "to be at least", e)
end
function methods.toContain(self: Value, e: unknown)
	check(self, contain(self.actual, e, false))
end
function methods.toContainExactly(self: Value, e: unknown)
	check(self, contain(self.actual, e, true))
end
function methods.toHaveLength(self: Value, e: number)
	if type(self.actual) == "string" or type(self.actual) == "table" then
		check(self, #self.actual == e, "to have length", e)
	else
		error("length expectation requires a string or table", 2)
	end
end
function methods.toThrow(self: CallableExpectation, contains: string?)
	checkThrow(self, contains, true, "to throw")
end
function methods.toThrowMatching(self: CallableExpectation, pattern: string)
	if type(pattern) ~= "string" or pattern == "" then
		error("toThrowMatching requires a non-empty pattern", 2)
	end
	checkThrow(self, pattern, false, "to throw matching")
end

export type Expectation<T = unknown> = setmetatable<
	{ read actual: T, read never: Expectation<T> },
	typeof(positiveMeta)
>

local function expect<T>(actual: T?): Expectation<T>
	local exp: Expectation<T>
	local pair = { actual = actual, never = exp }
	exp = setmetatable(pair, positiveMeta)
	pair.never = setmetatable({ actual = actual, never = exp }, negativeMeta)
	return exp
end

return {
	expect = expect,
	describe = describe,
	float32 = float32,
	deepEqual = function(l: unknown, r: unknown): boolean
		return deepEqual(l, r, nil)
	end,
}
