--!strict

local Checks = require "./checks"

export type Record = {
	read status: string,
	read ok: boolean,
	read checks: { read [number]: Checks.Row }?,
	read unreported: { read [number]: string }?,
	read unusable: { read [number]: string }?,
	read stage: string?,
	read detail: string?,
}

local function joined(list: { read [number]: string }?): string
	local copy: { string } = {}
	for i, item in list or {} do
		copy[i] = item
	end
	return table.concat(copy, "; ")
end

local function refusal(run: Record): string?
	local detail = run.detail or "no detail"
	if run.stage ~= nil then
		return ("the run stopped at %s: %s"):format(run.stage, detail)
	elseif run.status ~= "done" then
		return ("the drive ended %s: %s"):format(tostring(run.status), detail)
	end
	local unusable, unreported = joined(run.unusable), joined(run.unreported)
	local broken: { string } = {}
	for _, row in run.checks or {} do
		if not row.ok then
			broken[#broken + 1] = row.name
		end
	end
	if unusable ~= "" then
		return "the run is no evidence: " .. unusable
	elseif unreported ~= "" then
		return "nothing reported " .. unreported
	elseif run.ok ~= true and #broken == 0 then
		return "the run failed outside its checks: " .. detail
	elseif run.ok == true and #broken > 0 then
		return "the run passed although these checks failed: " .. table.concat(broken, ", ")
	end
	return nil
end

local function passed(run: Record): boolean
	return run.ok == true and refusal(run) == nil
end

return table.freeze { refusal = refusal, passed = passed }
