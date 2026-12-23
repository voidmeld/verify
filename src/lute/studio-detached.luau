--!strict

local json = require "@std/json"
local task = require "@std/task"
local Core = require "../core"
local Transport = require "../core/transport"
local digest = require "./hash"
local Common = require "./studio-common"
local Wire = require "./wire"

export type Reply = { ok: boolean, text: string?, detail: string?, lost: boolean, expired: boolean }
export type Execute = (datamodel: string, code: string, replaySafe: boolean?) -> Reply
export type Options = {
	execute: Execute,
	datamodel: string,
	code: string,
	runId: string,
	deadline: number,
	now: (() -> number)?,
	pollSeconds: number?,
	segmentBytes: number?,
	onPoll: (() -> ())?,
	input: ((tool: string, actions: unknown) -> Reply)?,
	runner: boolean?,
}
export type Outcome = { status: "done" | "failed" | "session_lost" | "timed_out", text: string?, detail: string? }

local SEGMENT_BYTES, POLL_SECONDS, REQUEST = 24000, 0.5, "VerifyRequest"

local inputSource = [==[
local function studioInput()
local keys,buttons={},{}
local function pt(p) local i=game:GetService("GuiService"):GetGuiInset() return {x=p.X-i.X,y=p.Y-i.Y} end
local function sendActions(tool,actions,obs)
while R:GetAttribute("inputSequence")~=R:GetAttribute("inputAck") do task.wait() end
local seq=(R:GetAttribute("inputSequence") or 0)+1
payload("input",game:GetService("HttpService"):JSONEncode({tool=tool,actions=actions}))
R:SetAttribute("inputSequence",seq)
while R:GetAttribute("inputAck")~=seq and not (obs and obs()) do task.wait() end
end
local function send(t,a,o) sendActions(t,{a},o) end
return {
PressKey=function(_,c,s) assert(s>=0 and s<=10,"Studio MCP key press must last between zero and ten seconds") sendActions("user_keyboard_input",{{action="keyDown",key_code=c.Name},{action="wait",wait_time_ms=s*1000},{action="keyUp",key_code=c.Name}}) end,
SendKey=function(_,down,c,rep) assert(not rep,"Studio MCP does not expose repeated key events") local uis,hit=game:GetService("UserInputService"),false local conn=(if down then uis.InputBegan else uis.InputEnded):Connect(function(v) if v.KeyCode==c then hit=true end end) send("user_keyboard_input",{action=if down then "keyDown" else "keyUp",key_code=c.Name},function() return hit end) conn:Disconnect() keys[c.Name]=if down then true else nil end,
SendTextInput=function(_,t) send("user_keyboard_input",{action="textInput",text_inputs=t}) end,
SendMousePosition=function(_,p) local a=pt(p) a.action="moveTo" send("user_mouse_input",a) end,
SendMouseButton=function(_,p,b,down,cnt) assert(cnt==0,"Studio MCP does not expose mouse repeat counts") assert(b==Enum.UserInputType.MouseButton1 or b==Enum.UserInputType.MouseButton2,"Studio MCP requires a left or right mouse button") local a=pt(p) a.action=if down then "mouseButtonDown" else "mouseButtonUp" a.mouse_button=if b==Enum.UserInputType.MouseButton1 then "left" else "right" send("user_mouse_input",a) buttons[b.Name]=if down then a else nil end,
close=function() for c in keys do send("user_keyboard_input",{action="keyUp",key_code=c}) end for _,a in buttons do a.action="mouseButtonUp" send("user_mouse_input",a) end table.clear(keys) table.clear(buttons) end,
}
end
]==]

