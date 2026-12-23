--!strict
export type Negotiation = { satisfied: boolean, declared: { string }, required: { string }, missing: { string } }

local function collectUnique(values: { string }?, label: string, seen: { [string]: boolean }, out: { string })
	if values == nil then
		return
	end
	for _, v in values do
		if type(v) ~= "string" or v == "" then
			error(label .. " must contain only non-empty strings", 4)
		elseif not seen[v] then
			seen[v] = true
			out[#out + 1] = v
		end
	end
end
local function sortedUnique(values: { string }?, label: string): { string }
	local out: { string } = {}
	collectUnique(values, label, {}, out)
	table.sort(out)
	return out
end
local function intersects(values: { string }, wanted: { [string]: boolean }): boolean
	for _, v in values do
		if wanted[v] then
			return true
		end
	end
	return false
end
local function setOf(values: { string }?): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if values ~= nil then
		for _, v in values do
			out[v] = true
		end
	end
	return out
end
local function negotiate(declared: { string }, required: { string }?): Negotiation
	local have, want = sortedUnique(declared, "declared capabilities"), sortedUnique(required, "required capabilities")
	local avail, missing: { string } = setOf(have), {}
	for _, r in want do
		if not avail[r] then
			missing[#missing + 1] = r
		end
	end
	return { satisfied = #missing == 0, declared = have, required = want, missing = missing }
end
local function union(left: { string }, right: { string }): { string }
	local seen: { [string]: boolean }, out: { string } = {}, {}
	collectUnique(left, "capabilities", seen, out)
	collectUnique(right, "capabilities", seen, out)
	table.sort(out)
	return out
end
local function explain(n: Negotiation): string
	if n.satisfied then
		return "every declared requirement is available"
	end
	return ("missing %s; the host declared %s"):format(
		table.concat(n.missing, ", "),
		if #n.declared > 0 then table.concat(n.declared, ", ") else "none"
	)
end
return {
	intersects = intersects,
	negotiate = negotiate,
	union = union,
	explain = explain,
	sorted = sortedUnique,
	set = setOf,
}
