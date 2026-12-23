--!strict
local Shape = require "./shape"
export type Phase = "started" | "finished"
export type Event = {
	runId: string,
	sequence: number,
	actor: string,
	caseId: string,
	step: string,
	phase: Phase,
	status: string?,
}
export type Progress = {
	runId: string,
	publish: (caseId: string, actor: string, step: string, phase: Phase, status: string?) -> (),
}

local function create(runId: string, emit: (Event) -> ()): Progress
	assert(type(runId) == "string" and runId ~= "", "progress needs a run identity")
	assert(type(emit) == "function", "progress needs an emit function")
	local id: string, seq = runId, 0
	return {
		runId = id,
		publish = function(caseId: string, actor: string, step: string, phase: Phase, status: string?)
			seq += 1
			pcall(emit, {
				runId = id,
				sequence = seq,
				actor = actor,
				caseId = caseId,
				step = step,
				phase = phase,
				status = status,
			})
		end,
	}
end
local function valid(v: unknown, runId: string): Event
	assert(type(v) == "table", "progress event must be a record")
	local f = Shape.record(v, "progress event")
	assert(f.runId == runId, "progress run identity mismatch")
	assert(type(f.sequence) == "number" and f.sequence >= 1 and f.sequence % 1 == 0, "progress sequence")
	assert(type(f.actor) == "string" and type(f.caseId) == "string" and type(f.step) == "string", "progress names")
	assert(f.phase == "started" or f.phase == "finished", "progress phase")
	assert(f.status == nil or type(f.status) == "string", "progress status")
	return {
		runId = runId,
		sequence = f.sequence,
		actor = f.actor,
		caseId = f.caseId,
		step = f.step,
		phase = f.phase,
		status = if type(f.status) == "string" then f.status else nil,
	}
end
local function pending(events: { Event }): { Event }
	local open: { Event } = {}
	for _, e in events do
		if e.phase == "started" then
			open[#open + 1] = e
		else
			for i = #open, 1, -1 do
				local c = open[i]
				if c.actor == e.actor and c.caseId == e.caseId and c.step == e.step then
					table.remove(open, i)
					break
				end
			end
		end
	end
	return open
end
return { create = create, valid = valid, pending = pending }
