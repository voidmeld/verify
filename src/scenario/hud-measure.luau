--!strict

local ControlTarget = require "../core/control-target"

export type Rect = ControlTarget.Rect
export type Element = {
	read name: string,
	read rect: Rect,
	read parent: string?,
	read interactive: boolean?,
	read paints: boolean?,
	read textSize: number?,
	read textFits: boolean?,
}
export type Layout = { read screen: Rect, read safe: Rect?, read keepClear: Rect?, read elements: { Element } }
export type Options = { read touch: boolean? }
export type Pair = { first: string, second: string, value: number }
export type Reading = {
	series: { [string]: { number } },
	overlaps: { Pair },
	closest: Pair?,
	outside: { string },
	truncated: { string },
}

local function overlap(first: Rect, second: Rect): number
	local width = math.min(first.x + first.width, second.x + second.width) - math.max(first.x, second.x)
	local height = math.min(first.y + first.height, second.y + second.height) - math.max(first.y, second.y)
	return math.max(0, math.min(width, height))
end

local function overlapArea(first: Rect, second: Rect): number
	local width = math.min(first.x + first.width, second.x + second.width) - math.max(first.x, second.x)
	local height = math.min(first.y + first.height, second.y + second.height) - math.max(first.y, second.y)
	return if width > 0 and height > 0 then width * height else 0
end

local function margin(inner: Rect, outer: Rect): number
	return math.min(
		inner.x - outer.x,
		inner.y - outer.y,
		outer.x + outer.width - inner.x - inner.width,
		outer.y + outer.height - inner.y - inner.height
	)
end

local function gap(first: Rect, second: Rect): number
	return math.max(
		second.x - first.x - first.width,
		first.x - second.x - second.width,
		second.y - first.y - first.height,
		first.y - second.y - second.height
	)
end

local function truncated(text: string, fits: boolean): boolean
	return not fits or string.find(text, "…", 1, true) ~= nil or string.find(text, "...", 1, true) ~= nil
end

local function measure(layout: Layout, options: Options?): Reading
	local touch = options == nil or options.touch ~= false
	local safe = layout.safe or layout.screen
	local parents: { [string]: string? } = {}
	for _, element in layout.elements do
		assert(element.name ~= "" and parents[element.name] == nil, "HUD elements need distinct, nonempty names")
		parents[element.name] = element.parent or ""
	end
	local function within(child: string, ancestor: string): boolean
		local at, hops = parents[child], 0
		while at ~= nil and at ~= "" do
			if at == ancestor then
				return true
			end
			hops += 1
			assert(hops <= #layout.elements, "HUD element parents form a cycle at " .. child)
			at = parents[at]
		end
		return false
	end
	local series: { [string]: { number } } = {
		hud_safe_margin_px = {},
		hud_keep_clear_px = {},
		hud_overlap_px = {},
		hud_text_px = {},
		touch_target_px = {},
		touch_gap_px = {},
	}
	local reading: Reading = { series = series, overlaps = {}, closest = nil, outside = {}, truncated = {} }
	local function record(name: string, value: number)
		table.insert(series[name], value)
	end
	for index, element in layout.elements do
		local rect = element.rect
		assert(rect.width >= 0 and rect.height >= 0, element.name .. " has a negative size")
		local inset = margin(rect, safe)
		record("hud_safe_margin_px", inset)
		if inset < 0 then
			table.insert(reading.outside, element.name)
		end
		if layout.keepClear ~= nil then
			record("hud_keep_clear_px", overlap(rect, layout.keepClear))
		end
		if element.textSize ~= nil then
			record("hud_text_px", element.textSize)
		end
		if element.textFits == false then
			table.insert(reading.truncated, element.name)
		end
		if touch and element.interactive == true then
			record("touch_target_px", math.min(rect.width, rect.height))
		end
		for other = index + 1, #layout.elements do
			local next = layout.elements[other]
			if within(element.name, next.name) or within(next.name, element.name) then
				continue
			end
			if element.paints ~= false and next.paints ~= false then
				local shared = overlap(rect, next.rect)
				record("hud_overlap_px", shared)
				if shared > 0 then
					table.insert(reading.overlaps, { first = element.name, second = next.name, value = shared })
				end
			end
			if touch and element.interactive == true and next.interactive == true then
				local apart = gap(rect, next.rect)
				record("touch_gap_px", apart)
				if reading.closest == nil or apart < reading.closest.value then
					reading.closest = { first = element.name, second = next.name, value = apart }
				end
			end
		end
	end
	table.sort(reading.overlaps, function(a: Pair, b: Pair): boolean
		if a.value ~= b.value then
			return a.value > b.value
		end
		return if a.first ~= b.first then a.first < b.first else a.second < b.second
	end)
	return reading
end

return table.freeze {
	overlap = overlap,
	overlapArea = overlapArea,
	margin = margin,
	gap = gap,
	truncated = truncated,
	measure = measure,
}
