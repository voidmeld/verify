--!strict

local fs = require "@std/fs"
local Shape = require "../core/shape"
local Design = require "../evidence/design"
local Bounded = require "./bounded"
local Files = require "./files"

export type Options = {
	read command: { string },
	read directory: string,
	read height: number?,
	read cellWidth: number?,
	read cellHeight: number?,
	read frames: number?,
}
export type Sheet = {
	document: string,
	id: string,
	view: string?,
	mode: "still" | "strip",
	actual: string,
	target: string,
	output: string,
	times: { number },
	command: { string },
}
export type Skipped = { document: string, id: string, view: string?, reason: string }
export type Plan = {
	schema: string,
	runId: string,
	commit: string,
	directory: string,
	sheets: { Sheet },
	skipped: { Skipped },
}
export type Runner = (sheet: Sheet) -> (boolean, string?)
export type Result = { output: string, ok: boolean, detail: string? }
export type Outcome = { ok: boolean, results: { Result } }

local SCHEMA = "verify.design-comparison.v1"
local SECONDS = 120

local function plan(manifest: Design.Manifest, options: Options): Plan
	assert(manifest.schema == Design.SCHEMA, "a comparison needs a " .. Design.SCHEMA .. " manifest")
	assert(#options.command > 0, "a comparison needs an encoder command")
	local directory = Shape.requiredString(options.directory, "comparison directory")
	local height = Shape.positiveInteger(options.height, 1080, "comparison height")
	local cellWidth = Shape.positiveInteger(options.cellWidth, 320, "comparison cellWidth")
	local cellHeight = Shape.positiveInteger(options.cellHeight, 180, "comparison cellHeight")
	local count = Shape.positiveInteger(options.frames, 8, "comparison frames")
	local result: Plan = {
		schema = SCHEMA,
		runId = manifest.runId,
		commit = manifest.commit,
		directory = directory,
		sheets = {},
		skipped = {},
	}
	for index, entry in manifest.entries do
		local target, duration = entry.target, entry.actual.durationSeconds
		if target == nil then
			continue
		end
		local clip = entry.kind == "clip"
		local reason = if string.find(entry.actual.path, "%S") == nil
			then "names no captured file"
			elseif clip and duration == nil then "names no clip duration"
			else nil
		if reason ~= nil then
			table.insert(
				result.skipped,
				{ document = entry.document, id = entry.id, view = entry.view, reason = reason }
			)
			continue
		end
		local times: { number } = {}
		local chain, join = ("scale=-2:%d,setsar=1,format=rgb24"):format(height), "hstack"
		if clip and duration ~= nil then
			for frame = 1, count do
				times[frame] = (frame - 0.5) * duration / count
			end
			chain = table.concat({
				("fps=%.6f"):format(count / duration),
				("scale=%d:%d:force_original_aspect_ratio=decrease"):format(cellWidth, cellHeight),
				("pad=%d:%d:(ow-iw)/2:(oh-ih)/2"):format(cellWidth, cellHeight),
				"setsar=1",
				"format=rgb24",
				("tile=%dx1"):format(count),
			}, ",")
			join = "vstack"
		end
		local name = string.gsub(
			table.concat({ ("%03d"):format(index), entry.document, entry.id, entry.view }, "-"),
			"[^%w_%-]+",
			"-"
		)
		local output = ("%s/%s.png"):format(directory, name)
		local command = table.clone(options.command)
		for _, argument in
			{
				"-nostdin",
				"-hide_banner",
				"-loglevel",
				"error",
				"-n",
				"-i",
				entry.actual.path,
				"-i",
				target.path,
				"-filter_complex",
				("[0:v:0]%s[actual];[1:v:0]%s[target];[actual][target]%s=inputs=2[sheet]"):format(chain, chain, join),
				"-map",
				"[sheet]",
				"-frames:v",
				"1",
				output,
			}
		do
			table.insert(command, argument)
		end
		local sheet: Sheet = {
			document = entry.document,
			id = entry.id,
			view = entry.view,
			mode = if clip then "strip" else "still",
			actual = entry.actual.path,
			target = target.path,
			output = output,
			times = times,
			command = command,
		}
		table.insert(result.sheets, sheet)
	end
	return result
end

local function encode(sheet: Sheet): (boolean, string?)
	if fs.exists(sheet.output) then
		return false, "the sheet already exists"
	end
	local ran = Bounded.run(sheet.command, SECONDS)
	if not ran.ok then
		return false, if ran.timedOut then "the encoder ran out of time" else string.sub(ran.stderr, -600)
	end
	local written = fs.exists(sheet.output) and fs.metadata(sheet.output).size > 0
	return written, if written then nil else "the encoder wrote no sheet"
end

local function run(source: Plan, runner: Runner?): Outcome
	if runner == nil and #source.sheets > 0 then
		Files.ensureDirectory(source.directory)
	end
	local outcome: Outcome = { ok = #source.sheets > 0 and #source.skipped == 0, results = {} }
	for index, sheet in source.sheets do
		local ok, detail = (runner or encode)(sheet)
		outcome.results[index] = { output = sheet.output, ok = ok, detail = detail }
		outcome.ok = outcome.ok and ok
	end
	return outcome
end

return table.freeze { SCHEMA = SCHEMA, plan = plan, run = run }
