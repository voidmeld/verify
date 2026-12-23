--!strict

local fs = require "@std/fs"
local process = require "@std/process"
local Walk = require "./walk"

export type Config = {
	forbiddenPaths: { string },
	license: string,
	licensePrefix: string?,
	licenseFragments: { string },
	requiredText: { [string]: { string } }?,
	lock: string?,
	dependencyCommand: { string }?,
	root: string?,
	skip: { string }?,
	suffixes: { string }?,
	descriptors: { string }?,
	noticeNames: { string }?,
	expectedNotices: { [string]: string }?,
	scriptExceptions: { [string]: string }?,
	forbiddenSuffixes: { string }?,
	justifiedSuffixes: { string }?,
}

local function toSet(list: { string }?): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, item in list or {} do
		set[item] = true
	end
	return set
end

local function check(config: Config): { string }
	local justifiedSuffixes: { string } = config.justifiedSuffixes or {}
	local forbiddenSuffixes: { string } = config.forbiddenSuffixes or {}
	local descriptors, noticeNames = toSet(config.descriptors), toSet(config.noticeNames)
	local suffixes: { string } = config.suffixes or { "" }
	local skip: { string } = config.skip or {}
	local findings: { string } = {}
	local function fail(cond: boolean, message: string)
		if cond then
			findings[#findings + 1] = message
		end
	end
	for _, path in config.forbiddenPaths do
		fail(fs.exists(path), path .. ": forbidden path exists")
	end
	local required = table.clone(config.requiredText or {})
	required[config.license] = config.licenseFragments
	for path, fragments in required do
		if not fs.exists(path) then
			fail(true, path .. ": required file is absent")
			continue
		end
		local text = fs.readFileToString(path)
		for _, fragment in fragments do
			fail(string.find(text, fragment, 1, true) == nil, path .. ": missing required text: " .. fragment)
		end
		fail(
			path == config.license
				and config.licensePrefix ~= nil
				and string.sub(text, 1, #config.licensePrefix) ~= config.licensePrefix,
			path .. ": invalid license prefix"
		)
	end
	if config.lock ~= nil and not fs.exists(config.lock) then
		fail(true, config.lock .. ": dependency lock is absent")
	elseif config.dependencyCommand ~= nil then
		local result = process.run(config.dependencyCommand)
		fail(not result.ok, "dependency check failed: " .. result.stdout .. result.stderr)
	end
	local function skipped(path: string): boolean
		for _, prefix in skip do
			if string.sub(path, 1, #prefix) == prefix then
				return true
			end
		end
		return false
	end
	local root = config.root
	if root ~= nil then
		local expectedNotices, scriptExceptions = config.expectedNotices, config.scriptExceptions
		local files = Walk.pathsSkipping(root, { "" }, function(rel: string, kind: string): boolean
			return kind == "dir" and skipped(rel .. "/")
		end)
		for _, path in files do
			local rel = string.sub(path, #root + 2)
			if skipped(rel) then
				continue
			end
			local base = string.match(rel, "([^/]+)$") or rel
			local include = noticeNames[base] == true
			if not include then
				for _, suffix in suffixes do
					if suffix == "" or string.sub(rel, -#suffix) == suffix then
						include = true
						break
					end
				end
			end
			if not include then
				continue
			end
			fail(descriptors[base] == true, rel .. ": ungoverned dependency descriptor")
			fail(
				noticeNames[base] == true and (expectedNotices == nil or expectedNotices[rel] == nil),
				rel .. ": unaccounted license or notice"
			)
			for _, suffix in forbiddenSuffixes do
				fail(string.sub(rel, -#suffix) == suffix, rel .. ": prohibited source language")
			end
			for _, suffix in justifiedSuffixes do
				fail(
					string.sub(rel, -#suffix) == suffix and (scriptExceptions == nil or scriptExceptions[rel] == nil),
					rel .. ": script requires justification"
				)
			end
		end
	end
	local base = (root or ".") .. "/"
	for path, why in pairs(config.expectedNotices or {}) do
		local full = base .. path
		if not fs.exists(full) then
			fail(true, path .. ": missing notice: " .. why)
		else
			fail(#fs.readFileToString(full) < 40, path .. ": notice is empty")
		end
	end
	for path, why in pairs(config.scriptExceptions or {}) do
		fail(not fs.exists(base .. path), path .. ": stale script exception")
		fail(#why < 20, path .. ": script justification is too short")
	end
	table.sort(findings)
	return findings
end

return check
