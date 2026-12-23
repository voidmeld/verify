--!strict
local Vm = require "./value"

local function encode(value: Vm.Value, primitive: (unknown) -> string, typeName: (unknown) -> string): string
	local active: { [unknown]: boolean } = {}
	local function visit(cur: Vm.Value): string
		local kind = typeName(cur)
		if kind == "string" or kind == "number" or kind == "boolean" or kind == "buffer" then
			return primitive(cur)
		elseif kind ~= "table" then
			return "null"
		end
		assert(not active[cur], "tables cannot be cyclic")
		assert(type(cur) == "table", "expected JSON table")
		active[cur] = true
		local count, parts: { string }, result = rawlen(cur), {}, ""
		if count > 0 or next(cur) == nil then
			for i = 1, count do
				parts[i] = visit(rawget(cur, i))
			end
			result = "[" .. table.concat(parts, ",") .. "]"
		else
			for k, item in next, cur do
				local name = if type(k) == "string"
					then k
					elseif type(k) == "number" then string.format("%d", k)
					else error("unsupported_json_key: " .. typeName(k), 0)
				parts[#parts + 1] = primitive(name) .. ":" .. visit(item)
			end
			result = "{" .. table.concat(parts, ",") .. "}"
		end
		active[cur] = nil
		return result
	end
	return visit(value)
end

return { encode = encode }
