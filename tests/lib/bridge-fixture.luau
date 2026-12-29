--!strict

local Fixture = require "../reflection-fixture"

local Datatypes = require "../../src/roblox/datatypes"

local Environment = require "../../src/roblox/environment"

local Bridge = require "../../src/roblox/fixture-bridge"

local Reflection = require "../../src/roblox/reflection"

local UiFakes = require "../../src/roblox/ui-fakes"

local property, class = Fixture.property, Fixture.class

local function interfaceClasses(): { [string]: Reflection.Class }
	return {
		Instance = class("Instance", nil, { property("Name", "String") }, { "NotCreatable" }),
		Folder = class("Folder", "Instance"),
		GuiObject = class(
			"GuiObject",
			"Instance",
			{ property("Visible", "Bool"), property("Selectable", "Bool") },
			{ "NotCreatable" }
		),
		Frame = class("Frame", "GuiObject"),
		GuiService = class("GuiService", "Instance", { property("SelectedObject", "Ref") }, { "Service" }),
	}
end

local function database(): Reflection.Database
	local classes = interfaceClasses()
	classes.PlayerGui = class("PlayerGui", "Instance")
	classes.TextLabel = class("TextLabel", "GuiObject", {
		property("Text", "String"),
		property("TextBounds", "Vector2"),
		{ Name = "TextFits", Datatype = "Bool", Scriptability = "Read", Tags = { "ReadOnly" } },
		property("Mass", "float"),
	})
	classes.GuiObject.DefaultProperties.Visible = true
	classes.GuiObject.DefaultProperties.Selectable = true
	classes.TextLabel.DefaultProperties.Text = "Label"
	return Fixture.database(classes)
end

export type Extra = {
	defaultProperty: ((className: string, property: string) -> unknown)?,
	handlerErrors: Environment.HandlerErrors?,
	computed: { [string]: Environment.Computed }?,
	undeclaredWrites: boolean?,
	functionDoubles: boolean?,
	ui: UiFakes.Options?,
}

local function bridge(extra: Extra?): Bridge.Bridge
	local s: Extra = extra or {}
	return Bridge.create {
		database = database(),
		typeName = Environment.typeName,
		enumType = Datatypes.enumType,
		defaultProperty = s.defaultProperty,
		handlerErrors = s.handlerErrors,
		computed = s.computed,
		undeclaredWrites = s.undeclaredWrites,
		functionDoubles = s.functionDoubles,
		ui = s.ui,
	}
end

local function plain(options: Environment.Options?): Environment.Environment
	local settings: Environment.Options = options or {}
	settings.classes = { Widget = { super = "Instance", properties = { Count = 0 }, events = { "Pinged" } } }
	return Environment.create(settings)
end

return { bridge = bridge, interfaceClasses = interfaceClasses, plain = plain }
