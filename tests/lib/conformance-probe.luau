--!strict

local BASE = [==[
local uo,us,v2=UDim2.fromOffset,UDim2.fromScale,Vector2.new
local function mk(c,p,par) local o=Instance.new(c); if p then for k,v in p do o[k]=v end end; if par~=nil then o.Parent=par end; return o end
]==]

local function body(source: string): string
	return BASE .. source .. "\nreturn true\n"
end

return { body = body }
