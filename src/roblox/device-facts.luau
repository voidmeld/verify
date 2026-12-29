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

local function shape(viewport: { number }, trim: { number }?, notch: { number }, topbar: { number }): Shape
	return { viewport = viewport, trim = trim, notch = notch, topbar = topbar }
end

local function plain(width: number, height: number): Shape
	return shape({ width, height }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 })
end

local function profile(
	orientation: string?,
	displaySize: "Small" | "Medium" | "Large",
	preferredInput: string,
	flags: string,
	shapes: { [string]: Shape }
): Profile
	local on: { [string]: boolean } = {}
	for flag in string.gmatch(flags, "%a+") do
		on[flag] = true
	end
	return {
		orientation = orientation,
		displaySize = displaySize,
		preferredInput = preferredInput,
		touch = on.touch == true,
		keyboard = on.keyboard == true,
		mouse = on.mouse == true,
		gamepad = on.gamepad == true,
		tenFoot = on.tenFoot == true,
		shapes = shapes,
	}
end

local function handset(displaySize: "Small" | "Medium" | "Large", landscape: Shape, portrait: Shape): Profile
	local shapes = { LandscapeLeft = landscape, LandscapeRight = landscape, Portrait = portrait }
	return profile("Portrait", displaySize, "Touch", "touch", shapes)
end

local function still(displaySize: "Small" | "Medium" | "Large", input: string, flags: string, fixed: Shape): Profile
	return profile(nil, displaySize, input, flags, { fixed = fixed })
end

local profiles: { [string]: Profile } = {
	amazon_fire_hd10_2023 = handset("Small", plain(960, 600), plain(600, 960)),
	android_tv_1080 = profile(
		"LandscapeRight",
		"Large",
		"Gamepad",
		"touch gamepad",
		{
			LandscapeLeft = shape({ 1728, 972 }, { 192, 108 }, { 96, 54, 96, 54 }, { 164, 58 }),
			LandscapeRight = shape({ 1728, 972 }, { 192, 108 }, { 96, 54, 96, 54 }, { 164, 58 }),
			Portrait = plain(1080, 1920),
		}
	),
	average_macbook = still("Medium", "KeyboardAndMouse", "keyboard mouse", plain(1440, 900)),
	average_windows = still("Medium", "KeyboardAndMouse", "keyboard mouse", plain(1366, 768)),
	generic_handheld_1080 = still("Small", "Gamepad", "touch keyboard mouse gamepad", plain(1920, 1080)),
	generic_handheld_720 = still("Small", "Gamepad", "touch keyboard mouse gamepad", plain(1280, 720)),
	hd_1080 = still("Medium", "KeyboardAndMouse", "keyboard mouse", plain(1920, 1080)),
	hd_720 = still("Medium", "KeyboardAndMouse", "keyboard mouse", plain(1280, 720)),
	ipad_10th_generation = handset("Medium", plain(1180, 820), plain(820, 1180)),
	ipad_6th_generation = handset("Small", plain(1024, 768), plain(768, 1024)),
	ipad_8th_generation = handset("Small", plain(1080, 810), plain(810, 1080)),
	ipad_9th_generation = handset("Small", plain(1080, 810), plain(810, 1080)),
	ipad_a16 = handset("Medium", plain(1180, 820), plain(820, 1180)),
	ipad_air_5th_generation = handset("Medium", plain(1180, 820), plain(820, 1180)),
	ipad_pro_M4_11in = handset("Medium", plain(1210, 834), plain(834, 1210)),
	ipad_pro_M5_13in = handset("Medium", plain(1376, 1032), plain(1032, 1376)),
	iphone_11 = handset(
		"Small",
		shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 414, 815 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	iphone_13 = handset(
		"Small",
		shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	iphone_13_pro = handset(
		"Small",
		shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	iphone_13_pro_max = handset(
		"Small",
		shape({ 832, 428 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 428, 845 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	iphone_14 = handset(
		"Small",
		shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	iphone_16 = handset(
		"Small",
		shape({ 734, 393 }, { 118, 0 }, { 59, 0, 59, 0 }, { 164, 58 }),
		shape({ 393, 759 }, { 0, 93 }, { 0, 59, 0, 34 }, { 164, 58 })
	),
	iphone_16_pro = handset(
		"Small",
		shape({ 750, 402 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		shape({ 402, 778 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 })
	),
	iphone_16_pro_max = handset(
		"Small",
		shape({ 832, 440 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		shape({ 440, 860 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 })
	),
	iphone_17_pro = handset(
		"Small",
		shape({ 750, 382 }, { 124, 20 }, { 62, 20, 62, 0 }, { 164, 58 }),
		shape({ 402, 778 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 })
	),
	iphone_6_Plus = handset("Small", plain(736, 414), plain(414, 736)),
	iphone_7 = handset("Small", plain(667, 375), plain(375, 667)),
	iphone_XR = handset(
		"Small",
		shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		shape({ 414, 815 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	ps4 = still("Large", "Gamepad", "gamepad tenFoot", plain(1920, 1080)),
	ps5 = still("Large", "Gamepad", "gamepad tenFoot", plain(1920, 1080)),
	samsung_galaxy_a06 = handset(
		"Small",
		shape({ 706, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		shape({ 360, 719 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	samsung_galaxy_a16 = handset(
		"Small",
		shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		shape({ 360, 699 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	samsung_galaxy_s22_ultra = handset(
		"Small",
		shape({ 678, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		shape({ 360, 691 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 })
	),
	samsung_galaxy_s25_ultra = handset(
		"Small",
		shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		shape({ 360, 739 }, { 0, 41 }, { 0, 7, 0, 34 }, { 164, 58 })
	),
	samsung_galaxy_tab_S11 = handset("Medium", plain(1280, 800), plain(800, 1280)),
	samsung_galaxy_tab_a8 = handset("Medium", plain(960, 600), plain(600, 960)),
	samsung_galaxy_tab_a9 = handset("Small", plain(1340, 800), plain(800, 1340)),
	["samsung_galaxy_tab_a9+"] = handset("Medium", plain(960, 600), plain(600, 960)),
	vga = still("Small", "KeyboardAndMouse", "keyboard mouse", plain(640, 480)),
	xbox = still("Large", "Gamepad", "gamepad tenFoot", plain(1920, 1080)),
	xiaomi_redmi_pad_se = handset("Medium", plain(960, 600), plain(600, 960)),
}

return { engineVersion = "0.751.0.7511598", profiles = profiles }
