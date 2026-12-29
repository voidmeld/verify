--!strict

local Plan = require "../core/plan"
local GateJob = require "./gate-job"
local GateTypes = require "./gate-types"

type Producer = GateTypes.Producer
type Gate = GateTypes.Gate

export type Resolved = {
	ids: { string }?,
	pulled: { [string]: boolean },
	reasons: { [string]: string },
	byTier: { [string]: boolean },
}

local must = GateJob.must
local EMPTY: { string } = {}

local function listed(v: { string }?): { string }
	return v or EMPTY
end

local function resolve(gate: Gate, byId: { [string]: Producer }, sel: GateTypes.Selection?): Resolved
	local res: Resolved = { ids = nil, pulled = {}, reasons = {}, byTier = {} }
	if sel == nil then
		return res
	end
	local ids, tiers, tags = listed(sel.ids), listed(sel.tiers), listed(sel.tags)
	local cases, srcs, nameF = listed(sel.cases), listed(sel.sources), sel.nameContains
	must(
		nameF == nil or (type(nameF) == "string" and nameF ~= ""),
		"a gate selection name filter must be a nonempty string"
	)
	local byContent = nameF ~= nil or #srcs > 0
	must(
		#ids > 0 or #tiers > 0 or #tags > 0 or #cases > 0 or byContent,
		"a gate selection must name at least one id, tier, tag, case, name filter or source"
	)
	local present: { [string]: boolean } = {}
	for _, u in gate.plan.units do
		for _, t in u.tags do
			present[t] = true
		end
	end
	for _, id in ids do
		must(byId[id] ~= nil, ("selection names unknown producer %q"):format(id))
	end
	local wanted: { string } = {}
	for _, tier in tiers do
		must(present["tier:" .. tier] == true, ("selection names unknown tier %q"):format(tier))
		table.insert(wanted, "tier:" .. tier)
	end
	for _, t in tags do
		must(present[t] == true, ("selection names unknown tag %q"):format(t))
		table.insert(wanted, t)
	end
	local owners: { string } = {}
	if #ids == 0 and #wanted == 0 then
		for _, c in cases do
			local owned = false
			for _, p in gate.producers do
				if p.cases ~= nil and table.find(p.cases, c) ~= nil then
					owned = true
					if table.find(owners, p.id) == nil then
						table.insert(owners, p.id)
					end
				end
			end
			must(
				owned,
				("selection names case %q, which no producer declares; name the producer with ids or declare its cases"):format(
					c
				)
			)
		end
		if byContent and #owners == 0 then
			for _, p in gate.producers do
				if p.kind == "tests" then
					table.insert(owners, p.id)
				end
			end
			must(#owners > 0, "a name or source selection needs a tests producer")
		end
	end
	local picked = Plan.select(gate.plan, {
		ids = if #ids > 0 then ids elseif #owners > 0 then owners else nil,
		tags = if #wanted > 0 then wanted else nil,
	})
	must(#picked.units > 0, "the selection matches no producer")
	local chosen: { [string]: boolean }, direct: { [string]: boolean } = {}, {}
	local function include(id: string)
		if chosen[id] then
			return
		end
		chosen[id] = true
		for _, dep in byId[id].after do
			include(dep)
		end
	end
	for _, u in picked.units do
		direct[u.id] = true
		include(u.id)
	end
	local out: { string } = {}
	local tierTxt = if #tiers > 0 then table.concat(tiers, ", ") else ""
	local tagTxt = if #tags > 0 then table.concat(tags, ", ") else ""
	for _, p in gate.producers do
		if chosen[p.id] then
			table.insert(out, p.id)
			if not direct[p.id] then
				res.pulled[p.id] = true
			end
		elseif #tiers > 0 and (p.tier == nil or table.find(tiers, p.tier) == nil) then
			res.reasons[p.id] = if p.tier == nil
				then "not selected: it declares no tier and the run selected tier " .. tierTxt
				else `not selected: its tier {p.tier} is not among the selected tier {tierTxt}`
			res.byTier[p.id] = p.tier ~= nil
		elseif #ids > 0 then
			res.reasons[p.id] = "not selected: the run named other producers"
		elseif #tags > 0 then
			res.reasons[p.id] = "not selected: it carries none of the selected tag(s) " .. tagTxt
		elseif byContent and #cases == 0 then
			res.reasons[p.id] =
				"not selected: the run filtered cases by name or source, which only tests producers take"
		else
			res.reasons[p.id] = "not selected: it declares none of the selected cases"
		end
	end
	res.ids = out
	return res
end

return { listed = listed, resolve = resolve }
