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

local profiles: { [string]: Profile } = {
	amazon_fire_hd10_2023 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 600, 960 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	android_tv_1080 = profile("LandscapeRight", "Large", "Gamepad", "touch gamepad", {
		LandscapeLeft = shape({ 1728, 972 }, { 192, 108 }, { 96, 54, 96, 54 }, { 164, 58 }),
		LandscapeRight = shape({ 1728, 972 }, { 192, 108 }, { 96, 54, 96, 54 }, { 164, 58 }),
		Portrait = shape({ 1080, 1920 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	average_macbook = profile(nil, "Medium", "KeyboardAndMouse", "keyboard mouse", {
		fixed = shape({ 1440, 900 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	average_windows = profile(nil, "Medium", "KeyboardAndMouse", "keyboard mouse", {
		fixed = shape({ 1366, 768 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	generic_handheld_1080 = profile(nil, "Small", "Gamepad", "touch keyboard mouse gamepad", {
		fixed = shape({ 1920, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	generic_handheld_720 = profile(nil, "Small", "Gamepad", "touch keyboard mouse gamepad", {
		fixed = shape({ 1280, 720 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	hd_1080 = profile(nil, "Medium", "KeyboardAndMouse", "keyboard mouse", {
		fixed = shape({ 1920, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	hd_720 = profile(nil, "Medium", "KeyboardAndMouse", "keyboard mouse", {
		fixed = shape({ 1280, 720 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_10th_generation = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 820, 1180 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_6th_generation = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 1024, 768 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1024, 768 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 768, 1024 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_8th_generation = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 1080, 810 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1080, 810 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 810, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_9th_generation = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 1080, 810 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1080, 810 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 810, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_a16 = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 820, 1180 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_air_5th_generation = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1180, 820 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 820, 1180 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_pro_M4_11in = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1210, 834 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1210, 834 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 834, 1210 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ipad_pro_M5_13in = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1376, 1032 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1376, 1032 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 1032, 1376 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	iphone_11 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 414, 815 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	iphone_13 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	iphone_13_pro = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	iphone_13_pro_max = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 832, 428 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 832, 428 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 428, 845 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	iphone_14 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 750, 390 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 390, 763 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	iphone_16 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 734, 393 }, { 118, 0 }, { 59, 0, 59, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 734, 393 }, { 118, 0 }, { 59, 0, 59, 0 }, { 164, 58 }),
		Portrait = shape({ 393, 759 }, { 0, 93 }, { 0, 59, 0, 34 }, { 164, 58 }),
	}),
	iphone_16_pro = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 750, 402 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 750, 402 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		Portrait = shape({ 402, 778 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 }),
	}),
	iphone_16_pro_max = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 832, 440 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 832, 440 }, { 124, 0 }, { 62, 0, 62, 0 }, { 164, 58 }),
		Portrait = shape({ 440, 860 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 }),
	}),
	iphone_17_pro = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 750, 382 }, { 124, 20 }, { 62, 20, 62, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 750, 382 }, { 124, 20 }, { 62, 20, 62, 0 }, { 164, 58 }),
		Portrait = shape({ 402, 778 }, { 0, 96 }, { 0, 62, 0, 34 }, { 164, 58 }),
	}),
	iphone_6_Plus = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 736, 414 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 736, 414 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 414, 736 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	iphone_7 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 667, 375 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 667, 375 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 375, 667 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	iphone_XR = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 802, 414 }, { 94, 0 }, { 47, 0, 47, 0 }, { 164, 58 }),
		Portrait = shape({ 414, 815 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	ps4 = profile(nil, "Large", "Gamepad", "gamepad tenFoot", {
		fixed = shape({ 1920, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	ps5 = profile(nil, "Large", "Gamepad", "gamepad tenFoot", {
		fixed = shape({ 1920, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	samsung_galaxy_a06 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 706, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		LandscapeRight = shape({ 706, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		Portrait = shape({ 360, 719 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	samsung_galaxy_a16 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		LandscapeRight = shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		Portrait = shape({ 360, 699 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	samsung_galaxy_s22_ultra = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 678, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		LandscapeRight = shape({ 678, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		Portrait = shape({ 360, 691 }, { 0, 81 }, { 0, 47, 0, 34 }, { 164, 58 }),
	}),
	samsung_galaxy_s25_ultra = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		LandscapeRight = shape({ 686, 339 }, { 94, 21 }, { 47, 0, 47, 21 }, { 164, 58 }),
		Portrait = shape({ 360, 739 }, { 0, 41 }, { 0, 7, 0, 34 }, { 164, 58 }),
	}),
	samsung_galaxy_tab_S11 = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 1280, 800 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1280, 800 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 800, 1280 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	samsung_galaxy_tab_a8 = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 600, 960 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	samsung_galaxy_tab_a9 = profile("Portrait", "Small", "Touch", "touch", {
		LandscapeLeft = shape({ 1340, 800 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 1340, 800 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 800, 1340 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	["samsung_galaxy_tab_a9+"] = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 600, 960 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	vga = profile(nil, "Small", "KeyboardAndMouse", "keyboard mouse", {
		fixed = shape({ 640, 480 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	xbox = profile(nil, "Large", "Gamepad", "gamepad tenFoot", {
		fixed = shape({ 1920, 1080 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
	xiaomi_redmi_pad_se = profile("Portrait", "Medium", "Touch", "touch", {
		LandscapeLeft = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		LandscapeRight = shape({ 960, 600 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
		Portrait = shape({ 600, 960 }, { 0, 0 }, { 0, 0, 0, 0 }, { 164, 58 }),
	}),
}

return { engineVersion = "0.751.0.7511598", profiles = profiles }
