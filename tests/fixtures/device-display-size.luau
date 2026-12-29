--!strict

return [==[
local sim,gui,run=game:GetService("StudioDeviceSimulatorService"),game:GetService("GuiService"),game:GetService("RunService")
local function step() for _=1,10 do run.RenderStepped:Wait() end end
for _,row in {{"iphone_14","Small"},{"xbox","Large"},{"hd_1080","Medium"},{"generic_handheld_720","Small"}} do
 sim:SetDeviceAsync(row[1]); step()
 assert(gui.ViewportDisplaySize==Enum.DisplaySize[row[2]],row[1].." display size "..tostring(gui.ViewportDisplaySize))
end
sim:SetDeviceAsync("hd_1080")
for _,w in {400,800,1920,2560} do sim:SetResolutionAsync(w,720); step(); assert(gui.ViewportDisplaySize==Enum.DisplaySize.Medium,"resolution changed device class") end
sim:StopSimulationAsync()
return true
]==]
