--!strict

local Bloat = require "./bloat"

return function(args: { string }, write: ((string) -> ())?): number
	local out = write or print
	local script, policy = args[1] or "tools/check-bloat.luau", args[2] or "tools/bloat.policy"
	if #args > 2 or policy:sub(1, 1) == "-" then
		out(("usage: lute run %s [policy file]"):format(script))
		return 1
	end
	local findings, report = Bloat.check { policy = policy }
	if report then
		for _, tree in report.trees do
			out(("tree %s %d/%d"):format(tree.path, tree.lines, tree.ceiling))
		end
	end
	for _, finding in findings do
		out(finding)
	end
	if #findings > 0 then
		out(("%d findings. Fix each, then rerun: lute run %s %s"):format(#findings, script, policy))
		return 1
	end
	if report then
		out(("check-bloat: ok (%d files, %d lines)"):format(report.files, report.lines))
	end
	return 0
end
