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
export type SubjectState = { deadlineExceeded: boolean, subjectAlive: boolean, sameSubject: boolean, replaced: boolean }

local ERROR_LIMIT, SUMMARY_ERROR_LIMIT = 600, 200

local function clip(v: unknown): string
	local t = tostring(v)
	return if #t > ERROR_LIMIT then string.sub(t, 1, ERROR_LIMIT) else t
end

local function new(opts: Options): Runner
	local collect, traceback = opts.collect == true, opts.traceback or tostring
	local rows: { Row }, outcome: { [string]: Status } = {}, {}
	local firstFailure: string?, unsafeSince: string?, stoppedAt: string? = nil, nil, nil
	local function push(row: Row)
		rows[#rows + 1] = row
		outcome[row.step] = row.status
	end
	local function chooseRecovery(msg: string, name: string): (Recovery, string?)
		local rec = opts.recover
		if rec == nil then
			return "stop", nil
		end
		local ok, chosen, detail = pcall(rec, msg, name)
		if not ok then
			return "stop", "recover_failed:" .. clip(chosen)
		elseif chosen == "continued" or chosen == "replaced" or chosen == "stop" then
			return chosen, detail
		end
		return "stop", "recover_unknown:" .. tostring(chosen)
	end
	return {
		step = function(name: string, needs: { string }?, run: () -> ()): boolean
			assert(outcome[name] == nil, "step repeated: " .. name)
			if not collect then
				run()
				outcome[name] = "passed"
				return true
			elseif stoppedAt ~= nil then
				push { step = name, status = "skipped", blockedBy = "stopped:" .. stoppedAt }
				return false
			end
			if needs ~= nil then
				for _, need in needs do
					local st = outcome[need]
					if st ~= "passed" then
						push { step = name, status = "skipped", blockedBy = need .. ":" .. (st or "not_run") }
						return false
					end
				end
			end
			local ok, failure = xpcall(function(): string?
				run()
				return nil
			end, traceback)
			local unsafe = if unsafeSince ~= nil then "replaced_after:" .. unsafeSince else nil
			if ok then
				push { step = name, status = "passed", afterFailure = firstFailure, unsafe = unsafe }
				return true
			end
			local msg = clip(failure)
			local rec, detail = chooseRecovery(msg, name)
			push {
				step = name,
				status = "failed",
				error = msg,
				afterFailure = firstFailure,
				unsafe = unsafe,
				recovery = rec,
				recoveryDetail = detail,
			}
			firstFailure = firstFailure or name
			if rec == "replaced" and unsafeSince == nil then
				unsafeSince = name
			elseif rec == "stop" then
				stoppedAt = name
			end
			return false
		end,
		passed = function(name: string): boolean
			return outcome[name] == "passed"
		end,
		report = function(): Report
			local failed: { string }, skipped: { string }, passed, copied: { Row } = {}, {}, 0, {}
			for i, r in rows do
				copied[i] = table.clone(r)
				if r.status == "failed" then
					failed[#failed + 1] = r.step
				elseif r.status == "skipped" then
					skipped[#skipped + 1] = r.step
				else
					passed += 1
				end
			end
			return {
				collect = collect,
				rows = copied,
				failed = failed,
				skipped = skipped,
				passed = passed,
				stoppedAt = stoppedAt,
				unsafeSince = unsafeSince,
			}
		end,
		failureSummary = function(): string?
			if not collect then
				return nil
			end
			local parts: { string } = {}
			for _, r in rows do
				if r.status == "failed" then
					parts[#parts + 1] = ("%s: %s"):format(r.step, string.sub(r.error or "", 1, SUMMARY_ERROR_LIMIT))
				end
			end
			return if #parts == 0 then nil else ("%d failed step(s): %s"):format(#parts, table.concat(parts, " | "))
		end,
	}
end

local function recovery(s: SubjectState): Recovery
	return if s.deadlineExceeded
		then "stop"
		elseif s.subjectAlive and s.sameSubject then "continued"
		elseif s.replaced then "replaced"
		else "stop"
end

return table.freeze { new = new, recovery = recovery }
