--!strict

local Paths = require "../core/path"
local Result = require "./result"
local Schema = require "./schema"
local Services = require "./services"

local function load(evidence: string, files: Services.Files, decode: (text: string) -> unknown): { Result.RunResult }
	local indexPath = Paths.join(evidence, "index.json")
	if not files.exists(indexPath) then
		error(("no run index at %s"):format(indexPath), 0)
	end
	local raw = Schema.record(decode(files.read(indexPath)), "index")
	return Schema.each(raw.runs, "index.runs", nil, function(entry): Result.RunResult
		return Result.decode(
			decode(files.read(Paths.join(evidence, Schema.text(entry.path, "index.runs.path") .. "/result.json")))
		)
	end)
end

return { load = load }
