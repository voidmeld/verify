--!strict

local Names = require "./names"

type UniversalTime = {
	Year: number,
	Month: number,
	Day: number,
	Hour: number,
	Minute: number,
	Second: number,
	Millisecond: number,
}

local fields: {
	UnixTimestamp: number,
	UnixTimestampMillis: number,
	ToUniversalTime: (DateTimeValue) -> UniversalTime,
	ToLocalTime: (DateTimeValue) -> UniversalTime,
	ToIsoDate: (DateTimeValue) -> string,
	FormatUniversalTime: (DateTimeValue, string, string) -> string,
	FormatLocalTime: (DateTimeValue, string, string) -> string,
}
local meta: {
	__eq: (DateTimeValue, DateTimeValue) -> boolean,
	__lt: (DateTimeValue, DateTimeValue) -> boolean,
	__le: (DateTimeValue, DateTimeValue) -> boolean,
	__tostring: (DateTimeValue) -> string,
}
export type DateTimeValue = typeof(setmetatable(fields, meta))
export type Constructor = {
	now: () -> DateTimeValue,
	fromUnixTimestamp: (number?) -> DateTimeValue,
	fromUnixTimestampMillis: (number?) -> DateTimeValue,
	fromUniversalTime: (number?, number?, number?, number?, number?, number?, number?) -> DateTimeValue,
	fromLocalTime: (number?, number?, number?, number?, number?, number?, number?) -> DateTimeValue,
	fromIsoDate: (string) -> DateTimeValue?,
}

local kind = Names.behavior "DateTime"
local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function daysBefore(year: number): number
	local y = year - 1
	return 365 * y + y // 4 - y // 100 + y // 400
end

local function monthDays(year: number, month: number): number
	if month == 2 and year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0) then
		return 29
	end
	return MONTH_DAYS[month]
end

local EPOCH = daysBefore(1970)
local MIN = (daysBefore(1400) - EPOCH) * 86400000
local LIMIT = (daysBefore(10000) - EPOCH) * 86400000

