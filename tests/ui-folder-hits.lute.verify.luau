--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = [==[
local pg = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local out = {}
for _, mode in { Enum.ZIndexBehavior.Sibling, Enum.ZIndexBehavior.Global } do
	for _, cfg in { {1, 1, "frame-first"}, {1, 1, "folder-first"}, {2, 1, "frame-first"}, {1, 2, "frame-first"} } do
		local g = Instance.new("ScreenGui"); g.ZIndexBehavior = mode; g.Parent = pg
		local host = Instance.new("Frame"); host.Name = "Host"; host.Size = UDim2.fromOffset(400, 400); host.Position = UDim2.fromOffset(200, 200)
		local a = Instance.new("Frame"); a.Name = "A"; a.Size = UDim2.fromOffset(100, 100); a.ZIndex = cfg[1]
		local folder = Instance.new("Folder"); folder.Name = "Folder"
		local b = Instance.new("Frame"); b.Name = "B"; b.Size = UDim2.fromOffset(100, 100); b.Position = UDim2.fromOffset(50, 50); b.ZIndex = cfg[2]; b.Parent = folder
		host.Parent = g
		if cfg[3] == "frame-first" then a.Parent = host; folder.Parent = host else folder.Parent = host; a.Parent = host end
		task.wait(); task.wait()
		local names = {}
		for _, o in pg:GetGuiObjectsAtPosition(275, 275) do if o:IsDescendantOf(g) then table.insert(names, o.Name) end end
		table.insert(out, `{mode.Name} A.z={cfg[1]} B.z={cfg[2]} {cfg[3]}: B.abs={b.AbsolutePosition} hits={table.concat(names, ",")}`)
		g:Destroy()
	end
end
local want = [[
Sibling A.z=1 B.z=1 frame-first: B.abs=250, 250 hits=B,A,Host
Sibling A.z=1 B.z=1 folder-first: B.abs=250, 250 hits=A,B,Host
Sibling A.z=2 B.z=1 frame-first: B.abs=250, 250 hits=A,B,Host
Sibling A.z=1 B.z=2 frame-first: B.abs=250, 250 hits=B,A,Host
Global A.z=1 B.z=1 frame-first: B.abs=250, 250 hits=B,A,Host
Global A.z=1 B.z=1 folder-first: B.abs=250, 250 hits=A,B,Host
Global A.z=2 B.z=1 frame-first: B.abs=250, 250 hits=A,B,Host
Global A.z=1 B.z=2 frame-first: B.abs=250, 250 hits=B,A,Host
]]
local got = table.concat(out, "\n") .. "\n"
assert(got == want, got)
return true
]==]

it(
	"Folder children hit-test in their GuiObject ancestor at the Folder position as Studio 0.744 does",
	Client.matches("Folders", "ui-folder-hits", 240, { probe, require "./fixtures/ui-screen-order" }, { input = true })
)

return nil
