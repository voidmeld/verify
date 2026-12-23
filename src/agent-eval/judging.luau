--!strict

local Judge = require "./judge"
local Model = require "./model"
local Paths = require "../core/path"
local Result = require "./result"
local Schema = require "./schema"
local Services = require "./services"

export type Options = {
	suite: Model.Suite,
	results: { Result.RunResult },
	transport: Judge.Transport,
	transportName: string,
	files: Services.Files,
	hash: (bytes: string) -> string,
	encode: (value: unknown) -> string,
	decode: (text: string) -> unknown,
	evidence: string,
	seed: number,
	rubric: Judge.Rubric?,
	attempts: number?,
	resume: boolean?,
	parallelism: number?,
	spawn: ((body: () -> ()) -> ())?,
	wait: ((seconds: number) -> ())?,
	log: ((line: string) -> ())?,
}

type Stored = { key: string, judgment: Judge.Judgment }
type JudgmentStatus = "judged" | "forfeit" | "skipped" | "failed"

local BRIEF_LIMIT = 8000
local STATUSES: { [string]: JudgmentStatus } =
	{ judged = "judged", forfeit = "forfeit", skipped = "skipped", failed = "failed" }
local S = Schema

local function sideImages(result: Result.RunResult, deviceId: string): Judge.Side
	local images: { Judge.Image } = {}
	for _, c in result.captures do
		if c.device == deviceId then
			table.insert(images, { label = c.label, path = c.path })
		end
	end
	table.sort(images, function(x: Judge.Image, y: Judge.Image)
		return x.label < y.label
	end)
	return { arm = result.arm, run = result.id, images = images }
end
local function comparisons(suite: Model.Suite, results: { Result.RunResult }): { Judge.Comparison }
	local byKey: { [string]: Result.RunResult }, list: { Judge.Comparison } = {}, {}
	for _, r in results do
		byKey[("%s/%s/%s/%d"):format(r.task, r.arm, r.agent, r.seed)] = r
	end
	for _, seed in suite.seeds do
		for _, task in suite.tasks do
			local brief = string.sub(task.briefText, 1, BRIEF_LIMIT)
			for _, agent in suite.agents do
				for li = 1, #suite.arms do
					local left = suite.arms[li].id
					local a = byKey[("%s/%s/%s/%d"):format(task.id, left, agent.id, seed)]
					if a == nil then
						continue
					end
					for ri = li + 1, #suite.arms do
						local right = suite.arms[ri].id
						local b = byKey[("%s/%s/%s/%d"):format(task.id, right, agent.id, seed)]
						if b == nil then
							continue
						end
						for _, d in task.devices do
							local input = if #d.input > 0 then table.concat(d.input, ", ") else "unspecified input"
							table.insert(list, {
								id = ("%s/%s/seed-%d/%s/%s~%s"):format(task.id, agent.id, seed, d.id, left, right),
								task = task.id,
								agent = agent.id,
								seed = seed,
								device = d.id,
								deviceText = ("%s, %dx%d pixels at scale %s, %s"):format(
									d.id,
									d.width,
									d.height,
									tostring(d.scale),
									input
								),
								brief = brief,
								a = sideImages(a, d.id),
								b = sideImages(b, d.id),
							})
						end
					end
				end
			end
		end
	end
	return list
