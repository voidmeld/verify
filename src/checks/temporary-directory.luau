--!strict

local fs = require "@std/fs"
local process = require "@lute/process"
local system = require "@std/system"

local TemporaryDirectory = {}
local sequence = 0

function TemporaryDirectory.root(): string
	return (string.gsub(string.gsub(tostring(system.tmpdir()), "\\", "/"), "/+$", ""))
end

local function removeTree(path: string): string?
	local removed, failure = pcall(function()
		fs.removeDirectory(path, { recursive = true })
	end)
	return if removed then nil else tostring(failure)
end

function TemporaryDirectory.run<T>(parent: string, prefix: string, body: (string) -> T): T
	assert(string.match(prefix, "^[%w%-]+$") ~= nil, "temporary-directory: invalid prefix")
	local base = string.gsub(string.gsub(parent, "\\", "/"), "/+$", "")
	local path: string? = nil
	for _ = 1, 32 do
		sequence += 1
		local candidate = ("%s/%s.%x%04x%06x"):format(base, prefix, process.pid(), sequence, math.random(0, 0xFFFFFF))
		if not fs.exists(candidate) and pcall(function()
			fs.createDirectory(candidate)
		end) then
			path = candidate
			break
		end
	end
	if path == nil then
		error("temporary-directory: allocation failed under " .. base, 0)
	end
	local ok, result = pcall(body, path)
	local cleanupError = removeTree(path)
	if cleanupError ~= nil and system.win32 then
		process.run { "attrib", "-R", (string.gsub(path, "/", "\\")) .. "\\*", "/S", "/D" }
		cleanupError = removeTree(path)
	end
	if type(cleanupError) == "string" then
		error("temporary-directory: cleanup failed for " .. path .. ": " .. cleanupError, 0)
	elseif not ok then
		error(result, 0)
	end
	return result
end

return TemporaryDirectory
