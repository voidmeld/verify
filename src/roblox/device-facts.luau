--!strict

export type Shape = {
	viewport: { number },
	trim: { number }?,
	notch: { number },
	topbar: { number },
}
export type Profile = {
	orientation: string?,
	displaySize: "Small" | "Medium" | "Large",
	preferredInput: string,
	touch: boolean,
	keyboard: boolean,
	mouse: boolean,
	gamepad: boolean,
	tenFoot: boolean,
	shapes: { [string]: Shape },
}

local profiles: { [string]: Profile } = {
	generic_handheld_720 = {
		displaySize = "Small",
		preferredInput = "Gamepad",
		touch = false,
		keyboard = true,
		mouse = true,
		gamepad = true,
		tenFoot = false,
		shapes = {
			fixed = { viewport = { 1279, 720 }, trim = { 1, 0 }, notch = { 0, 0, 0, 0 }, topbar = { 164, 58 } },
		},
	},
	hd_1080 = {
		displaySize = "Medium",
		preferredInput = "KeyboardAndMouse",
		touch = false,
		keyboard = true,
		mouse = true,
		gamepad = false,
		tenFoot = false,
		shapes = {
			fixed = { viewport = { 1920, 1080 }, trim = { 0, 0 }, notch = { 0, 0, 0, 0 }, topbar = { 164, 58 } },
		},
	},
	iphone_14 = {
		orientation = "LandscapeLeft",
		displaySize = "Small",
		preferredInput = "Touch",
		touch = true,
		keyboard = false,
		mouse = false,
		gamepad = false,
		tenFoot = false,
		shapes = {
			LandscapeLeft = {
				viewport = { 749, 389 },
				trim = { 95, 1 },
				notch = { 47, 0, 47, 0 },
				topbar = { 164, 58 },
			},
			LandscapeRight = {
				viewport = { 749, 389 },
				trim = { 95, 1 },
				notch = { 47, 0, 47, 0 },
				topbar = { 164, 58 },
			},
			Portrait = { viewport = { 389, 762 }, notch = { 0, 47, 0, 34 }, topbar = { 164, 58 } },
		},
	},
	xbox = {
		displaySize = "Large",
		preferredInput = "Gamepad",
		touch = false,
		keyboard = false,
		mouse = false,
		gamepad = true,
		tenFoot = true,
		shapes = {
			fixed = { viewport = { 1920, 1080 }, trim = { 0, 0 }, notch = { 0, 0, 0, 0 }, topbar = { 164, 58 } },
		},
	},
}

return { engineVersion = "0.744.0.7441077", profiles = profiles }
