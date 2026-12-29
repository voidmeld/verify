--!strict

return [==[
local cases=game:GetService("HttpService"):JSONDecode(casesJson)
local screen=Instance.new("ScreenGui"); screen.Parent=game.Players.LocalPlayer:WaitForChild("PlayerGui")
local BATCH,uo,ud=40,UDim2.fromOffset,UDim.new
local function faceOf(c) return Font.new("rbxasset://fonts/families/"..c.family..".json",Enum.FontWeight[c.weight or"Regular"]) end
local function build(c)
 local f=Instance.new(if c.canvas then "ScrollingFrame" else "Frame")
 if c.canvas then f.CanvasSize=uo(c.canvas[1],c.canvas[2]) end
 f.Size,f.Parent=if c.within then uo(c.within[1],c.within[2]) else uo(1200,600),screen
 if c.outset then local p,e=Instance.new("UIPadding"),ud(0,c.outset); p.PaddingLeft,p.PaddingRight,p.PaddingTop,p.PaddingBottom,p.Parent=e,e,e,e,f end
 if c.factor then local s=Instance.new("UIScale"); s.Scale,s.Parent=c.factor,f end
 if c.flex then
  f.Size,f.AutomaticSize=uo(300,0),Enum.AutomaticSize.Y
  local l=Instance.new("UIListLayout"); l.FillDirection,l.SortOrder,l.Parent=Enum.FillDirection.Horizontal,Enum.SortOrder.LayoutOrder,f
  local b=Instance.new("Frame"); b.Size,b.LayoutOrder,b.Parent=uo(40,40),1,f
 end
 local lb=Instance.new("TextLabel")
 lb.FontFace,lb.TextSize,lb.RichText,lb.Text,lb.LayoutOrder=faceOf(c),c.size,c.rich==true,c.text,2
 lb.TextScaled,lb.TextWrapped,lb.LineHeight=c.scaled==true,c.wrapped==true,c.spacing or 1
 lb.TextTruncate,lb.AutomaticSize,lb.Size=Enum.TextTruncate[c.truncate or"None"],Enum.AutomaticSize[c.automatic or"None"],uo(c.width,c.height)
 if c.offset then lb.Position=uo(c.offset[1],c.offset[2]) end
 if c.anchor then lb.AnchorPoint=Vector2.new(c.anchor[1],c.anchor[2]) end
 if c.largest or c.smallest then local lm=Instance.new("UITextSizeConstraint"); lm.MaxTextSize,lm.MinTextSize,lm.Parent=c.largest or 100,c.smallest or 1,lb end
 if c.flex then local it=Instance.new("UIFlexItem"); it.FlexMode,it.Parent=Enum.UIFlexMode[c.flex],lb end
 lb.Parent=f; return f,lb
end
local probes,seen={},{}
for _,c in cases do if c.family~="DoesNotExist" then
 local own=faceOf(c); local fb=Font.new("rbxasset://fonts/families/SourceSansPro.json",if own.Weight==Enum.FontWeight.Medium then Enum.FontWeight.Regular else own.Weight)
 for _,ft in {fb,own} do
  local name=ft.Family.."/"..ft.Weight.Name; local probe=probes[name] or {font=ft,text=""}
  if not probes[name] then probes[name],seen[name]=probe,{}; table.insert(probes,probe) end
  for ch in string.gmatch(c.text,utf8.charpattern) do if not seen[name][ch] then seen[name][ch]=true; probe.text..=ch end end
 end
end end
return steady(probes,function()
 local readings={}
 for start=1,#cases,BATCH do
  local frames,labels={},{}
  for i=start,math.min(start+BATCH-1,#cases) do if not cases[i].service and not cases[i].bounds then frames[i],labels[i]=build(cases[i]) end end
  task.wait(settleSeconds)
  for i=start,math.min(start+BATCH-1,#cases) do
   local c,lb=cases[i],labels[i]
   if lb then readings[i]={lb.TextBounds.X,lb.TextBounds.Y,if lb.TextFits then 1 else 0,lb.AbsoluteSize.X,lb.AbsoluteSize.Y}; frames[i]:Destroy()
   elseif c.bounds then
    local p=Instance.new("GetTextBoundsParams"); p.Text,p.Font,p.Size,p.Width=string.rep(c.text,c.copies or 1),faceOf(c),c.size,c.width
    local b=game:GetService("TextService"):GetTextBoundsAsync(p); readings[i]={b.X,b.Y,1,0,0}
   else
    local b=game.TextService:GetTextSize(c.text,c.size,Enum.Font[if c.family=="LegacyArial" then "Legacy" else c.family=="SourceSansPro" and "SourceSans" or c.family],Vector2.new(c.width,c.height))
    readings[i]={b.X,b.Y,1,0,0}
   end
  end
 end
 return game:GetService("HttpService"):JSONEncode(readings)
end)
]==]
