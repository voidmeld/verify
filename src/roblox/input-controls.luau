--!strict

local BUTTONS: { [string]: string } = {
	Two = "DPadLeft",
	Three = "DPadDown",
	Four = "DPadRight",
	Seven = "ButtonY",
	Eight = "ButtonX",
	Nine = "ButtonA",
	Zero = "ButtonB",
	Q = "ButtonSelect",
	R = "ButtonL1",
	O = "ButtonR1",
	E = "ButtonL2",
	P = "ButtonR2",
	F = "ButtonL3",
	H = "ButtonR3",
}
local STICK_AXES: { [string]: string } = {
	W = "Thumbstick1",
	A = "Thumbstick1",
	S = "Thumbstick1",
	D = "Thumbstick1",
	I = "Thumbstick2",
	J = "Thumbstick2",
	K = "Thumbstick2",
	L = "Thumbstick2",
}
local CONTROLS = {
	"ButtonStart",
	"ButtonA",
	"ButtonSelect",
	"ButtonB",
	"ButtonX",
	"ButtonY",
	"ButtonL1",
	"ButtonR1",
	"ButtonL2",
	"ButtonR2",
	"ButtonL3",
	"ButtonUp",
	"ButtonR3",
	"ButtonLeft",
	"DPadUp",
	"DPadDown",
	"DPadLeft",
	"DPadRight",
	"Thumbstick1",
	"Thumbstick2",
	"ButtonCenter",
	"ButtonBack",
	"ButtonDown",
	"ButtonRight",
}

local STICKS: { [string]: boolean } = { Thumbstick1 = true, Thumbstick2 = true }
local TRIGGERS: { [string]: boolean } = { ButtonL2 = true, ButtonR2 = true }
local STICK_KEYS: { [string]: { right: string, left: string, up: string, down: string } } = {
	Thumbstick1 = { right = "D", left = "A", up = "W", down = "S" },
	Thumbstick2 = { right = "L", left = "J", up = "I", down = "K" },
}
local BUTTON_KEYS: { [string]: string } = {}
for key, control in BUTTONS do
	BUTTON_KEYS[control] = key
end

return table.freeze {
	BUTTONS = BUTTONS,
	STICK_AXES = STICK_AXES,
	CONTROLS = CONTROLS,
	STICKS = STICKS,
	TRIGGERS = TRIGGERS,
	STICK_KEYS = STICK_KEYS,
	BUTTON_KEYS = BUTTON_KEYS,
}
