--!strict

local FrameLuminance = require "../codec/frame-luminance"
local PixelMetrics = require "../codec/pixel-metrics"
local Shape = require "../core/shape"

export type Size = { read width: number, read height: number }
export type Clip = { read width: number, read height: number, read frames: { buffer } }
export type Receipt = { read path: string, read commit: string? }
export type Capture = {
	read frames: { string },
	read clips: { string },
	read receipts: { Receipt },
	read counts: { read [string]: number }?,
	read present: { string }?,
}
export type Readers = {
	read frame: (path: string) -> (FrameLuminance.Plane?, string?),
	read clip: (path: string) -> (Clip?, string?),
}
export type SnapOptions = {
	read tailFrames: number?,
	read minimumStep: number?,
	read medianRatio: number?,
}
export type Snap = { frame: number, step: number }
export type Policy = {
	read commit: string,
	read views: { read [string]: Size },
	read clipBlock: number?,
	read bandShare: number?,
	read bandHalfWidth: number?,
	read bandExempt: ((path: string) -> boolean)?,
	read snap: SnapOptions?,
	read zeroCounts: { string }?,
	read requiredPresent: { string }?,
	read allowNoFrames: boolean?,
}
export type Finding = { code: string, subject: string, detail: string }
export type Result = { ok: boolean, findings: { Finding }, frames: number, clips: number, receipts: number }

