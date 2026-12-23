--!strict

local Shape = require "./shape"

export type ReviewKind = "visual" | "audio"
export type Hasher = (bytes: string) -> string
export type Build = { commit: string, tree: string, clean: boolean, digest: string }
export type Subject = { runId: string, build: Build? }
export type Provenance = {
	runId: string,
	caseId: string,
	actor: string?,
	checkpoint: string?,
	build: Build,
	host: string,
	capabilities: { string },
	device: string,
	capturedAt: number,
}
export type Identity = { sha256: string?, size: number?, provenance: Provenance? }
export type ReviewBinding = { kind: ReviewKind?, judged: { string }? }
export type Content = { kind: "bytes", bytes: string } | { kind: "path", path: string }
export type Meta = { name: string, mediaType: string?, sha256: string, size: number }
export type Stat = { size: number }
export type Sink = {
	put: (Content, Meta) -> (string?, string?),
	get: (string) -> (string?, string?),
	stat: (string) -> (Stat?, string?),
}
export type MemorySink = Sink & { blobs: { [string]: string }, available: boolean }

local ensure, required, optional = Shape.ensure, Shape.requiredString, Shape.optionalString

local function sha256(value: unknown): boolean
	return type(value) == "string" and #value == 64 and string.match(value, "^[0-9a-f]+$") ~= nil
end

local function copyBuild(value: unknown, label: string): Build
	local raw = Shape.record(value, label)
	ensure(type(raw.clean) == "boolean", label .. ".clean must be a boolean", 3)
	return {
		commit = required(raw.commit, label .. ".commit"),
		tree = required(raw.tree, label .. ".tree"),
		clean = raw.clean == true,
		digest = required(raw.digest, label .. ".digest"),
	}
end

local function copyProvenance(value: unknown, label: string): Provenance
	local raw = Shape.record(value, label)
	local actor, checkpoint = optional(raw.actor, label .. ".actor"), optional(raw.checkpoint, label .. ".checkpoint")
	ensure(checkpoint == nil or actor ~= nil, label .. ".checkpoint requires an actor", 3)
	ensure(Shape.finiteNonnegative(raw.capturedAt), label .. ".capturedAt must be a finite non-negative number", 3)
	return {
		runId = required(raw.runId, label .. ".runId"),
		caseId = required(raw.caseId, label .. ".caseId"),
		actor = actor,
		checkpoint = checkpoint,
		build = copyBuild(raw.build, label .. ".build"),
		host = required(raw.host, label .. ".host"),
		capabilities = Shape.copyStrings(raw.capabilities, label .. ".capabilities"),
		device = required(raw.device, label .. ".device"),
		capturedAt = Shape.checkedNumber(raw.capturedAt),
	}
end

local function copyIdentity(raw: { [string]: unknown }, label: string): Identity
	local digest: string?, size: number? = nil, nil
	if raw.sha256 ~= nil then
		ensure(sha256(raw.sha256), label .. ".sha256 must be a lowercase hex sha-256", 3)
		digest = Shape.checkedString(raw.sha256)
	end
	if raw.size ~= nil then
		ensure(Shape.nonnegativeInteger(raw.size), label .. ".size must be a non-negative integer", 3)
		size = Shape.checkedNumber(raw.size)
	end
	local provenance = if raw.provenance ~= nil then copyProvenance(raw.provenance, label .. ".provenance") else nil
	ensure((digest == nil) == (size == nil), label .. " must carry sha256 and size together", 3)
	ensure(provenance == nil or digest ~= nil, label .. ".provenance requires a content identity", 3)
	return { sha256 = digest, size = size, provenance = provenance }
end

local function copyReviewBinding(raw: { [string]: unknown }, label: string): ReviewBinding
	local kind: ReviewKind? = if raw.kind == "visual"
		then "visual"
		elseif raw.kind == "audio" then "audio"
		elseif raw.kind == nil then nil
		else error(label .. ".kind must be visual or audio", 3)
	local judged: { string }? = nil
	if raw.judged ~= nil then
		local items = Shape.copyStrings(raw.judged, label .. ".judged")
		for _, item in items do
			ensure(sha256(item), label .. ".judged must contain lowercase hex sha-256 values", 3)
		end
		judged = items
	end
	return { kind = kind, judged = judged }
end

local function memorySink(hash: Hasher): MemorySink
	local sink: MemorySink
	local count = 0
	local function fetch(reference: string): (string?, string?)
		if not sink.available then
			return nil, "sink unavailable"
		end
		local bytes = sink.blobs[reference]
		return bytes, if bytes == nil then "no such artifact" else nil
	end
	sink = {
		blobs = {},
		available = true,
		put = function(content: Content, meta: Meta): (string?, string?)
			if not sink.available then
				return nil, "sink unavailable"
			elseif content.kind ~= "bytes" then
				return nil, "memory sink stores bytes only"
			elseif #content.bytes ~= meta.size or hash(content.bytes) ~= meta.sha256 then
				return nil, "content does not match its declared identity"
			end
			count += 1
			local reference = ("memory:%d:%s"):format(count, meta.sha256)
			sink.blobs[reference] = content.bytes
			return reference, nil
		end,
		get = fetch,
		stat = function(reference: string): (Stat?, string?)
			local bytes, refusal = fetch(reference)
			return if bytes ~= nil then { size = #bytes } else nil, refusal
		end,
	}
	return sink
end

return {
	sha256 = sha256,
	copyBuild = copyBuild,
	copy = copyProvenance,
	identity = copyIdentity,
	reviewBinding = copyReviewBinding,
	memorySink = memorySink,
}
