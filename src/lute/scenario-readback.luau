--!strict

local Checkpoints = require "../scenario/checkpoints"
local Readback = require "../scenario/readback"

export type Names = Readback.Names
export type Fields = Checkpoints.Fields

local LATE = "late|"

local function sources(names: Names, runId: string, fields: Fields, refusalSource: string?)
	local head = ('local r = game:GetService("ReplicatedStorage")\nlocal f = r:FindFirstChild(%q)\nlocal runValue = if f then f:FindFirstChild(%q) else nil\nlocal bound = runValue ~= nil and runValue:IsA("StringValue") and runValue.Value == %q\n'):format(
		names.folder,
		names.run,
		runId
	)
	local holdAttr = fields.HOLD_ATTRIBUTE or assert(Checkpoints.FIELDS.HOLD_ATTRIBUTE)
	local failAttr = fields.FAILURE_ATTRIBUTE or assert(Checkpoints.FIELDS.FAILURE_ATTRIBUTE)
	local poll = head
		.. (refusalSource or "")
		.. ('\nlocal doneValue = if bound then f:FindFirstChild(%q) else nil\nlocal holds = {}\nwhile bound and f:GetAttribute(%q .. #holds + 1) ~= nil do\n\ttable.insert(holds, f:GetAttribute(%q .. #holds + 1))\nend\nif bound and #holds == 0 then holds = { f:GetAttribute(%q) } end\nreturn game:GetService("HttpService"):JSONEncode({\n\tholds = holds,\n\tcheckpoint = if bound then f:GetAttribute(%q) else nil,\n\theld = bound and f:GetAttribute(%q) == %q,\n\tfailure = if bound then f:GetAttribute(%q) else nil,\n\tdone = doneValue ~= nil and doneValue:IsA("BoolValue") and doneValue.Value == true,\n})'):format(
			names.done,
			holdAttr,
			holdAttr,
			fields.LAST_CHECKPOINT_ATTRIBUTE,
			fields.CHECKPOINT_ATTRIBUTE,
			fields.STATE_ATTRIBUTE,
			fields.HELD_STATE,
			failAttr
		)
	local function release(checkpoint: string): string
		return head
			.. ('if not bound then error("checkpoint_run_mismatch", 0) end\nlocal heldHere = f:GetAttribute(%q) == %q and f:GetAttribute(%q) == %q\nif not heldHere and f:GetAttribute(%q) ~= %q then error("checkpoint_moved", 0) end\nlocal late = not heldHere and f:GetAttribute(%q) ~= %q\nf:SetAttribute(%q, %q)\nif late then return %q end\nreturn %q'):format(
				fields.STATE_ATTRIBUTE,
				fields.HELD_STATE,
				fields.CHECKPOINT_ATTRIBUTE,
				checkpoint,
				fields.LAST_CHECKPOINT_ATTRIBUTE,
				checkpoint,
				fields.ACK_ATTRIBUTE,
				checkpoint,
				fields.ACK_ATTRIBUTE,
				checkpoint,
				LATE .. checkpoint,
				"released|" .. checkpoint
			)
	end
	local function result(offset: number, size: number): string
		return head
			.. ('local value = if bound then f:FindFirstChild(%q) else nil\nif value == nil or not value:IsA("StringValue") then error("scenario_result_missing", 0) end\nreturn string.sub(value.Value, %d, %d)'):format(
				names.results,
				offset,
				offset + size - 1
			)
	end
	return { poll = poll, release = release, result = result }
end

return { LATE = LATE, sources = sources }