local function fromMillis(ms: number): DateTimeValue
	assert(ms >= MIN and ms < LIMIT, "DateTime timestamp out of range")
	return Names.make(kind, { UnixTimestamp = ms // 1000, UnixTimestampMillis = ms })
end

local function fromComponents(
	year: number,
	month: number,
	day: number,
	hour: number,
	minute: number,
	second: number,
	millisecond: number
): DateTimeValue?
	if
		year < 1400
		or year > 9999
		or month < 1
		or month > 12
		or day < 1
		or day > monthDays(year, month)
		or hour < 0
		or hour > 23
		or minute < 0
		or minute > 59
		or second < 0
		or second > 59
		or millisecond < 0
		or millisecond > 999
	then
		return nil
	end
	local days = daysBefore(year) - EPOCH + day - 1
	for i = 1, month - 1 do
		days += monthDays(year, i)
	end
	return fromMillis((((days * 24 + hour) * 60 + minute) * 60 + second) * 1000 + millisecond)
end

local function fromUniversalTime(
	year: number?,
	month: number?,
	day: number?,
	hour: number?,
	minute: number?,
	second: number?,
	millisecond: number?
): DateTimeValue
	local built = fromComponents(
		math.floor(year or 1970),
		math.floor(month or 1),
		math.floor(day or 1),
		math.floor(hour or 0),
		math.floor(minute or 0),
		math.floor(second or 0),
		math.floor(millisecond or 0)
	)
	return assert(built, "DateTime components out of range")
end

local function fromIsoDate(iso: string): DateTimeValue?
	local y, m, d, h, min, s, tail = string.match(iso, "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)Z$")
	if not y or not tail or (tail ~= "" and not string.match(tail, "^%.%d+$")) then
		return nil
	end
	local year, month, day = assert(tonumber(y)), assert(tonumber(m)), assert(tonumber(d))
	local hour, minute, second = assert(tonumber(h)), assert(tonumber(min)), assert(tonumber(s))
	local ms = if tail == "" then 0 else assert(tonumber(string.sub(tail .. "000", 2, 4)))
	return fromComponents(year, month, day, hour, minute, second, ms)
end

local function universal(self: DateTimeValue): UniversalTime
	local seconds = self.UnixTimestamp
	local days = EPOCH + seconds // 86400
	local year, limit = 1400, 10000
	while year + 1 < limit do
		local mid = (year + limit) // 2
		if daysBefore(mid) <= days then
			year = mid
		else
			limit = mid
		end
	end
	local month, day = 1, days - daysBefore(year) + 1
	while day > monthDays(year, month) do
		day -= monthDays(year, month)
		month += 1
	end
	return {
		Year = year,
		Month = month,
		Day = day,
		Hour = seconds // 3600 % 24,
		Minute = seconds // 60 % 60,
		Second = seconds % 60,
		Millisecond = self.UnixTimestampMillis % 1000,
	}
end

local function isoDate(self: DateTimeValue): string
	local t = universal(self)
	local fraction = if t.Millisecond == 0 then "" else (".%03d"):format(t.Millisecond)
	return ("%04d-%02d-%02dT%02d:%02d:%02d%sZ"):format(t.Year, t.Month, t.Day, t.Hour, t.Minute, t.Second, fraction)
end

local MONTHS =
	string.split("January February March April May June July August September October November December", " ")
local DAYS = string.split("Sunday Monday Tuesday Wednesday Thursday Friday Saturday", " ")

local function formatUniversal(self: DateTimeValue, format: string, locale: string): string
	local t = universal(self)
	local days = self.UnixTimestamp // 86400
	local weekday, ordinal = (days + 4) % 7, days + EPOCH - daysBefore(t.Year) + 1
	local day, month = DAYS[weekday + 1], MONTHS[t.Month]
	local hour, fraction = (t.Hour - 1) % 12 + 1, ("%03d"):format(t.Millisecond)
	local tokens: { [string]: string } = {
		YYYY = tostring(t.Year),
		YY = ("%02d"):format(t.Year % 100),
		M = tostring(t.Month),
		MM = ("%02d"):format(t.Month),
		MMM = month:sub(1, 3),
		MMMM = month,
		D = tostring(t.Day),
		DD = ("%02d"):format(t.Day),
		DDD = tostring(ordinal),
		DDDD = ("%03d"):format(ordinal),
		d = tostring(weekday),
		dd = day:sub(1, 2),
		ddd = day:sub(1, 3),
		dddd = day,
		H = tostring(t.Hour),
		HH = ("%02d"):format(t.Hour),
		h = tostring(hour),
		hh = ("%02d"):format(hour),
		m = tostring(t.Minute),
		mm = ("%02d"):format(t.Minute),
		s = tostring(t.Second),
		ss = ("%02d"):format(t.Second),
		S = fraction:sub(1, 1),
		SS = fraction:sub(1, 2),
		SSS = fraction,
		A = if t.Hour < 12 then "AM" else "PM",
		a = if t.Hour < 12 then "am" else "pm",
	}
	local function expand(pattern: string): string
		local result: { string }, i = {}, 1
		while i <= #pattern do
			local close = if pattern:sub(i, i) == "[" then pattern:find("]", i + 1, true) else nil
			if close then
				table.insert(result, pattern:sub(i + 1, close - 1))
				i = close + 1
			else
				for last = math.min(i + 3, #pattern), i, -1 do
					local token = pattern:sub(i, last)
					if tokens[token] or last == i then
						table.insert(result, tokens[token] or token)
						i = last + 1
						break
					end
				end
			end
		end
		return table.concat(result)
	end
	if not format:find "[Ll]" then
		return expand(format)
	end
	local british = locale:lower() == "en-gb"
	tokens.LT = expand(if british then "HH:mm" else "h:mm A")
	tokens.LTS = expand(if british then "HH:mm:ss" else "h:mm:ss A")
	tokens.L = expand(if british then "DD/MM/YYYY" else "MM/DD/YYYY")
	tokens.l = expand(if british then "D/M/YYYY" else "M/D/YYYY")
	tokens.LL = expand(if british then "D MMMM YYYY" else "MMMM D, YYYY")
	tokens.ll = expand(if british then "D MMM YYYY" else "MMM D, YYYY")
	tokens.LLL = expand "LL LT"
	tokens.lll = expand "ll LT"
	tokens.LLLL = expand "dddd, LLL"
	tokens.llll = expand "ddd, lll"
	return expand(format)
end

local methods: { [unknown]: unknown } = {
	ToUniversalTime = universal,
	ToLocalTime = universal,
	ToIsoDate = isoDate,
	FormatUniversalTime = formatUniversal,
	FormatLocalTime = formatUniversal,
}
kind.fields.__index = function(_fields: Names.Fields, key: unknown): unknown
	return methods[key] or Names.missing(kind, key)
end
kind.meta.__eq = function(a: DateTimeValue, b: DateTimeValue): boolean
	return a.UnixTimestampMillis == b.UnixTimestampMillis
end
kind.meta.__lt = function(a: DateTimeValue, b: DateTimeValue): boolean
	return a.UnixTimestampMillis < b.UnixTimestampMillis
end
kind.meta.__le = function(a: DateTimeValue, b: DateTimeValue): boolean
	return a.UnixTimestampMillis <= b.UnixTimestampMillis
end
kind.meta.__tostring = function(self: DateTimeValue): string
	return tostring(self.UnixTimestampMillis)
end

local function constructor(clock: () -> number): Constructor
	return {
		now = function(): DateTimeValue
			return fromMillis(math.floor(clock() * 1000))
		end,
		fromUnixTimestamp = function(seconds: number?): DateTimeValue
			return fromMillis(math.floor(seconds or 0) * 1000)
		end,
		fromUnixTimestampMillis = function(ms: number?): DateTimeValue
			return fromMillis(math.floor(ms or 0))
		end,
		fromUniversalTime = fromUniversalTime,
		fromLocalTime = fromUniversalTime,
		fromIsoDate = fromIsoDate,
	}
end

return { constructor = constructor }