local publisher = [==[
R:SetAttribute("state","running")
local function payload(n,t) local v=R:FindFirstChild(n) if v==nil then v=Instance.new("StringValue") v.Name=n v.Parent=R end v.Value=t return v end
payload("error","")
local function fp(t) local h=2166136261 for i=1,#t do h=bit32.band(bit32.bxor(h,string.byte(t,i))*16777619,0xFFFFFFFF) end return string.format("%08x-%d",h,#t) end
local function publish(ok,val)
if not ok then payload("error",string.sub(tostring(val),1,4000)) R:SetAttribute("state","raised") return end
local t=val
if type(t)~="string" then local enc,j=pcall(function() return game:GetService('HttpService'):JSONEncode(val) end) t=if enc then j else tostring(val) end
local cur,idx=1,0
while cur<=#t or idx==0 do
local last=math.min(cur+SIZE-1,#t)
while last<#t and last>cur do local f=string.byte(t,last+1) if f>=128 and f<192 then last-=1 else break end end
idx+=1 local piece=string.sub(t,cur,last) payload("p"..idx,piece):SetAttribute("digest",fp(piece)) cur=last+1
end
R:SetAttribute("count",idx) R:SetAttribute("bytes",#t) R:SetAttribute("digest",fp(t)) R:SetAttribute("state","done")
end
]==]

local function tokenFor(runId: string): string
	return string.sub(digest(runId), 1, 24)
end

local function prefixFor(runId: string): string
	return "VerifyRun" .. tokenFor(runId) .. "_"
end

local function header(prefix: string): string
	return ("local RS,P=game:GetService('ReplicatedStorage'),%q\n"):format(prefix)
end

local function startSource(prefix: string, code: string, segmentBytes: number): string
	local init = ("local SIZE = %d\nlocal R=RS:FindFirstChild(P) if R~=nil then return 'started' end R=Instance.new('Folder') R.Name=P R.Parent=RS\n"):format(
		segmentBytes
	)
	return header(prefix)
		.. init
		.. publisher
		.. inputSource
		.. "task.spawn(function() local ok,why=pcall(function() publish(pcall(function()\n"
		.. code
		.. "\nend)) end) if not ok then payload('error',string.sub(tostring(why),1,4000)) R:SetAttribute('state','raised') end end) return 'started'"
end

local function runnerSource(rootName: string): string
	return ("local RS = game:GetService('ReplicatedStorage')\nlocal ROOT = %q\nlocal REQUEST = %q\n"):format(
		rootName,
		REQUEST
	) .. [==[
local ctx=if game:GetService('RunService'):IsServer() then 'Server' else 'Client'
local DELIVERY,ended='VerifyDelivery',false
local function finish(r) if not ended then ended=true game:GetService('StudioTestService'):EndTest(r) end end
local function readReq() local h=RS:FindFirstChild(REQUEST) return if h~=nil and h:IsA('StringValue') then h.Value else nil end
local text,waited=readReq(),0
while type(text)~='string' and waited<10 do waited+=task.wait(0.1) text=readReq() end
if type(text)~='string' then
if ctx=='Server' then error('Verify run request was not delivered to the server within 10 seconds') end
local msg='Verify run request was not delivered to the client within 10 seconds'
local ch=RS:WaitForChild(DELIVERY,5) if ch~=nil then ch:FireServer('request_missing',msg) end
error(msg)
end
local req=game:GetService('HttpService'):JSONDecode(text)
local function work(inp) return require(RS:WaitForChild(ROOT):WaitForChild(REQUEST))(req.runId,req.progressToken,inp) end
if req.context=='Multiplayer' then
if ctx=='Server' then
local ch=Instance.new('RemoteEvent') ch.Name=DELIVERY
ch.OnServerEvent:Connect(function(p,r,d) if ended or type(r)~='string' then return end finish({error=string.sub('client delivery failed: '..string.sub(r,1,40)..': '..string.sub(tostring(d),1,400)..' ('..tostring(p.Name)..')',1,600)}) end)
ch.Parent=RS local ok,res=pcall(work) finish(if ok then res else {error=tostring(res)})
end return
end
if req.context~=ctx or RS:FindFirstChild(req.prefix)~=nil then return end
local SIZE,R=req.size,Instance.new("Folder") R.Name=req.prefix R.Parent=RS
]==] .. publisher .. inputSource .. "task.spawn(function() local ok,why=pcall(function() publish(pcall(work,studioInput)) end) if not ok then payload('error',string.sub(tostring(why),1,4000)) R:SetAttribute('state','raised') end end)"
end

local function requestSource(code: string): string
	return "return function(runId, progressToken, studioInput)\n" .. code .. "\nend\n"
end

local function failed(detail: string, status: ("failed" | "session_lost" | "timed_out")?): Outcome
	return { status = status or "failed", detail = detail }
end

local function failure(reply: Reply, what: string): Outcome
	return failed(
		what .. ": " .. (reply.detail or "no detail"),
		if reply.lost then "session_lost" elseif reply.expired then "timed_out" else "failed"
	)
end

local function fetch(options: Options, prefix: string, status: { [string]: unknown }): Outcome
	local count, bytes = status.count, status.bytes
	if
		type(count) ~= "number"
		or count < 1
		or count % 1 ~= 0
		or type(bytes) ~= "number"
		or type(status.digest) ~= "string"
	then
		return failed "transport: the engine reported a malformed result description"
	end
	local rawSegments: { unknown }, firstDigest: string? = {}, nil
	local segFmt = header(prefix)
		.. "local I = %d local R=RS:FindFirstChild(P) local v=if R~=nil then R:FindFirstChild('p'..I) else nil return game:GetService('HttpService'):JSONEncode({index=I,count=R:GetAttribute('count'),digest=if v~=nil then v:GetAttribute('digest') else nil,totalDigest=R:GetAttribute('digest'),totalBytes=R:GetAttribute('bytes'),payload=if v~=nil then v.Value else nil})"
	for i = 1, count do
		local reply = options.execute(options.datamodel, segFmt:format(i), true)
		if not reply.ok then
			return failure(reply, ("transport: segment %d of %d was not fetched"):format(i, count))
		end
		local f = Transport.readSegment(Common.parseRecord(reply.text))
		if f == nil then
			return failed(("transport: segment %d of %d is missing or malformed in the engine"):format(i, count))
		elseif f.index ~= i then
			return failed(
				("transport: requested segment %d of %d but the engine returned segment %d"):format(i, count, f.index)
			)
		elseif f.count ~= count then
			return failed(
				("transport: segment %d claims %d segments but the engine reported %d"):format(i, f.count, count)
			)
		end
		if i == 1 then
			firstDigest = f.totalDigest
		end
		table.insert(rawSegments, f)
	end
	local whole, reason = Core.reassembleSegments(rawSegments)
	if whole == nil then
		return failed("transport: " .. tostring(reason))
	elseif #whole ~= bytes or firstDigest ~= status.digest then
		return failed "transport: the reassembled report does not match the engine's result description"
	end
	return { status = "done", text = whole }
end

local function run(options: Options): Outcome
	local now, prefix = options.now or os.clock, prefixFor(options.runId)
	local hdr = header(prefix)
	local waitSrc = hdr .. "return if RS:WaitForChild(P,10)~=nil then 'started' else 'waiting'"
	local statusSrc = hdr
		.. 'local R=RS:FindFirstChild(P) local st=if R~=nil then R:GetAttribute("state") else nil local out = {state=if st==nil then "absent" else st} if st=="running" and R:GetAttribute("inputSequence")~=R:GetAttribute("inputAck") then local inp=R:FindFirstChild("input") if inp~=nil then out.input=game:GetService("HttpService"):JSONDecode(inp.Value) out.inputSequence=R:GetAttribute("inputSequence") end end if st=="done" then out.count,out.bytes,out.digest=R:GetAttribute("count"),R:GetAttribute("bytes"),R:GetAttribute("digest") elseif st=="raised" then local e=R:FindFirstChild("error") out.error=if e~=nil then e.Value else nil end return game:GetService("HttpService"):JSONEncode(out)'
	local releaseSrc = hdr .. "local R=RS:FindFirstChild(P) if R~=nil then R:Destroy() end return 'released'"
	local started = options.execute(
		options.datamodel,
		if options.runner == true
			then waitSrc
			else startSource(prefix, options.code, options.segmentBytes or SEGMENT_BYTES),
		true
	)
	while
		options.runner == true
		and started.ok
		and started.text ~= nil
		and string.find(started.text, "waiting", 1, true) ~= nil
		and now() < options.deadline
	do
		started = options.execute(options.datamodel, waitSrc, true)
	end
	if not started.ok then
		return failure(started, "the detached run did not start")
	elseif options.runner == true and string.find(started.text or "", "started", 1, true) == nil then
		return failed("the place runner did not start the run before its deadline", "timed_out")
	elseif started.text == nil or string.find(started.text, "started", 1, true) == nil then
		return failed("the engine did not acknowledge the detached start: " .. string.sub(started.text or "", 1, 500))
	end
	local problem: string?, inputPolling = nil, false
	while true do
		if options.onPoll ~= nil then
			pcall(options.onPoll)
		end
		if now() >= options.deadline then
			local extra = if problem ~= nil then "; last poll problem: " .. problem else ""
			return failed("the Studio run did not complete before its deadline" .. extra, "timed_out")
		end
		local reply = options.execute(options.datamodel, statusSrc, true)
		if not reply.ok then
			if reply.lost then
				return failure(reply, "the run poll lost the Studio session")
			end
			problem = reply.detail
		else
			local st = Common.parseRecord(reply.text)
			if st == nil or type(st.state) ~= "string" then
				problem = "unreadable status: " .. string.sub(reply.text or "", 1, 200)
			elseif st.state == "absent" then
				return failed(
					"session_lost: the run is gone from the Studio; the play session ended or Studio closed",
					"session_lost"
				)
			elseif st.state == "raised" then
				pcall(options.execute, options.datamodel, releaseSrc, true)
				return failed("engine code raised: " .. tostring(st.error))
			elseif st.state == "done" then
				local fetched = fetch(options, prefix, st)
				if fetched.status == "done" then
					pcall(options.execute, options.datamodel, releaseSrc, true)
				end
				return fetched
			elseif st.input ~= nil then
				inputPolling = true
				local input: { [string]: unknown } = if type(st.input) == "table" then Wire.record(st.input) else {}
				local tool, seq = input.tool, st.inputSequence
				if
					options.input == nil
					or (tool ~= "user_keyboard_input" and tool ~= "user_mouse_input")
					or type(input.actions) ~= "table"
					or type(seq) ~= "number"
					or seq < 1
					or seq % 1 ~= 0
				then
					return failed "invalid or unavailable Studio input request"
				end
				local sent = options.input(tool, input.actions)
				if not sent.ok then
					return failure(sent, "Studio input failed; it will not be replayed")
				end
				local ack = options.execute(
					options.datamodel,
					hdr .. ("RS:FindFirstChild(P):SetAttribute('inputAck',%d) return 'acknowledged'"):format(seq),
					true
				)
				if not ack.ok then
					return failure(ack, "Studio input acknowledgement failed; input will not be replayed")
				end
			else
				problem = nil
			end
		end
		local rem = options.deadline - now()
		if rem > 0 then
			task.wait(math.min(if inputPolling then 0.02 else options.pollSeconds or POLL_SECONDS, rem))
		end
	end
end

local function request(runId: string, context: string, progressToken: string?): string
	return json.serialize {
		context = context,
		prefix = prefixFor(runId),
		runId = runId,
		progressToken = progressToken,
		size = SEGMENT_BYTES,
	}
end

return {
	run = run,
	digest = digest,
	request = request,
	requestSource = requestSource,
	runnerSource = runnerSource,
	REQUEST = REQUEST,
	SEGMENT_BYTES = SEGMENT_BYTES,
	tokenFor = tokenFor,
}
