--!strict
local Types = require "./types"
local function firstRefusal(result: Types.CaseResult, steps: { string }?): (string?, string?)
	local operation: Types.StepResult? = nil
	for _, step in result.steps do
		if step.status ~= "passed" then
			if steps == nil or table.find(steps, step.name) ~= nil then
				return step.name, if operation ~= nil then operation.message else step.message
			end
			operation = operation or step
		end
	end
	if operation ~= nil then
		return operation.name, operation.message
	end
	local failure = result.failures[1]
	if failure ~= nil then
		return failure.phase, failure.message
	end
	if result.status ~= "passed" then
		return "run", result.status
	end
	return nil, nil
end

local function review(
	report: Types.Report,
	caseId: string,
	requiredActors: { string },
	steps: { string }?
): (Types.CaseResult?, { [string]: number }?, string?, string?)
	local counts: { [string]: number } = {}
	local result = report.results[1]
	if report.total ~= 1 or result == nil or result.id ~= caseId then
		return nil, nil, "case", "the report does not hold exactly the scenario case"
	end
	if result.evidence then
		for _, observation in result.evidence.observations do
			counts[observation.actor] = (counts[observation.actor] or 0) + 1
		end
	end
	if result.status == "unsupported" then
		return result, counts, "unsupported", table.concat(result.missingCapabilities, ",")
	end
	local stage, reason = firstRefusal(result, steps)
	if stage then
		return result, counts, stage, reason
	end
	for _, actor in requiredActors do
		if counts[actor] == nil then
			return result, counts, "actors", "no observation from " .. actor
		end
	end
	return result, counts, nil, nil
end

return { review = review }
