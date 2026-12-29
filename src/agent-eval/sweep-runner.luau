--!strict

local Schema = require "./schema"
local Shape = require "../core/shape"

export type Step = { read id: string, read view: string, read samples: number?, read group: string? }
export type Batch = { read id: string, read steps: { Step } }
export type Row = {
	read id: string,
	read views: { string },
	read steps: { string },
	read held: string?,
}
export type Plan = { read batches: { Batch }, read rows: { Row } }
export type SampleState = "waiting" | "captured" | "clean" | "failed" | "refused" | "blocked"
export type Sample = {
	step: string,
	sample: number,
	state: SampleState,
	detail: string,
	attempts: number,
	directory: string?,
}
export type Flight = { step: string, sample: number, since: number }
export type Issued = { run: string, rows: { string } }
export type Identity = { [string]: string }
export type Checkpoint = { identity: Identity, inflight: Flight?, samples: { Sample }, issued: { Issued } }
export type Counts = {
	planned: number,
	waiting: number,
	captured: number,
	clean: number,
	failed: number,
	refused: number,
	blocked: number,
}
export type Standing = { id: string, state: "issued" | "ready" | "waiting" | "held", detail: string, steps: { string } }
export type Group = { run: string, rows: { string }, steps: { string }, directories: { string } }
export type Capture = {
	read state: "captured" | "failed" | "stalled",
	read detail: string,
	read directory: string?,
	read retry: boolean?,
}
export type Deps = {
	read capture: (step: Step, sample: number, attempt: number) -> Capture,
	read check: (step: Step, directory: string) -> ("clean" | "refused", string),
	read save: (checkpoint: Checkpoint) -> (),
	read now: () -> number,
	read recover: ((step: Step, flight: Flight, known: { string }) -> string?)?,
	read enter: ((batch: Batch) -> string?)?,
	read leave: ((batch: Batch) -> ())?,
	read issue: ((group: Group) -> (boolean, string))?,
	read halted: (() -> string?)?,
	read log: ((line: string) -> ())?,
	read pruneGroup: ((step: Step, detail: string) -> boolean)?,
}
export type Options = { read batches: { string }?, read attempts: number?, read stalls: number? }
export type Report = { complete: boolean, halt: string?, problems: { string }, counts: Counts }

local STATES: { [string]: SampleState } = {
	waiting = "waiting",
	captured = "captured",
	clean = "clean",
	failed = "failed",
	refused = "refused",
	blocked = "blocked",
}

local function samplesOf(step: Step): number
	return step.samples or 1
end

local function key(step: string, sample: number): string
	return ("%s#%d"):format(step, sample)
end

