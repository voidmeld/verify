--!strict

local Test = require "./harness"
local Client = require "./client-probe"
local it = Test.it

local probe = [==[
local GS = game:GetService("GuiService")
local camera = workspace.CurrentCamera
camera.CameraType = Enum.CameraType.Scriptable
camera.FieldOfView = 70
camera.CFrame = CFrame.lookAt(Vector3.new(0, 5, 20), Vector3.new(0, 5, 0))
local size = camera.ViewportSize
local inset = GS:GetGuiInset()
local failures = {}
local function near(name, got, want)
	if math.abs(got - want) > 0.01 then
		table.insert(failures, `{name}: got {got} want {want}`)
	end
end
local ahead, aheadVisible = camera:WorldToViewportPoint(Vector3.new(0, 5, 10))
near("ahead x", ahead.X, size.X / 2)
near("ahead y", ahead.Y, size.Y / 2)
near("ahead depth", ahead.Z, 10)
if not aheadVisible then table.insert(failures, "ahead not visible") end
local tangent = math.tan(math.rad(35))
local top = camera:WorldToViewportPoint(Vector3.new(0, 5 + 10 * tangent, 10))
near("top y", top.Y, 0)
local side = camera:WorldToViewportPoint(Vector3.new(10 * tangent * size.X / size.Y, 5, 10))
near("side x", side.X, size.X)
local behind, behindVisible = camera:WorldToViewportPoint(Vector3.new(0, 5, 30))
near("behind depth", behind.Z, -10)
if behindVisible then table.insert(failures, "behind visible") end
local screen = camera:WorldToScreenPoint(Vector3.new(0, 5, 10))
near("screen x", screen.X, size.X / 2 - inset.X)
near("screen y", screen.Y, size.Y / 2 - inset.Y)
local ray = camera:ViewportPointToRay(size.X / 2, size.Y / 2)
near("ray look", ray.Direction:Dot(camera.CFrame.LookVector), 1)
near("ray origin", (ray.Origin - camera.CFrame.Position).Magnitude, 0.1)
local screenRay = camera:ScreenPointToRay(size.X / 2 - inset.X, size.Y / 2 - inset.Y)
near("screen ray look", screenRay.Direction:Dot(camera.CFrame.LookVector), 1)
local deep = camera:ViewportPointToRay(size.X / 2, size.Y / 2, 3)
near("depth origin", (deep.Origin - camera.CFrame.Position).Magnitude, 3.1)
assert(#failures == 0, table.concat(failures, "; "))
return true
]==]

it(
	"camera projections and rays match Studio 0.744",
	Client.matches("CameraProjection", "camera-projection", 240, { probe }, { input = true })
)

return nil
