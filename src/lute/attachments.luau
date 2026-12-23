--!strict

local Core = require "../core"
local Attachment = require "../core/attachment"
local sha256 = require "./hash"
local Files = require "./files"

export type Meta = { mediaType: string, sha256: string, size: number }
export type Sink = (caseId: string, name: string, text: string, meta: Meta) -> (string?, string?)
export type Options = { directory: string, sink: Sink?, limits: Attachment.Limits?, supported: boolean?, host: string? }

local function directorySink(directory: string): Sink
	local root = Files.absolute(directory) .. "/attachments"
	return function(caseId: string, name: string, text: string, meta: Meta): (string?, string?)
		local path = root .. "/" .. string.sub((string.gsub(caseId, "[^%w._-]", "_")), 1, 80) .. "/" .. name
		local ok, failure = pcall(function()
			Files.ensureDirectory(assert(string.match(path, "^(.*)/[^/]+$")))
			assert(#text == meta.size, "attachment size does not match its content")
			Files.writeArtifact(path, text)
		end)
		return if ok then path else nil, if ok then nil else tostring(failure)
	end
end

local function materialize(report: Core.Report, options: Options): (Core.Report, { string })
	local limits, sink = Attachment.resolve(options.limits), options.sink or directorySink(options.directory)
	local copy, issues: { string }, total = Core.decode(report), {}, 0
	for _, result in copy.results do
		local kept: { Core.Artifact }, names: { [string]: boolean }, count = {}, {}, 0
		for _, artifact in result.artifacts do
			local text = artifact.content
			if text == nil then
				kept[#kept + 1] = artifact
				continue
			end
			if options.supported == false then
				issues[#issues + 1] = ("%s: attachment %q is unsupported on host %s and was not delivered"):format(
					result.id,
					artifact.name,
					options.host or "unknown"
				)
				continue
			end
			local mediaType = artifact.mediaType or ""
			local problem = Attachment.check(
				artifact.name,
				mediaType,
				text,
				limits,
				{ count = count, total = total, names = names }
			)
			if problem ~= nil then
				issues[#issues + 1] = result.id .. ": " .. problem
				continue
			end
			local meta: Meta = { mediaType = mediaType, sha256 = sha256(text), size = #text }
			local ok, reference, reason = pcall(sink, result.id, artifact.name, text, meta)
			if not ok or reference == nil then
				issues[#issues + 1] = ("%s: attachment %q was not stored: %s"):format(
					result.id,
					artifact.name,
					tostring(if ok then reason else reference)
				)
				continue
			end
			names[artifact.name] = true
			count += 1
			total += #text
			kept[#kept + 1] = {
				name = artifact.name,
				reference = reference,
				mediaType = mediaType,
				sha256 = meta.sha256,
				size = meta.size,
			}
		end
		result.artifacts = kept
	end
	return copy, issues
end

return { materialize = materialize, directorySink = directorySink }
