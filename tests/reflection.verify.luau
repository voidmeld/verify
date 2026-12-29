--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Shape = require "../src/core/shape"
local PF = require "./lib/place-fixture"
local Fixture = require "./reflection-fixture"

local Environment = require "../src/roblox/environment"
local Reflection = require "../src/roblox/reflection"

local ok, read, write = PF.ok, PF.read, PF.write
local constant = require("./brief").constant
local property, class = Fixture.property, Fixture.class

local function database(): Reflection.Database
	local classes: { [string]: Reflection.Class } = {
		Instance = class(
			"Instance",
			nil,
			{ property("Name", "String"), property("Archivable", "Bool") },
			{ "NotCreatable" }
		),
		Folder = class("Folder", "Instance"),
		Part = class("Part", "Instance", {
			property("Size", "Vector3"),
			property("Material", "Enum.Material"),
			property("Mass", "Float32", { "ReadOnly" }),
			{ Name = "Secret", Datatype = "String", Scriptability = "None", Tags = {} },
			{ Name = "WriteOnly", Datatype = "String", Scriptability = "Write", Tags = {} },
		}),
		Model = class("Model", "Instance", { property("PrimaryPart", "Ref"), property("TypedPart", "Part") }),
	}
	classes.Instance.DefaultProperties = { Name = "Instance", Archivable = true }
	classes.Part.DefaultProperties.Mass = 1
	local db = Fixture.database(classes)
	db.GetClassNames = constant { "Model", "Folder", "Part", "Instance" }
	return db
end

describe("reflection adapter", function()
	it("protected and write-only reads cannot escape through doubles or computed getters", function()
		local computed: { [string]: Environment.Computed } = {
			["Part.Secret"] = function()
				return "leaked"
			end,
		}
		local env = Reflection.create {
			database = database(),
			typeName = typeof,
			functionDoubles = true,
			computed = computed,
		}
		local part = env.createInstance "Part"
		part.WriteOnly = "accepted"
		expect(ok(read, part, "WriteOnly")):toBe(false)
		expect(ok(read, part, "Secret")):toBe(false)
		expect(ok(write, part, "Secret", "denied")):toBe(false)
		expect(ok(write, part, "Mass", function() end)):toBe(false)
	end)
	it("inherits defaults and rejects unknown, readonly and invalid properties before mutation", function()
		local env = Reflection.create { database = database(), typeName = typeof }
		local part = env.createInstance "Part"
		expect(part.Name):toBe "Part"
		expect(part.Archivable):toBe(true)
		expect(ok(write, part, "Name", 42)):toBe(false)
		expect(part.Name):toBe "Part"
		expect(ok(write, part, "Mass", 2)):toBe(false)
		expect(ok(write, part, "Unknown", true)):toBe(false)
		expect(ok(env.createInstance, "Instance", nil)):toBe(false)
		env.poke(part, "Mass", 2)
		expect(part.Mass):toBe(2)
	end)
	it("checks native datatypes, enum identity and reference classes", function()
		local vector = { kind = "Vector3" }
		local material = { kind = "EnumItem", enum = "Enum.Material" }
		local env = Reflection.create {
			database = database(),
			typeName = function(value)
				if type(value) == "table" then
					return Shape.requiredString(Shape.record(value, "datatype").kind, "datatype kind")
				end
				return typeof(value)
			end,
			enumType = function(value)
				return Shape.requiredString(Shape.record(value, "enum").enum, "enum type")
			end,
			referenceClass = function(_, key)
				return if key == "PrimaryPart" then "Part" else nil
			end,
		}
		local part, model, folder = env.createInstance "Part", env.createInstance "Model", env.createInstance "Folder"
		part.Size = vector
		part.Material = material
		expect(ok(write, part, "Material", { kind = "EnumItem", enum = "Enum.KeyCode" })):toBe(false)
		expect(ok(write, part, "Size", "Vector3")):toBe(false)
		model.PrimaryPart = part
		model.TypedPart = part
		expect(ok(write, model, "PrimaryPart", folder)):toBe(false)
		expect(ok(write, model, "TypedPart", folder)):toBe(false)
		expect(ok(write, model, "PrimaryPart", {})):toBe(false)
		model.PrimaryPart = nil
		expect(model.PrimaryPart):toBe(nil)
	end)
	it("composes custom validation for reflected and overlay properties", function()
		local writes = 0
		local extra: { [string]: unknown } = { Enabled = true }
		local overlay: Environment.ClassSpec = { properties = extra }
		local env = Reflection.create {
			database = database(),
			typeName = typeof,
			classes = { Part = overlay },
			validateProperty = function(_, key, value)
				writes += 1
				assert(key ~= "Enabled" or value == true, "disabled")
			end,
		}
		local part = env.createInstance "Part"
		part.Name = "Valid"
		expect(ok(write, part, "Enabled", false)):toBe(false)
		expect(part.Enabled):toBe(true)
		part.Parent = env.createInstance "Folder"
		expect(writes):toBe(3)
	end)
	it("reads a declared property with no stored default as unset and keeps false and nil", function()
		local db = database()
		local part = db:GetClass "Part"
		assert(part)
		part.Properties.Locked = property("Locked", "Bool")
		part.Properties.Anchored = property("Anchored", "Bool")
		part.DefaultProperties.Anchored = false
		local env = Reflection.create { database = db, typeName = typeof }
		local instance = env.createInstance "Part"
		expect(instance.Locked):toBe(nil)
		expect(instance.Anchored):toBe(false)
		expect(env.createInstance("Model").PrimaryPart):toBe(nil)
		expect(instance.Mass):toBe(1)
	end)
	it("applies a declared default only where the database stores none and lets a double win", function()
		local db = database()
		local part = db:GetClass "Part"
		assert(part)
		part.Properties.Locked = property("Locked", "Bool")
		local declared: { [string]: unknown } = { Locked = true, Mass = 9, Extra = 3 }
		local env = Reflection.create {
			database = db,
			typeName = typeof,
			classes = { Part = { properties = declared } },
		}
		local instance = env.createInstance "Part"
		expect(instance.Locked):toBe(true)
		expect(instance.Mass):toBe(1)
		expect(instance.Extra):toBe(3)
		expect(instance.Size):toBe(nil)
		env.defineClass("Part", { super = "Instance", properties = { Size = 5 } }, { replace = true })
		expect(env.createInstance("Part").Size):toBe(5)
	end)
	it("rejects missing and cyclic reflection inheritance", function()
		local db = database()
		local model = db:GetClass "Model"
		assert(model)
		model.Superclass = "Missing"
		expect(ok(Reflection.create, { database = db, typeName = typeof })):toBe(false)
		model.Superclass = "Model"
		expect(ok(Reflection.create, { database = db, typeName = typeof })):toBe(false)
	end)
end)

return nil