local function recordedSize(size: Size, block: number?): Size
	local unit = Shape.positiveInteger(block, 16, "clip block")
	return { width = size.width // unit * unit, height = size.height // unit * unit }
end

local function viewOf(path: string, views: { read [string]: Size }): string?
	local names: { string } = {}
	for name in views do
		names[#names + 1] = name
	end
	table.sort(names, function(a: string, b: string): boolean
		return if #a ~= #b then #a > #b else a < b
	end)
	local parts = string.split((string.gsub(path, "%-", "_")), "/")
	for index = #parts, 1, -1 do
		for _, name in names do
			local plain = string.gsub(name, "%-", "_")
			local from = 1
			while true do
				local first, last = string.find(parts[index], plain, from, true)
				if first == nil or last == nil then
					break
				end
				local before, after =
					string.sub(parts[index], first - 1, first - 1), string.sub(parts[index], last + 1, last + 1)
				if (first == 1 or string.match(before, "%w") == nil) and string.match(after, "%w") == nil then
					return name
				end
				from = first + 1
			end
		end
	end
	return nil
end

local function snap(frames: { buffer }, options: SnapOptions?): Snap?
	local settings: SnapOptions = options or {}
	local tail = Shape.positiveInteger(settings.tailFrames, 12, "snap tailFrames")
	local least, ratio = settings.minimumStep or 16, settings.medianRatio or 6
	assert(least > 0 and ratio > 0, "snap limits must be positive")
	local steps: { number } = {}
	for index = 2, #frames do
		steps[index - 1] = FrameLuminance.step(frames[index - 1], frames[index])
	end
	if #steps == 0 then
		return nil
	end
	local ordered = table.clone(steps)
	table.sort(ordered)
	local limit = math.max(least, ordered[#ordered // 2 + 1] * ratio)
	for index = math.max(1, #steps - tail + 1), #steps do
		if steps[index] >= limit then
			return { frame = index + 1, step = steps[index] }
		end
	end
	return nil
end

local function gate(capture: Capture, policy: Policy, readers: Readers): Result
	Shape.requiredString(policy.commit, "prejudge commit")
	local share = policy.bandShare or 0.6
	assert(share > 0 and share <= 1, "prejudge bandShare must lie above 0 and at most 1")
	local findings: { Finding } = {}
	local function find(code: string, subject: string, detail: string)
		findings[#findings + 1] = { code = code, subject = subject, detail = detail }
	end
	local function sized(path: string, held: Size, clip: boolean)
		local name = viewOf(path, policy.views)
		if name == nil then
			find("unknown-view", path, "names none of the views of the policy")
			return
		end
		local wanted = policy.views[name]
		local recorded = if clip then recordedSize(wanted, policy.clipBlock) else wanted
		if
			not (held.width == wanted.width and held.height == wanted.height)
			and not (held.width == recorded.width and held.height == recorded.height)
		then
			find(
				"view-size",
				path,
				("is %dx%d, the view %s is %dx%d"):format(held.width, held.height, name, wanted.width, wanted.height)
			)
		end
	end
	for _, path in capture.frames do
		local plane, issue = readers.frame(path)
		if plane == nil then
			find("unreadable-frame", path, issue or "the frame could not be read")
			continue
		end
		sized(path, plane, false)
		if policy.bandExempt ~= nil and policy.bandExempt(path) then
			continue
		end
		local band = PixelMetrics.valueBand(plane, policy.bandHalfWidth)
		if band.share > share then
			find(
				"flat-frame",
				path,
				("%.1f%% of the frame sits in one value band around %d, the limit is %g%%"):format(
					band.share * 100,
					band.centre,
					share * 100
				)
			)
		end
	end
	for _, path in capture.clips do
		local clip, issue = readers.clip(path)
		if clip == nil then
			find("unreadable-clip", path, issue or "the clip could not be read")
			continue
		end
		sized(path, clip, true)
		if #clip.frames < 2 then
			find("short-clip", path, ("holds %d frame(s)"):format(#clip.frames))
			continue
		end
		local cut = snap(clip.frames, policy.snap)
		if cut ~= nil then
			find(
				"clip-snap",
				path,
				("snaps at frame %d of %d by a mean step of %.1f"):format(cut.frame, #clip.frames, cut.step)
			)
		end
	end
	if #capture.frames == 0 and policy.allowNoFrames ~= true then
		find("no-frames", "capture", "holds no frame")
	end
	local dated = 0
	for _, receipt in capture.receipts do
		if receipt.commit == nil then
			find("undated-receipt", receipt.path, "names no build commit")
			continue
		end
		dated += 1
		if receipt.commit ~= policy.commit then
			find(
				"stale-receipt",
				receipt.path,
				("was captured on %s, expected %s"):format(receipt.commit, policy.commit)
			)
		end
	end
	if #capture.receipts == 0 then
		find("no-receipt", "capture", "holds no receipt")
	end
	local counts = capture.counts or {}
	for _, name in policy.zeroCounts or {} do
		local count = counts[name]
		if count == nil then
			find("missing-count", name, "was not counted")
		elseif count ~= 0 then
			find("nonzero-count", name, ("counts %s, expected 0"):format(tostring(count)))
		end
	end
	for _, name in policy.requiredPresent or {} do
		if table.find(capture.present or {}, name) == nil then
			find("missing-present", name, "is not in the captured build")
		end
	end
	table.sort(findings, function(a: Finding, b: Finding): boolean
		if a.code ~= b.code then
			return a.code < b.code
		end
		return if a.subject ~= b.subject then a.subject < b.subject else a.detail < b.detail
	end)
	return {
		ok = #findings == 0,
		findings = findings,
		frames = #capture.frames,
		clips = #capture.clips,
		receipts = dated,
	}
end

local function explain(result: Result): string
	local lines = {
		("prejudge: %s (%d frame(s), %d clip(s), %d receipt(s), %d finding(s))"):format(
			if result.ok then "ready" else "refused",
			result.frames,
			result.clips,
			result.receipts,
			#result.findings
		),
	}
	for _, finding in result.findings do
		lines[#lines + 1] = ("  [%s] %s: %s"):format(finding.code, finding.subject, finding.detail)
	end
	return table.concat(lines, "\n")
end

return table.freeze { gate = gate, snap = snap, viewOf = viewOf, recordedSize = recordedSize, explain = explain }
