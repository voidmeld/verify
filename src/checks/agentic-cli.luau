--!strict

local Agentic = require "./agentic"

local STANDARD = "https://github.com/voidmeld/execute/blob/main/docs/AGENTIC-STANDARD.md"

return function(args: { string }, write: ((string) -> ())?): number
	local out = write or print
	local script = args[1] or "tools/check-agentic.luau"
	local policy = args[2] or "tools/agentic.policy"
	local findings, cold = Agentic { policy = policy }
	if cold then
		local skills = cold.skills
		out(
			("cold-context %d/%d bytes%s"):format(
				cold.bytes,
				cold.budget,
				if skills then (" with %s descriptions %d"):format(skills.folder, skills.bytes) else ""
			)
		)
	end
	for _, finding in findings do
		out(finding)
	end
	if #findings == 0 then
		return 0
	end
	out(
		("%d findings. Fix each as %s describes for its rule, then rerun: lute run %s %s"):format(
			#findings,
			STANDARD,
			script,
			policy
		)
	)
	return 1
end
