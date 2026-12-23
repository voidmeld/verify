--!strict

local path = require "@std/path"
local syntax = require "@std/syntax"

export type Severity = "error" | "warning" | "info" | "hint"
export type Finding = {
	lintname: string,
	location: syntax.Span,
	message: string,
	severity: Severity,
	sourcepath: path.Path?,
}

local function make(
	name: string,
	location: syntax.Span,
	message: string,
	severity: Severity,
	sourcepath: path.Path?
): Finding
	return { lintname = name, location = location, message = message, severity = severity, sourcepath = sourcepath }
end

return table.freeze { make = make }