end
local function decodeJudgment(value: unknown): Judge.Judgment
	local e = S.record(value, "judgment")
	local order = S.text(e.order, "judgment.order")
	local presentations = S.each(e.presentations, "judgment.presentations", nil, function(raw, w): Judge.Presentation
		local verdict: Judge.Verdict? = nil
		if not S.absent(raw.verdict) then
			local vr, choices: { [string]: Judge.Choice } = S.record(raw.verdict, w .. ".verdict"), {}
			for k, cv in S.record(vr.criteria, w .. ".verdict.criteria") do
				choices[k] = Judge.choice(cv, w .. ".verdict.criteria." .. k)
			end
			verdict = {
				criteria = choices,
				overall = Judge.choice(vr.overall, w .. ".verdict.overall"),
				confidence = S.number(vr.confidence, w .. ".verdict.confidence", 0),
				reasons = S.texts(vr.reasons, w .. ".verdict.reasons"),
			}
		end
		return {
			first = if raw.first == "b" then "b" else "a",
			attempts = S.number(raw.attempts, w .. ".attempts", 0, true),
			model = S.optionalText(raw.model, w .. ".model"),
			raw = S.textOf(raw.raw),
			verdict = verdict,
			error = S.textOf(raw.error),
		}
	end)
	return {
		id = S.text(e.id, "judgment.id"),
		task = S.text(e.task, "judgment.task"),
		agent = S.text(e.agent, "judgment.agent"),
		seed = S.number(e.seed, "judgment.seed", 0, true),
		device = S.text(e.device, "judgment.device"),
		a = S.text(e.a, "judgment.a"),
		b = S.text(e.b, "judgment.b"),
		status = S.enum(e.status, "judgment.status", STATUSES, "is not a judgment status"),
		order = if order == "b-first" then "b-first" else "a-first",
		presentations = presentations,
		scoreA = S.optionalNumber(e.scoreA, "judgment.scoreA", 0),
		criteria = S.scores(e.criteria, "judgment.criteria"),
		winner = S.optionalText(e.winner, "judgment.winner"),
		consistent = if type(e.consistent) == "boolean" then e.consistent else nil,
		detail = S.textOf(e.detail),
	}
end
local function run(options: Options): { Judge.Judgment }
	local files, rubric = options.files, options.rubric or Judge.DEFAULT_RUBRIC
	local rubricCanonical, seedText, log =
		S.canonical(rubric), tostring(options.seed), options.log or function(_line: string) end
	local directory, captureHash: { [string]: string } = Paths.join(options.evidence, "judgments"), {}
	files.makeDirectory(directory)
	for _, r in options.results do
		for _, c in r.captures do
			captureHash[c.path] = c.sha256
		end
	end
	local items, parallelism = comparisons(options.suite, options.results), options.parallelism or 1
	local judgments = Services.parallelMap(
		items,
		parallelism,
		options.spawn,
		options.wait,
		function(_, comparison: Judge.Comparison): Judge.Judgment
			local pieces: { string } = { comparison.id, options.transportName, rubricCanonical, comparison.brief }
			for _, side in { comparison.a, comparison.b } do
				for _, image in side.images do
					table.insert(pieces, image.label .. "=" .. (captureHash[image.path] or ""))
				end
			end
			table.insert(pieces, seedText)
			local key = options.hash(table.concat(pieces, "\n"))
			local path = Paths.join(directory, key .. ".json")
			if options.resume ~= false and files.exists(path) then
				local ok, stored = pcall(function(): Stored
					local raw = S.record(options.decode(files.read(path)), "stored judgment")
					return { key = S.text(raw.key, "stored judgment.key"), judgment = decodeJudgment(raw.judgment) }
				end)
				if ok and stored.key == key then
					log(("judge %s: reused (%s)"):format(comparison.id, tostring(stored.judgment.winner)))
					return stored.judgment
				end
			end
			local judgment = Judge.compare(comparison, {
				transport = options.transport,
				decode = options.decode,
				rubric = rubric,
				seed = options.seed,
				attempts = options.attempts,
				spawn = if parallelism > 1 then options.spawn else nil,
				wait = if parallelism > 1 then options.wait else nil,
			})
			files.write(path, options.encode { key = key, judgment = judgment })
			log(("judge %s: %s, winner %s"):format(comparison.id, judgment.status, tostring(judgment.winner)))
			return judgment
		end
	)
	files.write(
		Paths.join(options.evidence, "judgments.json"),
		options.encode {
			schemaVersion = 1,
			suite = options.suite.id,
			seed = options.seed,
			transport = options.transportName,
			judgments = judgments,
		}
	)
	return judgments
end
local function load(evidence: string, files: Services.Files, decode: (text: string) -> unknown): { Judge.Judgment }
	local path = Paths.join(evidence, "judgments.json")
	if not files.exists(path) then
		return {}
	end
	local raw, out: { Judge.Judgment } = S.record(decode(files.read(path)), "judgments"), {}
	for i, item in S.list(raw.judgments, "judgments.judgments") do
		out[i] = decodeJudgment(item)
	end
	return out
end

return { comparisons = comparisons, run = run, load = load }
