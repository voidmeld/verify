--!strict

local Schema = require "./schema"

export type CheckKind = "command" | "verify" | "audit"
export type ReportExpectation = { cases: { string }?, minimum: number?, exact: boolean? }
export type Check = {
	id: string,
	kind: CheckKind,
	argv: { string },
	required: boolean,
	after: { string },
	deadlineSeconds: number?,
	env: { [string]: string },
	perDevice: boolean,
	scores: boolean,
	dump: string?,
	audit: { [string]: unknown },
	report: ReportExpectation?,
}

local CHECK_KINDS: { [string]: CheckKind } = { command = "command", verify = "verify", audit = "audit" }
local S = Schema
local optStr, optNum, flag, expect = S.optionalText, S.optionalNumber, S.flag, S.expect

local function checks(value: unknown, label: string): { Check }
	local known: { [string]: Check } = {}
	return S.each(value, label, {
		"id",
		"kind",
		"argv",
		"required",
		"after",
		"deadlineSeconds",
		"env",
		"perDevice",
		"scores",
		"dump",
		"audit",
		"report",
	}, function(raw, w): Check
		local kind = S.enum(raw.kind, w .. ".kind", CHECK_KINDS, "must be command, verify or audit")
		local argv, dump = S.texts(raw.argv, w .. ".argv"), optStr(raw.dump, w .. ".dump")
		if kind == "audit" then
			expect(dump ~= nil, w .. ".dump", "is required for an audit check")
			expect(#argv == 0, w .. ".argv", "is not used by an audit check")
		else
			expect(#argv > 0, w .. ".argv", "must name a command")
		end
		if kind == "verify" then
			local mentioned = false
			for _, word in argv do
				if string.find(word, "{report}", 1, true) ~= nil then
					mentioned = true
					break
				end
			end
			expect(mentioned, w .. ".argv", "must pass {report} to a verify check")
		end
		local id = S.identifier(raw.id, w .. ".id")
		expect(known[id] == nil, label, ("repeats %q"):format(id))
		local rep: ReportExpectation? = nil
		if not S.absent(raw.report) then
			local r = S.record(raw.report, w .. ".report")
			S.only(r, w .. ".report", { "cases", "minimum", "exact" })
			local parsed: ReportExpectation = {
				cases = S.optionalTexts(r.cases, w .. ".report.cases"),
				minimum = optNum(r.minimum, w .. ".report.minimum", 0, true),
				exact = if S.absent(r.exact) then nil else flag(r.exact, w .. ".report.exact", false),
			}
			rep = parsed
		elseif kind == "verify" then
			local defaultRep: ReportExpectation = { cases = nil, minimum = 1, exact = nil }
			rep = defaultRep
		end
		local check: Check = {
			id = id,
			kind = kind,
			argv = argv,
			required = flag(raw.required, w .. ".required", true),
			after = S.texts(raw.after, w .. ".after"),
			deadlineSeconds = optNum(raw.deadlineSeconds, w .. ".deadlineSeconds", 1),
			env = S.dictionary(raw.env, w .. ".env"),
			perDevice = flag(raw.perDevice, w .. ".perDevice", false),
			scores = flag(raw.scores, w .. ".scores", false),
			dump = dump,
			audit = S.optRecord(raw.audit, w .. ".audit"),
			report = rep,
		}
		for _, depId in check.after do
			local dep = known[depId]
			expect(
				dep ~= nil,
				("%s.%s.after"):format(label, id),
				("names %q, which is not an earlier check"):format(depId)
			)
			expect(
				assert(dep).kind ~= "audit" or kind == "audit",
				("%s.%s.after"):format(label, id),
				"cannot run a command after an audit check"
			)
		end
		known[id] = check
		return check
	end)
end

return { checks = checks }
