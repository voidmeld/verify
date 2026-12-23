--!strict

local fs = require "@std/fs"
local path = require "@std/path"
local process = require "@std/process"
local syntax = require "@std/syntax"
local Denylist = require "./denylist"
local LintFinding = require "./lint-finding"
local Repository = require "./repository"

return function(boundaries: { Repository.Boundary })
	local function lint(_root: syntax.CstStatBlock, file: path.Path?): { LintFinding.Finding }
		local findings: { LintFinding.Finding } = {}
		if file == nil then
			return findings
		end
		local relative, prefix = tostring(file), tostring(process.cwd()) .. "/"
		if relative:sub(1, #prefix) == prefix then
			relative = relative:sub(#prefix + 1)
		end
		local source: string? = nil
		for _, policy in boundaries do
			local folder = policy.root .. "/"
			if relative:sub(1, #folder) ~= folder or (policy.exclude and relative:match(policy.exclude)) then
				continue
			end
			source = source or fs.readFileToString(tostring(file))
			for _, diagnostic in Denylist.scan(relative, assert(source), policy.rules) do
				local line, message = diagnostic:match ":(%d+): (.*)$"
				local row = assert(tonumber(line))
				findings[#findings + 1] = LintFinding.make(
					"module_boundary",
					syntax.span.create { beginLine = row, endLine = row, beginColumn = 1, endColumn = 2 },
					assert(message),
					"error",
					file
				)
			end
		end
		return findings
	end
	return table.freeze { name = "module_boundary", lint = lint }
end
