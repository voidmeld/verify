--!strict
local Test = require "../harness"
local Client = require "../client-probe"
local setup = [==[
local RS = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local v = UIS:CreateVirtualInput()
local pg = game.Players.LocalPlayer:WaitForChild("PlayerGui")
local g = Instance.new("ScreenGui"); g.Parent = pg
local inset = game:GetService("GuiService"):GetGuiInset()
]==]
return function(title: string, client: string, name: string, probe: string)
	Test.it(title, Client.matches(client, name, 240, { setup .. probe }, { input = true }))
end
