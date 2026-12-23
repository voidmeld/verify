--!strict
export type Call = { args: { unknown }, returnValue: unknown }
export type Spy<A... = ...unknown> = {
	fn: (A...) -> ...unknown,
	calls: { Call },
	callCount: () -> number,
	called: () -> boolean,
	lastArgs: () -> { unknown }?,
	lastReturn: () -> unknown,
	reset: () -> (),
	returnValue: (value: unknown) -> (),
	implementation: (f: (A...) -> ...unknown) -> (),
}
local function arguments<A...>(...: A...): { unknown }
	local out: { unknown } = {}
	for i = 1, select("#", ...) do
		local v: unknown = select(i, ...)
		out[i] = v
	end
	return out
end
local function on<A...>(impl: ((A...) -> ...unknown)?): Spy<A...>
	local calls: { Call }, current: (A...) -> ...unknown = {}, impl or function(...: A...) end
	return {
		calls = calls,
		callCount = function()
			return #calls
		end,
		called = function()
			return #calls > 0
		end,
		lastArgs = function()
			return if #calls > 0 then calls[#calls].args else nil
		end,
		lastReturn = function()
			return if #calls > 0 then calls[#calls].returnValue else nil
		end,
		reset = function()
			table.clear(calls)
		end,
		returnValue = function(v: unknown)
			current = function(...: A...)
				return v
			end
		end,
		implementation = function(f: (A...) -> ...unknown)
			current = f
		end,
		fn = function(...: A...): ...unknown
			local ret = { current(...) }
			calls[#calls + 1] = { args = arguments(...), returnValue = ret[1] }
			return table.unpack(ret)
		end,
	}
end
return { on = on }
