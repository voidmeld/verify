--!strict

local sha256 = require "./hash"
local fs = require "@std/fs"
local Core = require "../core"
local Evidence = require "../evidence"
local Files = require "./files"

export type SealOptions = {
	from: Core.EvidenceSubject?,
	runId: string?,
	build: Core.EvidenceBuild?,
	device: string,
	sink: Core.EvidenceSink?,
	directory: string?,
	now: (() -> number)?,
}
export type ValidateOptions = {
	from: Core.EvidenceSubject?,
	runId: string?,
	build: Evidence.ExpectedBuild?,
	requireClean: boolean?,
	required: { Evidence.Requirement },
	store: Core.EvidenceSink?,
	directory: string?,
	now: (() -> number)?,
	maxAgeSeconds: number?,
	maxSkewSeconds: number?,
	hosts: { string }?,
	capabilities: { string }?,
	attest: { [string]: Evidence.Attestation }?,
}

local DEFAULT_DIRECTORY = ".verify/evidence"

local function now(): number
	return os.time()
end

local function readFile(reference: string): (string?, string?)
	if reference == "" or Files.hasScheme(reference) then
		return nil, "reference is not a local file"
	end
	local ok, bytes = pcall(Files.readArtifact, reference)
	return if ok then bytes else nil, if ok then nil else tostring(bytes)
end

local function localDirectory(directory: string): Core.EvidenceSink
	assert(directory ~= "", "evidence store directory must not be empty")
	local root = Files.absolute(directory)
	Files.ensureDirectory(root)
	local pattern = "^" .. string.gsub(root, "%p", "%%%0") .. "/([^/]+)$"
	local function owned(reference: string): boolean
		local name = string.match(reference, pattern)
		return name ~= nil and name ~= "." and name ~= ".."
	end
	return {
		put = function(content: Core.EvidenceContent, meta: Core.EvidenceMeta): (string?, string?)
			local bytes: string
			if content.kind == "bytes" then
				bytes = content.bytes
			else
				local read, reason = readFile(content.path)
				if read == nil then
					return nil, reason
				end
				bytes = read
			end
			if #bytes ~= meta.size or sha256(bytes) ~= meta.sha256 then
				return nil, "content does not match its declared identity"
			end
			local reference = ("%s/%s%s"):format(root, meta.sha256, string.match(meta.name, "(%.[%w]+)$") or "")
			local ok, failure: unknown = pcall(function()
				if fs.exists(reference) then
					assert(fs.readFileToString(reference) == bytes, "a different artifact already holds this identity")
				else
					Files.writeArtifact(reference, bytes)
				end
			end)
			return if ok then reference else nil, if ok then nil else tostring(failure)
		end,
		get = function(reference: string): (string?, string?)
			if not owned(reference) then
				return nil, "reference is outside the store"
			end
			local ok, bytes = pcall(fs.readFileToString, reference)
			return if ok then bytes else nil, if ok then nil else tostring(bytes)
		end,
		stat = function(reference: string): (Core.EvidenceStat?, string?)
			if not owned(reference) then
				return nil, "reference is outside the store"
			end
			local ok, size = pcall(function(): number
				local metadata = fs.metadata(reference)
				assert(metadata.type == "file", "stored artifact is not a regular file")
				return metadata.size
			end)
			return if ok then { size = size } else nil, if ok then nil else tostring(size)
		end,
	}
end

local function seal(report: Core.Report, options: SealOptions): Evidence.Sealed
	return Evidence.seal(report, {
		from = options.from,
		runId = options.runId,
		build = options.build,
		device = options.device,
		now = options.now or now,
		hash = sha256,
		read = readFile,
		sink = options.sink or localDirectory(options.directory or DEFAULT_DIRECTORY),
	})
end

local function validate(report: Core.Report, options: ValidateOptions): Evidence.Result
	return Evidence.validate(report, {
		from = options.from,
		runId = options.runId,
		build = options.build,
		requireClean = options.requireClean,
		required = options.required,
		now = options.now or now,
		maxAgeSeconds = options.maxAgeSeconds,
		maxSkewSeconds = options.maxSkewSeconds,
		hosts = options.hosts,
		capabilities = options.capabilities,
		attest = options.attest,
		store = options.store or localDirectory(options.directory or DEFAULT_DIRECTORY),
		hash = sha256,
	})
end

return {
	DEFAULT_DIRECTORY = DEFAULT_DIRECTORY,
	sha256 = sha256,
	readFile = readFile,
	localDirectory = localDirectory,
	seal = seal,
	validate = validate,
}
