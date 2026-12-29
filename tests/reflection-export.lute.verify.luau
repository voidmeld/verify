--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local ColorTypes = require "../src/roblox/datatypes/color"
local Names = require "../src/roblox/datatypes/names"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local STUDIO = "tests/fixtures/studio-reflection.json"

local function accepts(body: () -> unknown): boolean
	return (pcall(body))
end

describe("reflection snapshot exported from Studio", function()
	it("creates GUI instances with the defaults that Instance.new gave in Studio", function()
		local snapshot = Lute.fixture.load(STUDIO)
		local types = Roblox.reflectionSnapshot.library(snapshot)
		local env = Lute.fixture.bridge(snapshot).environment
		local label = env.createInstance "TextLabel"
		expect(label.Text):toBe "Label"
		expect(label.TextXAlignment):toBe(types.Enum.TextXAlignment.Center)
		expect(label.FontFace):toBe(types.Font.fromEnum(types.Enum.Font.Legacy))
		expect(ColorTypes.expect(label.TextColor3, 1):ToHex()):toBe "1b2a35"
		expect(label.Size):toBe(types.UDim2.new())
		expect(label.Visible):toBe(true)
		expect(label:IsA "GuiObject"):toBe(true)
		local corner = env.createInstance "UICorner"
		expect(corner.CornerRadius):toBe(types.UDim.new(0, 8))
		local list = env.createInstance "UIListLayout"
		expect(list.SortOrder):toBe(types.Enum.SortOrder.Name)
		local part = env.createInstance "Part"
		expect(part.BrickColor):toBe(types.BrickColor.new "Medium stone grey")
		expect(part.Material):toBe(types.Enum.Material.Plastic)
		expect(part.Size):toBe(types.Vector3.new(4, 1.2, 2))
		expect(part.CFrame):toBe(types.CFrame.new())
	end)

	it("validates writes with the bound datatypes and enums", function()
		local snapshot = Lute.fixture.load(STUDIO)
		local types = Roblox.reflectionSnapshot.library(snapshot)
		local env = Lute.fixture.bridge(snapshot).environment
		local label = env.createInstance "TextLabel"
		label.Size = types.UDim2.fromOffset(10, 20) + types.UDim2.fromScale(0.5, 0)
		expect(tostring(label.Size)):toBe "{0.5, 10}, {0, 20}"
		label.TextXAlignment = types.Enum.TextXAlignment.Left
		label.TextColor3 = types.Color3.fromHSV(0.5, 0.5, 0.5)
		label.FontFace = types.Font.fromName("GothamSSm", types.Enum.FontWeight.Bold)
		expect(Names.read(label.FontFace, "Bold")):toBe(true)
		local verdicts = {
			accepts(function(): unknown
				label.TextXAlignment = types.Enum.FontWeight.Bold
				return nil
			end),
			accepts(function(): unknown
				label.Text = 5
				return nil
			end),
			accepts(function(): unknown
				label.AbsoluteSize = types.Vector2.zero
				return nil
			end),
			accepts(function(): unknown
				label.Size = types.Vector2.zero
				return nil
			end),
			accepts(function(): unknown
				label.Rotation = 45
				return nil
			end),
		}
		expect(verdicts):toEqual { false, false, false, false, true }
	end)

	it("keeps engine class tags and refuses enums the snapshot lacks", function()
		local snapshot = Lute.fixture.load(STUDIO)
		local types = Roblox.reflectionSnapshot.library(snapshot)
		local bridge = Lute.fixture.bridge(snapshot)
		expect(snapshot.classes.GuiService.tags):toEqual { "NotCreatable", "Service" }
		expect(snapshot.classes.GuiObject.tags):toEqual { "NotCreatable" }
		expect(accepts(function(): unknown
			return bridge.environment.createInstance "GuiObject"
		end)):toBe(false)
		expect(accepts(function(): unknown
			return types.Enum.KeyCode
		end)):toBe(false)
		expect(type(snapshot.engineVersion)):toBe "string"
	end)

	it("gives the engine seam constructors that produce the bound datatypes", function()
		local snapshot = Lute.fixture.load(STUDIO)
		local types = Roblox.reflectionSnapshot.library(snapshot)
		local engine = Lute.fixture.bridge(snapshot).engine
		local datatypes = engine.datatypes
		local vector = (assert(datatypes.Vector2))(1, 2)
		expect(engine.typeName(vector)):toBe "Vector2"
		expect(vector):toBe(types.Vector2.new(1, 2))
		local position = types.Vector3.new(1, 2, 3)
		local frame = Lute.chunk.load(
			"return make(position, { 1, 0, 0, 0, 1, 0, 0, 0, 1 })",
			{ environment = { make = datatypes.CFrame, position = position } }
		)()
		expect(engine.typeName(frame)):toBe "CFrame"
		local readCFrame = assert(engine.readCFrame)
		local x, y, z = Lute.chunk.load("return read(frame)", { environment = { read = readCFrame, frame = frame } })()
		expect({ x, y, z }):toEqual { 1, 2, 3 }
	end)
end)

return nil
