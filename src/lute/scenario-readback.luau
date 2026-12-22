--!strict
local Checkpoints = require "../scenario/checkpoints"
local Readback = require "../scenario/readback"

export type Names = Readback.Names
export type Fields = Checkpoints.Fields

local LATE = "late|"

local function lines(rows: { string }): string
	return table.concat(rows, "\n")
end
local function folderLines(names: Names, runId: string): { string }
	return {
		'local r = game:GetService("ReplicatedStorage")',
		("local f = r:FindFirstChild(%q)"):format(names.folder),
		("local runValue = if f then f:FindFirstChild(%q) else nil"):format(names.run),
		('local bound = runValue ~= nil and runValue:IsA("StringValue") and runValue.Value == %q'):format(runId),
	}
end

local function sources(names: Names, runId: string, fields: Fields, refusalSource: string?)
	local poll = folderLines(names, runId)
	table.insert(
		poll,
		lines {
			refusalSource or "",
			("local doneValue = if bound then f:FindFirstChild(%q) else nil"):format(names.done),
			"local holds = {}",
			("while bound and f:GetAttribute(%q .. #holds + 1) ~= nil do"):format(
				fields.HOLD_ATTRIBUTE or assert(Checkpoints.FIELDS.HOLD_ATTRIBUTE)
			),
			("\ttable.insert(holds, f:GetAttribute(%q .. #holds + 1))"):format(
				fields.HOLD_ATTRIBUTE or assert(Checkpoints.FIELDS.HOLD_ATTRIBUTE)
			),
			"end",
			("if bound and #holds == 0 then holds = { f:GetAttribute(%q) } end"):format(
				fields.LAST_CHECKPOINT_ATTRIBUTE
			),
			'return game:GetService("HttpService"):JSONEncode({',
			"\tholds = holds,",
			("\tcheckpoint = if bound then f:GetAttribute(%q) else nil,"):format(fields.CHECKPOINT_ATTRIBUTE),
			("\theld = bound and f:GetAttribute(%q) == %q,"):format(fields.STATE_ATTRIBUTE, fields.HELD_STATE),
			("\tfailure = if bound then f:GetAttribute(%q) else nil,"):format(
				fields.FAILURE_ATTRIBUTE or assert(Checkpoints.FIELDS.FAILURE_ATTRIBUTE)
			),
			'\tdone = doneValue ~= nil and doneValue:IsA("BoolValue") and doneValue.Value == true,',
			"})",
		}
	)

	local function release(checkpoint: string): string
		local rows = folderLines(names, runId)
		table.insert(rows, 'if not bound then error("checkpoint_run_mismatch", 0) end')
		table.insert(
			rows,
			("local heldHere = f:GetAttribute(%q) == %q and f:GetAttribute(%q) == %q"):format(
				fields.STATE_ATTRIBUTE,
				fields.HELD_STATE,
				fields.CHECKPOINT_ATTRIBUTE,
				checkpoint
			)
		)
		table.insert(
			rows,
			('if not heldHere and f:GetAttribute(%q) ~= %q then error("checkpoint_moved", 0) end'):format(
				fields.LAST_CHECKPOINT_ATTRIBUTE,
				checkpoint
			)
		)
		table.insert(
			rows,
			("local late = not heldHere and f:GetAttribute(%q) ~= %q"):format(fields.ACK_ATTRIBUTE, checkpoint)
		)
		table.insert(rows, ("f:SetAttribute(%q, %q)"):format(fields.ACK_ATTRIBUTE, checkpoint))
		table.insert(rows, ("if late then return %q end"):format(LATE .. checkpoint))
		table.insert(rows, ("return %q"):format("released|" .. checkpoint))
		return lines(rows)
	end

	local function result(offset: number, size: number): string
		local rows = folderLines(names, runId)
		table.insert(rows, ("local value = if bound then f:FindFirstChild(%q) else nil"):format(names.results))
		table.insert(
			rows,
			'if value == nil or not value:IsA("StringValue") then error("scenario_result_missing", 0) end'
		)
		table.insert(rows, ("return string.sub(value.Value, %d, %d)"):format(offset, offset + size - 1))
		return lines(rows)
	end

	return { poll = lines(poll), release = release, result = result }
end
return { LATE = LATE, sources = sources }
