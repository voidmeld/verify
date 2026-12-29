--!strict

local Test = require "./harness"
local PF = require "./lib/place-fixture"
local describe, it, expect = Test.describe, Test.it, Test.expect
local ok, read, write = PF.ok, PF.read, PF.write
local ColorTypes = require "../src/roblox/datatypes/color"
local Names = require "../src/roblox/datatypes/names"
local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local STUDIO = "tests/fixtures/studio-reflection.json"

local function exported()
	local snapshot = Lute.fixture.load(STUDIO)
	return snapshot, Roblox.reflectionSnapshot.library(snapshot), Lute.fixture.bridge(snapshot)
end

describe("reflection snapshot exported from Studio", function()
	it("creates GUI instances with the defaults that Instance.new gave in Studio", function()
		local _, types, bridge = exported()
		local env = bridge.environment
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
		local _, types, bridge = exported()
		local env = bridge.environment
		local label = env.createInstance "TextLabel"
		label.Size = types.UDim2.fromOffset(10, 20) + types.UDim2.fromScale(0.5, 0)
		expect(tostring(label.Size)):toBe "{0.5, 10}, {0, 20}"
		label.TextXAlignment = types.Enum.TextXAlignment.Left
		label.TextColor3 = types.Color3.fromHSV(0.5, 0.5, 0.5)
		label.FontFace = types.Font.fromName("GothamSSm", types.Enum.FontWeight.Bold)
		expect(Names.read(label.FontFace, "Bold")):toBe(true)
		local verdicts = {
			ok(write, label, "TextXAlignment", types.Enum.FontWeight.Bold),
			ok(write, label, "Text", 5),
			ok(write, label, "AbsoluteSize", types.Vector2.zero),
			ok(write, label, "Size", types.Vector2.zero),
			ok(write, label, "Rotation", 45),
		}
		expect(verdicts):toEqual { false, false, false, false, true }
	end)

	it("keeps engine class tags and refuses enums the snapshot lacks", function()
		local snapshot, types, bridge = exported()
		expect(snapshot.classes.GuiService.tags):toEqual { "NotCreatable", "Service" }
		expect(snapshot.classes.GuiObject.tags):toEqual { "NotCreatable" }
		expect(ok(bridge.environment.createInstance, "GuiObject", nil)):toBe(false)
		expect(ok(read, types.Enum, "KeyCode")):toBe(false)
		expect(type(snapshot.engineVersion)):toBe "string"
	end)

	it("gives the engine seam constructors that produce the bound datatypes", function()
		local _, types, bridge = exported()
		local engine = bridge.engine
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
