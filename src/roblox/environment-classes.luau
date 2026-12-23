--!strict
local D = require "./datatypes"
local Types = require "./environment-types"

local u0, u2, v2, c1 = D.UDim.new(0, 0), D.UDim2.new(0, 0, 0, 0), D.Vector2.new(0, 0), D.Color3.new(1, 1, 1)
local txt: { [string]: unknown } = { Text = "" }
local img: { [string]: unknown } = { Image = "" }
local classes: { [string]: Types.ClassSpec } = {
	Attachment = { super = "Instance", properties = { CFrame = D.CFrame.identity, Position = D.Vector3.zero } },
	ProximityPrompt = {
		super = "Instance",
		properties = {
			Enabled = true,
			RequiresLineOfSight = true,
			HoldDuration = 0,
			MaxActivationDistance = 10,
			KeyboardKeyCode = D.Enum.KeyCode.E,
			GamepadKeyCode = D.Enum.KeyCode.ButtonX,
		},
	},
	Object = { creatable = false },
	Instance = { super = "Object", creatable = false },
	Folder = { super = "Instance" },
	TextChannel = { super = "Instance", access = { ShouldDeliverCallback = "callback" } },
	TextChatService = { super = "Instance", creatable = false, access = { OnIncomingMessage = "callback" } },
	BindableFunction = { super = "Instance", access = { OnInvoke = "callback" }, methods = { Invoke = true } },
	RemoteFunction = {
		super = "Instance",
		access = { OnServerInvoke = "callback", OnClientInvoke = "callback" },
		methods = { InvokeServer = true, InvokeClient = true },
	},
	Model = { super = "Instance", properties = { PrimaryPart = false } },
	Configuration = { super = "Instance" },
	BasePart = {
		super = "Instance",
		creatable = false,
		properties = { Transparency = 0, Anchored = false, CanCollide = true },
		events = { "Touched", "TouchEnded" },
	},
	Part = { super = "BasePart" },
	MeshPart = { super = "BasePart" },
	GuiObject = {
		super = "Instance",
		creatable = false,
		properties = {
			Visible = true,
			BackgroundTransparency = 0,
			BackgroundColor3 = c1,
			LayoutOrder = 0,
			ZIndex = 1,
			Size = u2,
			Position = u2,
			AnchorPoint = v2,
			Active = false,
			ClipsDescendants = false,
		},
		events = { "InputBegan", "InputChanged", "InputEnded", "MouseEnter", "MouseLeave", "MouseMoved" },
	},
	Frame = { super = "GuiObject" },
	CanvasGroup = { super = "GuiObject", properties = { GroupTransparency = 0 } },
	ScrollingFrame = {
		super = "GuiObject",
		properties = { CanvasSize = u2, CanvasPosition = v2, ScrollingEnabled = true, ScrollBarThickness = 12 },
		methods = { GetScrollVelocity = true, ResetScrollVelocity = true },
	},
	TextBox = {
		super = "GuiObject",
		properties = { Text = "", PlaceholderText = "", ClearTextOnFocus = true },
		events = { "Focused", "FocusLost" },
	},
	UIListLayout = { super = "Instance", properties = { Padding = u0, SortOrder = false, FillDirection = false } },
	UIPadding = {
		super = "Instance",
		properties = { PaddingLeft = u0, PaddingRight = u0, PaddingTop = u0, PaddingBottom = u0 },
	},
	TextLabel = { super = "GuiObject", properties = txt },
	TextButton = {
		super = "GuiObject",
		properties = txt,
		events = { "Activated", "MouseButton1Click", "MouseButton1Down", "MouseButton1Up" },
	},
	ImageLabel = { super = "GuiObject", properties = img },
	ImageButton = { super = "GuiObject", properties = img, events = { "Activated", "MouseButton1Click" } },
	ScreenGui = { super = "Instance", properties = { Enabled = true } },
	Humanoid = { super = "Instance", properties = { Health = 100, MaxHealth = 100 } },
	Animation = { super = "Instance", properties = { AnimationId = "" } },
	AnimationTrack = {
		super = "Instance",
		properties = { Animation = false, IsPlaying = false, Speed = 1, Weight = 1, TimePosition = 0, Looped = false },
		events = { "Stopped", "Ended", "DidLoop", "KeyframeReached" },
	},
}
return table.freeze(classes)
