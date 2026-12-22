--!strict

local STUDS_PER_SECOND = 16

local function step(position: number, heading: number, seconds: number): number
	return position + heading * STUDS_PER_SECOND * seconds
end

local function brightness(index: number): number
	return (index * 5) % 256
end

return { step = step, brightness = brightness }
