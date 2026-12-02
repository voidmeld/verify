--!strict

export type Recovery = "continued" | "replaced" | "stop"
export type Status = "passed" | "failed" | "skipped"

export type Row = {
	step: string,
	status: Status,
	error: string?,
	blockedBy: string?,
	recovery: Recovery?,
	recoveryDetail: string?,
	afterFailure: string?,
	unsafe: string?,
}

export type Options = {
	collect: boolean,
	recover: ((failure: string, step: string) -> (string, string?))?,
	traceback: ((message: unknown) -> string)?,
}

export type Report = {
	collect: boolean,
	rows: { Row },
	failed: { string },
	skipped: { string },
	passed: number,
	stoppedAt: string?,
	unsafeSince: string?,
}

export type Runner = {
	step: (name: string, needs: { string }?, run: () -> ()) -> boolean,
	passed: (name: string) -> boolean,
	report: () -> Report,
	failureSummary: () -> string?,
}

export type SubjectState = {
	deadlineExceeded: boolean,
	subjectAlive: boolean,
	sameSubject: boolean,
	replaced: boolean,
}

local ERROR_LIMIT = 600
local SUMMARY_ERROR_LIMIT = 200

local function clip(value: unknown): string
	local text = tostring(value)
	if #text > ERROR_LIMIT then
		return string.sub(text, 1, ERROR_LIMIT)
	end
	return text
end

local function plainTraceback(message: unknown): string
	return tostring(message)
end

local function new(options: Options): Runner
	local collect = options.collect == true
	local traceback = options.traceback or plainTraceback
	local rows: { Row } = {}
	local outcome: { [string]: Status } = {}
	local firstFailure: string? = nil
	local unsafeSince: string? = nil
	local stoppedAt: string? = nil

	local function push(row: Row)
		table.insert(rows, row)
		outcome[row.step] = row.status
	end

	local function unsafe(): string?
		return if unsafeSince ~= nil then "replaced_after:" .. unsafeSince else nil
	end

	local function chooseRecovery(message: string, name: string): (Recovery, string?)
		local recover = options.recover
		if recover == nil then
			return "stop", nil
		end
		local ok, chosen, detail = pcall(recover, message, name)
		if not ok then
			return "stop", "recover_failed:" .. clip(chosen)
		end
		if chosen == "continued" or chosen == "replaced" or chosen == "stop" then
			return chosen, detail
		end
		return "stop", "recover_unknown:" .. tostring(chosen)
	end

	local function step(name: string, needs: { string }?, run: () -> ()): boolean
		assert(outcome[name] == nil, "step repeated: " .. name)
		if not collect then
			run()
			outcome[name] = "passed"
			return true
		end
		if stoppedAt ~= nil then
			push { step = name, status = "skipped", blockedBy = "stopped:" .. stoppedAt }
			return false
		end
		for _, need in needs or {} do
			local state = outcome[need]
			if state ~= "passed" then
				push { step = name, status = "skipped", blockedBy = need .. ":" .. (state or "not_run") }
				return false
			end
		end
		local ok, failure = xpcall(function(): string?
			run()
			return nil
		end, traceback)
		if ok then
			push { step = name, status = "passed", afterFailure = firstFailure, unsafe = unsafe() }
			return true
		end
		local message = clip(failure)
		local row: Row = {
			step = name,
			status = "failed",
			error = message,
			afterFailure = firstFailure,
			unsafe = unsafe(),
		}
		if firstFailure == nil then
			firstFailure = name
		end
		local recovery, detail = chooseRecovery(message, name)
		row.recovery = recovery
		row.recoveryDetail = detail
		push(row)
		if recovery == "replaced" and unsafeSince == nil then
			unsafeSince = name
		elseif recovery == "stop" then
			stoppedAt = name
		end
		return false
	end

	local function passed(name: string): boolean
		return outcome[name] == "passed"
	end

	local function report(): Report
		local failed: { string }, skipped: { string }, passedCount = {}, {}, 0
		for _, row in rows do
			if row.status == "failed" then
				table.insert(failed, row.step)
			elseif row.status == "skipped" then
				table.insert(skipped, row.step)
			else
				passedCount += 1
			end
		end
		local copied: { Row } = {}
		for index, row in rows do
			copied[index] = table.clone(row)
		end
		return {
			collect = collect,
			rows = copied,
			failed = failed,
			skipped = skipped,
			passed = passedCount,
			stoppedAt = stoppedAt,
			unsafeSince = unsafeSince,
		}
	end

	local function failureSummary(): string?
		if not collect then
			return nil
		end
		local parts: { string } = {}
		for _, row in rows do
			if row.status == "failed" then
				table.insert(parts, ("%s: %s"):format(row.step, string.sub(row.error or "", 1, SUMMARY_ERROR_LIMIT)))
			end
		end
		if #parts == 0 then
			return nil
		end
		return ("%d failed step(s): %s"):format(#parts, table.concat(parts, " | "))
	end

	return {
		step = step,
		passed = passed,
		report = report,
		failureSummary = failureSummary,
	}
end

local function recovery(state: SubjectState): Recovery
	if state.deadlineExceeded then
		return "stop"
	end
	if state.subjectAlive and state.sameSubject then
		return "continued"
	end
	if state.replaced then
		return "replaced"
	end
	return "stop"
end

return table.freeze {
	new = new,
	recovery = recovery,
}
