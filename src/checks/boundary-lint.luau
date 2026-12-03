--!strict

local fs = require "@std/fs"
local path = require "@std/path"
local process = require "@std/process"
local syntax = require "@std/syntax"
local Denylist = require "./denylist"
local Repository = require "./repository"

local ERROR: "error" = "error"

type Finding = { lintname: string, location: syntax.Span, message: string, sourcepath: path.Path?, severity: "error" }

return function(boundaries: { Repository.Boundary })
	local function lint(_root: syntax.CstStatBlock, file: path.Path?): { Finding }
		local findings: { Finding } = {}
		if file == nil then
			return findings
		end
		local relative = tostring(file)
		local prefix = tostring(process.cwd()) .. "/"
		if relative:sub(1, #prefix) == prefix then
			relative = relative:sub(#prefix + 1)
		end
		for _, policy in boundaries do
			local folder = policy.root .. "/"
			if relative:sub(1, #folder) ~= folder or (policy.exclude and relative:match(policy.exclude)) then
				continue
			end
			local source = fs.readFileToString(tostring(file))
			for _, diagnostic in Denylist.scan(relative, source, policy.rules) do
				local line, message = diagnostic:match ":(%d+): (.*)$"
				local row = assert(tonumber(line))
				table.insert(findings, {
					lintname = "module_boundary",
					sourcepath = file,
					location = syntax.span.create { beginLine = row, endLine = row, beginColumn = 1, endColumn = 2 },
					message = assert(message),
					severity = ERROR,
				})
			end
		end
		return findings
	end
	return table.freeze { name = "module_boundary", lint = lint }
end
