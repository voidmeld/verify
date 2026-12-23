--!strict

local task = require "@std/task"

export type Reply = { ok: boolean, text: string?, detail: string? }
export type Execute = (datamodel: string, source: string) -> Reply
export type Options = { execute: Execute, context: string, text: string, deadlineSeconds: number? }
export type Outcome = { ok: boolean, text: string?, detail: string? }

local PREFIX = "VerifyBridge"
local SEGMENT_BYTES = 100000
local MARK = "verify-bridge:"
local counter = 0

local function scriptSource(module: string): string
	return ("local MODULE = function() return require(%s) end\nlocal PREFIX, SIZE = %q, %d\n"):format(
		module,
		PREFIX,
		SEGMENT_BYTES
	) .. [==[
local RS = game:GetService('ReplicatedStorage')
local F = Instance.new('Folder')
F.Name = PREFIX .. (if game:GetService('RunService'):IsServer() then 'Server' else 'Client')
local handler = nil
local function handle(id, text)
	local ok, result = pcall(function() handler = handler or MODULE() return handler.call(text) end)
	local out, R, count = tostring(result), Instance.new('Folder'), 0
	R.Name = id
	for i = 1, math.max(#out, 1), SIZE do
		count += 1
		local v = Instance.new('StringValue')
		v.Name, v.Value, v.Parent = 'p' .. count, string.sub(out, i, i + SIZE - 1), R
	end
	R:SetAttribute('ok', ok)
	R:SetAttribute('count', count)
	R.Parent = F
	R:SetAttribute('state', 'done')
end
F:GetAttributeChangedSignal('request'):Connect(function()
	local raw = F:GetAttribute('request')
	if type(raw) ~= 'string' then return end
	local id, text = string.match(raw, '^(%w+)\n(.*)$')
	if id ~= nil and F:FindFirstChild(id) == nil then task.spawn(handle, id, text) end
end)
F:GetAttributeChangedSignal('ack'):Connect(function()
	local id = F:GetAttribute('ack')
	local R = if type(id) == 'string' then F:FindFirstChild(id) else nil
	if R ~= nil then R:Destroy() end
end)
F.Parent = RS
]==]
end

local function marked(reply: Reply, what: string): (string?, string?)
	if not reply.ok then
		return nil, ("the bridge %s call failed: %s"):format(what, tostring(reply.detail))
	end
	local text = reply.text or ""
	local start = string.find(text, MARK, 1, true)
	if start == nil then
		return nil, ("the bridge %s call returned no bridge reply: %s"):format(what, string.sub(text, 1, 300))
	end
	return string.sub(text, start + #MARK), nil
end

local function call(options: Options): Outcome
	counter += 1
	local id = ("r%d%d"):format(counter, math.random(100000, 999999))
	local deadline = os.clock() + (options.deadlineSeconds or 120)
	local prefix = ("local F = game:GetService('ReplicatedStorage'):WaitForChild(%q, 10)\nif F == nil then return '%smissing' end\n"):format(
		PREFIX .. options.context,
		MARK
	)
	local function run(source: string, what: string): (string?, string?)
		return marked(options.execute(options.context, prefix .. source), what)
	end
	local wait = math.max(0, math.min(5, deadline - os.clock()))
	local sent, problem = run(
		("F:SetAttribute('request', %q)\nlocal ID, started = %q, os.clock()\nlocal R = F:FindFirstChild(ID)\nwhile (R == nil or R:GetAttribute('state') ~= 'done') and os.clock() - started < %s do task.wait() R = F:FindFirstChild(ID) end\nif R == nil or R:GetAttribute('state') ~= 'done' then return '%ssent' end\nlocal head = '%s' .. (if R:GetAttribute('ok') then 'ok ' else 'error ') .. tostring(R:GetAttribute('count'))\nif R:GetAttribute('count') ~= 1 then return head end\nlocal text = R:FindFirstChild('p1').Value\nF:SetAttribute('ack', ID)\nreturn head .. '\\n' .. text"):format(
			id .. "\n" .. options.text,
			id,
			tostring(wait),
			MARK,
			MARK
		),
		"request"
	)
	if sent == nil or sent == "missing" then
		return { ok = false, detail = problem or "the place has no " .. PREFIX .. options.context .. " bridge" }
	end
	local inlineStatus, inlineText = string.match(sent, "^(%a+) 1\n(.*)$")
	if inlineStatus ~= nil and inlineText ~= nil then
		return if inlineStatus ~= "ok"
			then { ok = false, text = inlineText, detail = "the bridge module raised: " .. inlineText }
			else { ok = true, text = inlineText }
	end
	local state: string? = if sent ~= "sent" then sent else nil
	local pollSrc = ("local R = F:FindFirstChild(%q)\nif R == nil or R:GetAttribute('state') ~= 'done' then return '%swaiting' end\nreturn '%s' .. (if R:GetAttribute('ok') then 'ok ' else 'error ') .. tostring(R:GetAttribute('count'))"):format(
		id,
		MARK,
		MARK
	)
	while state == nil do
		state, problem = run(pollSrc, "poll")
		if state == nil then
			return { ok = false, detail = problem }
		end
		if state ~= "waiting" then
			break
		end
		state = nil
		if os.clock() >= deadline then
			return { ok = false, detail = "the bridge did not answer before its deadline" }
		end
		task.wait(0.05)
	end
	local status, count = string.match(assert(state), "^(%a+) (%d+)$")
	if status == nil then
		return { ok = false, detail = "the bridge returned an invalid state: " .. tostring(state) }
	end
	local n = assert(tonumber(count))
	local parts: { string } = table.create<<string>>(n)
	for index = 1, n do
		local part, failed = run(
			("local R = F:FindFirstChild(%q)\nreturn '%s' .. R:FindFirstChild('p%d').Value"):format(id, MARK, index),
			"read"
		)
		if part == nil then
			return { ok = false, detail = failed }
		end
		parts[index] = part
	end
	run(("F:SetAttribute('ack', %q)\nreturn '%sacknowledged'"):format(id, MARK), "acknowledge")
	local text = table.concat(parts)
	return if status ~= "ok"
		then { ok = false, text = text, detail = "the bridge module raised: " .. text }
		else { ok = true, text = text }
end

return { call = call, scriptSource = scriptSource, PREFIX = PREFIX, SEGMENT_BYTES = SEGMENT_BYTES }