local function validate(plan: Plan): { [string]: Step }
	local steps: { [string]: Step }, batches: { [string]: boolean }, rows: { [string]: boolean } = {}, {}, {}
	assert(#plan.batches > 0, "a sweep plan needs at least one batch")
	for _, batch in plan.batches do
		Schema.uniqueKey(batches, Schema.identifier(batch.id, "batch.id"), "plan.batches")
		assert(#batch.steps > 0, batch.id .. " has no step")
		for _, step in batch.steps do
			Schema.identifier(step.id, "step.id")
			Schema.text(step.view, step.id .. ".view")
			if step.group ~= nil then
				Schema.text(step.group, step.id .. ".group")
			end
			Schema.number(samplesOf(step), step.id .. ".samples", 1, true)
			assert(steps[step.id] == nil, step.id .. " is planned twice")
			steps[step.id] = step
		end
	end
	for _, row in plan.rows do
		Schema.uniqueKey(rows, Schema.text(row.id, "row.id"), "plan.rows")
		assert(#row.views > 0, row.id .. " requires no view")
		for _, id in row.steps do
			assert(steps[id] ~= nil, ("%s cites the unplanned step %s"):format(row.id, id))
		end
	end
	return steps
end

local function fresh(identity: Identity): Checkpoint
	assert(next(identity) ~= nil, "a sweep identity needs at least one field")
	return { identity = table.clone(identity), inflight = nil, samples = {}, issued = {} }
end

local function decode(value: unknown): Checkpoint
	local raw = Schema.record(value, "checkpoint")
	local checkpoint = fresh(Schema.dictionary(raw.identity, "checkpoint.identity"))
	if not Schema.absent(raw.inflight) then
		local flight = Schema.record(raw.inflight, "checkpoint.inflight")
		checkpoint.inflight = {
			step = Schema.text(flight.step, "checkpoint.inflight.step"),
			sample = Schema.number(flight.sample, "checkpoint.inflight.sample", 1, true),
			since = Schema.number(flight.since, "checkpoint.inflight.since"),
		}
	end
	local seen: { [string]: boolean } = {}
	checkpoint.samples = Schema.each(raw.samples, "checkpoint.samples", nil, function(item, label): Sample
		local sample: Sample = {
			step = Schema.text(item.step, label .. ".step"),
			sample = Schema.number(item.sample, label .. ".sample", 1, true),
			state = Schema.enum(item.state, label .. ".state", STATES, "is not a sample state"),
			detail = Schema.textOf(item.detail) or "",
			attempts = Schema.number(item.attempts, label .. ".attempts", 0, true),
			directory = Schema.optionalText(item.directory, label .. ".directory"),
		}
		Schema.uniqueKey(seen, key(sample.step, sample.sample), "checkpoint.samples")
		Schema.expect(
			sample.directory ~= nil or (sample.state ~= "captured" and sample.state ~= "clean"),
			label,
			"names no capture directory"
		)
		return sample
	end)
	checkpoint.issued = Schema.each(raw.issued, "checkpoint.issued", nil, function(item, label): Issued
		return { run = Schema.text(item.run, label .. ".run"), rows = Schema.texts(item.rows, label .. ".rows") }
	end)
	return checkpoint
end

local function resume(saved: Checkpoint?, identity: Identity, plan: Plan): Checkpoint
	local steps = validate(plan)
	if saved == nil then
		return fresh(identity)
	end
	assert(
		Schema.canonical(saved.identity) == Schema.canonical(identity),
		"the checkpoint belongs to another sweep identity"
	)
	local function planned(id: string, sample: number)
		local step = steps[id]
		assert(
			step ~= nil and sample <= samplesOf(step),
			"the checkpoint holds the unplanned sample " .. key(id, sample)
		)
	end
	for _, sample in saved.samples do
		planned(sample.step, sample.sample)
	end
	if saved.inflight ~= nil then
		planned(saved.inflight.step, saved.inflight.sample)
	end
	return saved
end

local function indexed(checkpoint: Checkpoint): { [string]: Sample }
	local found: { [string]: Sample } = {}
	for _, sample in checkpoint.samples do
		found[key(sample.step, sample.sample)] = sample
	end
	return found
end

local function tally(plan: Plan, checkpoint: Checkpoint): Counts
	local held, samples: { [string]: number }, planned = indexed(checkpoint), {}, 0
	for _, step in validate(plan) do
		for number = 1, samplesOf(step) do
			local sample = held[key(step.id, number)]
			local state = if sample ~= nil then sample.state else "waiting"
			samples[state] = (samples[state] or 0) + 1
			planned += 1
		end
	end
	return {
		planned = planned,
		waiting = samples.waiting or 0,
		captured = samples.captured or 0,
		clean = samples.clean or 0,
		failed = samples.failed or 0,
		refused = samples.refused or 0,
		blocked = samples.blocked or 0,
	}
end

local function standings(plan: Plan, checkpoint: Checkpoint): { Standing }
	local steps, samples = validate(plan), indexed(checkpoint)
	local issued: { [string]: string } = {}
	for _, packet in checkpoint.issued do
		for _, id in packet.rows do
			issued[id] = packet.run
		end
	end
	local out: { Standing } = {}
	for _, row in plan.rows do
		local held, waiting: string? = row.held, nil
		local seen: { [string]: boolean } = {}
		for _, id in row.steps do
			local step = steps[id]
			for number = 1, samplesOf(step) do
				local sample = samples[key(id, number)]
				local state = if sample ~= nil then sample.state else "waiting"
				if sample ~= nil and (state == "failed" or state == "refused") then
					held = held or ("%s %s: %s"):format(key(id, number), state, sample.detail)
				elseif state ~= "clean" then
					waiting = waiting or ("%s is %s"):format(key(id, number), state)
				end
			end
			seen[step.view] = true
		end
		for _, view in row.views do
			if not seen[view] then
				held = held or "no planned step captures " .. view
			end
		end
		local standing: Standing =
			{ id = row.id, state = "ready", detail = "every capture is clean", steps = row.steps }
		if issued[row.id] ~= nil then
			standing.state, standing.detail = "issued", issued[row.id]
		elseif held ~= nil then
			standing.state, standing.detail = "held", held
		elseif waiting ~= nil then
			standing.state, standing.detail = "waiting", waiting
		end
		out[#out + 1] = standing
	end
	return out
end

local function groups(plan: Plan, checkpoint: Checkpoint): { Group }
	local steps, samples = validate(plan), indexed(checkpoint)
	local found: { [string]: Group }, out: { Group } = {}, {}
	for _, standing in standings(plan, checkpoint) do
		if standing.state ~= "ready" then
			continue
		end
		local name = table.concat(standing.steps, "\n")
		local group = found[name]
		if group == nil then
			group = { run = "", rows = {}, steps = standing.steps, directories = {} }
			for _, id in standing.steps do
				for number = 1, samplesOf(steps[id]) do
					table.insert(group.directories, assert(samples[key(id, number)].directory))
				end
			end
			found[name] = group
			out[#out + 1] = group
		end
		table.insert(group.rows, standing.id)
	end
	for _, group in out do
		table.sort(group.rows)
		group.run = "sweep-"
			.. Shape.fingerprint(Schema.canonical { checkpoint.identity, group.rows, group.directories })
	end
	return out
end

local function run(plan: Plan, checkpoint: Checkpoint, deps: Deps, options: Options?): Report
	local steps = validate(plan)
	local settings: Options = options or {}
	local attempts = Shape.positiveInteger(settings.attempts, 2, "sweep attempts")
	local stallLimit = Shape.positiveInteger(settings.stalls, 2, "sweep stalls")
	local problems: { string }, tried: { [string]: boolean }, halt: string? = {}, {}, nil
	local queue: { Batch } = {}
	for _, id in settings.batches or {} do
		local known = false
		for _, batch in plan.batches do
			known = known or batch.id == id
		end
		assert(known, "the plan has no batch " .. id)
	end
	for _, batch in plan.batches do
		if settings.batches == nil or table.find(settings.batches, batch.id) ~= nil then
			queue[#queue + 1] = batch
		end
	end

	local function log(line: string)
		if deps.log ~= nil then
			deps.log(line)
		end
	end
	local function problem(detail: string)
		problems[#problems + 1] = detail
		log("problem: " .. detail)
	end
	local function stopped(): boolean
		if halt == nil and deps.halted ~= nil then
			halt = deps.halted()
		end
		return halt ~= nil
	end
	local held = indexed(checkpoint)
	local function entry(step: string, number: number): Sample
		local name = key(step, number)
		local sample = held[name]
		if sample == nil then
			local made: Sample =
				{ step = step, sample = number, state = "waiting", detail = "", attempts = 0, directory = nil }
			held[name] = made
			table.insert(checkpoint.samples, made)
			return made
		end
		return sample
	end
	local function issue()
		if deps.issue == nil then
			return
		end
		for _, group in groups(plan, checkpoint) do
			if tried[group.run] then
				continue
			end
			tried[group.run] = true
			local ok, detail = deps.issue(group)
			if ok then
				table.insert(checkpoint.issued, { run = group.run, rows = group.rows })
				deps.save(checkpoint)
				log(("issued %s for %s"):format(group.run, table.concat(group.rows, ", ")))
			else
				problem(("%s was not issued: %s"):format(table.concat(group.rows, ", "), detail))
			end
		end
	end
	local function settle(step: Step, sample: Sample)
		if sample.state == "captured" then
			sample.state, sample.detail = deps.check(step, assert(sample.directory))
			deps.save(checkpoint)
		end
		log(("%s %s: %s"):format(key(sample.step, sample.sample), sample.state, sample.detail))
		issue()
	end
	local function capture(step: Step, sample: Sample)
		for attempt = 1, attempts do
			if stopped() then
				return
			end
			sample.attempts += 1
			sample.state, sample.detail, sample.directory = "waiting", "", nil
			checkpoint.inflight = { step = step.id, sample = sample.sample, since = deps.now() }
			deps.save(checkpoint)
			local seen = deps.capture(step, sample.sample, attempt)
			sample.detail, sample.directory = seen.detail, seen.directory
			local again = attempt < attempts and (seen.state == "stalled" or seen.retry == true)
			if again then
				sample.state = "waiting"
			elseif seen.state == "stalled" then
				sample.state = "blocked"
			elseif seen.state == "captured" and seen.directory == nil then
				sample.state, sample.detail = "failed", "the capture names no directory"
			else
				sample.state = if seen.state == "captured" then "captured" else "failed"
			end
			checkpoint.inflight = nil
			deps.save(checkpoint)
			if not again then
				return
			end
		end
	end
	local function sweep(batch: Batch): string?
		local due: { { step: Step, sample: Sample } } = {}
		for _, step in batch.steps do
			for number = 1, samplesOf(step) do
				local sample = entry(step.id, number)
				if sample.state == "waiting" or sample.state == "blocked" then
					due[#due + 1] = { step = step, sample = sample }
				end
			end
		end
		if #due == 0 or stopped() then
			return nil
		end
		local occupied = if deps.enter ~= nil then deps.enter(batch) else nil
		if occupied ~= nil then
			return occupied
		end
		local ok, thrown = pcall(function()
			local stalls = 0
			for index, item in due do
				if item.sample.state ~= "waiting" and item.sample.state ~= "blocked" then
					continue
				end
				capture(item.step, item.sample)
				if halt ~= nil then
					return
				end
				settle(item.step, item.sample)
				local prune = deps.pruneGroup
				if
					item.sample.state == "failed"
					and item.step.group ~= nil
					and prune ~= nil
					and prune(item.step, item.sample.detail)
				then
					local reason = ("skipped after canary %s failed: %s"):format(item.step.id, item.sample.detail)
					local pruned = false
					for rest = index + 1, #due do
						local sibling = due[rest]
						if sibling.step.group == item.step.group and sibling.sample.state == "waiting" then
							sibling.sample.state, sibling.sample.detail = "failed", reason
							log(("%s failed: %s"):format(key(sibling.sample.step, sibling.sample.sample), reason))
							pruned = true
						end
					end
					if pruned then
						deps.save(checkpoint)
					end
				end
				stalls = if item.sample.state == "blocked" then stalls + 1 else 0
				if stalls >= stallLimit and index < #due then
					problem(
						("%s stalled %d times in a row, so %d sample(s) wait for a resume"):format(
							batch.id,
							stalls,
							#due - index
						)
					)
					return
				end
			end
		end)
		if deps.leave ~= nil then
			deps.leave(batch)
		end
		if not ok then
			error(thrown, 0)
		end
		return nil
	end

	local flight = checkpoint.inflight
	if flight ~= nil then
		local known: { string } = {}
		for _, sample in checkpoint.samples do
			if sample.directory ~= nil then
				known[#known + 1] = sample.directory
			end
		end
		local directory = if deps.recover ~= nil then deps.recover(steps[flight.step], flight, known) else nil
		if type(directory) == "string" then
			local sample = entry(flight.step, flight.sample)
			sample.state, sample.directory, sample.detail = "captured", directory, "recovered after an interruption"
		end
		checkpoint.inflight = nil
		deps.save(checkpoint)
	end
	for _, sample in table.clone(checkpoint.samples) do
		if sample.state == "captured" then
			settle(steps[sample.step], sample)
		end
	end
	local length, index = #queue, 0
	while index < #queue and not stopped() do
		index += 1
		local occupied = sweep(queue[index])
		if occupied ~= nil and index <= length then
			log(("%s waits: %s"):format(queue[index].id, occupied))
			queue[#queue + 1] = queue[index]
		elseif occupied ~= nil then
			problem(("%s did not start: %s"):format(queue[index].id, occupied))
		end
	end
	issue()
	deps.save(checkpoint)
	local counts = tally(plan, checkpoint)
	return {
		complete = halt == nil and #problems == 0 and counts.clean == counts.planned,
		halt = halt,
		problems = problems,
		counts = counts,
	}
end

return table.freeze {
	fresh = fresh,
	decode = decode,
	resume = resume,
	tally = tally,
	standings = standings,
	groups = groups,
	run = run,
}
