--!strict

local task = require "@std/task"
local Permission = require "./authorization"

local function refusal<Request>(authorize: (Request) -> Permission.Authorization, request: Request): string?
	local asked, verdict = pcall(authorize, request)
	if not asked then
		return "authorize raised: " .. tostring(verdict)
	elseif type(verdict) == "table" and verdict.ok == true then
		return nil
	end
	return if type(verdict) == "table" and verdict.reason ~= nil then verdict.reason else "request refused"
end

local function exchange<Answer>(
	request: () -> Answer,
	raised: (detail: string) -> Answer,
	deadline: number,
	now: () -> number,
	sleep: (number) -> ()
): Answer?
	local done, answer: Answer? = false, nil
	task.spawn(function()
		local sent, value: unknown = pcall(function()
			answer = request()
		end)
		if not sent then
			answer = raised("transport raised: " .. tostring(value))
		end
		done = true
	end)
	while not done and now() < deadline do
		sleep(0.005)
	end
	return if done then answer else nil
end

return { refusal = refusal, exchange = exchange }
