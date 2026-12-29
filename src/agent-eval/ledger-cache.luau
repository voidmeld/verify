--!strict

local Schema = require "./schema"

export type Evidence = { views: { [string]: boolean }, marks: { string }, problems: { string } }
export type VerifyStore = {
	read get: (key: string) -> Evidence?,
	read set: (key: string, evidence: Evidence) -> (),
}
export type VerifyCacheOptions<R> = {
	read store: VerifyStore,
	read mediaDigest: (record: R) -> string?,
}

local function copyEvidence(evidence: Evidence): Evidence
	return {
		views = table.clone(evidence.views),
		marks = table.clone(evidence.marks),
		problems = table.clone(evidence.problems),
	}
end

local function wrap<R>(
	verify: (record: R) -> Evidence,
	options: VerifyCacheOptions<R>,
	identity: (record: R) -> { string }
): (record: R) -> Evidence
	return function(record: R): Evidence
		local digest = options.mediaDigest(record)
		if type(digest) ~= "string" or digest == "" then
			return verify(record)
		end
		local parts = identity(record)
		parts[#parts + 1] = digest
		local key = Schema.canonical(parts)
		local cached = options.store.get(key)
		if cached ~= nil and #cached.problems == 0 then
			return copyEvidence(cached)
		end
		local evidence = verify(record)
		if #evidence.problems == 0 then
			options.store.set(key, copyEvidence(evidence))
		end
		return evidence
	end
end

return table.freeze { wrap = wrap }
