--!strict
export type Ops = { read now: () -> number, read sleep: (number) -> ...unknown, read cancelled: (() -> boolean)? }
export type Spec = {
	name: string,
	deadlineSeconds: number,
	pollSeconds: number,
	probe: (number) -> (boolean, unknown, string?),
	describe: ((unknown) -> string)?,
}
type Reason = "satisfied" | "timeout" | "cancelled" | "refused" | "probe_threw"
export type Result = {
	ok: boolean,
	reason: Reason,
	name: string,
	waitedSeconds: number,
	polls: number,
	observed: unknown,
	detail: string?,
}

local function waitUntil(spec: Spec, ops: Ops): Result
	assert(spec.name ~= "" and spec.deadlineSeconds >= 0 and spec.pollSeconds > 0, "invalid wait bounds")
	local began, polls, observed: unknown = ops.now(), 0, nil
	local function finish(reason: Reason, detail: string?): Result
		return {
			ok = reason == "satisfied",
			reason = reason,
			name = spec.name,
			waitedSeconds = ops.now() - began,
			polls = polls,
			observed = observed,
			detail = detail,
		}
	end
	local function timeout(): Result
		local det = if spec.describe
			then spec.describe(observed)
			elseif observed == nil then "nothing"
			else tostring(observed)
		return finish(
			"timeout",
			("%s: timed out after %.1fs (%d polls); last observed: %s"):format(spec.name, ops.now() - began, polls, det)
		)
	end
	while true do
		if ops.cancelled and ops.cancelled() then
			return finish("cancelled", spec.name .. ": cancelled")
		end
		local rem = spec.deadlineSeconds - (ops.now() - began)
		if rem <= 0 and polls > 0 then
			return timeout()
		end
		polls += 1
		local ok, done, seen, refusal = pcall(spec.probe, math.max(rem, 0))
		if not ok then
			return finish("probe_threw", spec.name .. ": probe failed: " .. tostring(done))
		end
		observed = seen
		if refusal ~= nil then
			return finish("refused", spec.name .. ": " .. refusal)
		elseif done then
			return finish("satisfied", nil)
		end
		local left = spec.deadlineSeconds - (ops.now() - began)
		if left <= 0 then
			return timeout()
		end
		ops.sleep(math.min(spec.pollSeconds, left))
	end
end
local function awaitValue<T>(pred: () -> T?, secs: number, poll: number, ops: Ops, truthy: boolean?): T?
	local obs: T? = nil
	local res = waitUntil({
		name = "value",
		deadlineSeconds = secs,
		pollSeconds = poll,
		probe = function(): (boolean, unknown, string?)
			local v = pred()
			obs = v
			return if truthy then not not v else v ~= nil, v, nil
		end,
	}, ops)
	if res.ok then
		return obs
	elseif res.reason ~= "timeout" and res.reason ~= "cancelled" then
		error(res.detail, 2)
	end
	return nil
end
return { waitUntil = waitUntil, awaitValue = awaitValue }
