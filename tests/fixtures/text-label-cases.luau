--!strict

export type Case = {
	family: string,
	weight: string?,
	size: number,
	text: string,
	width: number,
	height: number,
	wrapped: boolean?,
	rich: boolean?,
	truncate: string?,
	scaled: boolean?,
	largest: number?,
	factor: number?,
	spacing: number?,
	automatic: string?,
	flex: string?,
	service: boolean?,
}

local MODE = "Automatic transmission mode"
local FOX = "The quick brown fox jumps over the lazy dog"
local CONFIRM = "Confirm the selected driver and race details before continuing."
local WRAPPED = string.rep("Wrapped text ", 6)

local cases: { Case } = {}

for _, truncate in { "AtEnd", "SplitWord" } do
	for _, text in { MODE, "AAAAAAAAAA", "affluent waffle, To. AV " } do
		for width = 4, 200, 7 do
			table.insert(
				cases,
				{ family = "BuilderSans", size = 16, text = text, width = width, height = 20, truncate = truncate }
			)
		end
	end
	for width = 10, 160, 25 do
		for _, family in { "SourceSansPro", "Nunito", "LegacyArial", "RobotoMono" } do
			table.insert(
				cases,
				{ family = family, size = 14, text = MODE, width = width, height = 24, truncate = truncate }
			)
		end
	end
	for _, text in { MODE, FOX, CONFIRM } do
		for _, box in { { 100, 40 }, { 140, 40 }, { 180, 20 }, { 120, 60 }, { 200, 36 }, { 90, 200 } } do
			table.insert(cases, {
				family = "BuilderSans",
				size = 16,
				text = text,
				width = box[1],
				height = box[2],
				wrapped = true,
				truncate = truncate,
			})
		end
	end
end

for _, text in { "Score", MODE, "99" } do
	for _, wrapped in { false, true } do
		for _, box in { { 100, 30 }, { 200, 50 }, { 60, 60 }, { 300, 200 } } do
			for _, largest in { 0, 24 } do
				table.insert(cases, {
					family = "BuilderSans",
					size = 8,
					text = text,
					width = box[1],
					height = box[2],
					wrapped = wrapped,
					scaled = true,
					largest = if largest > 0 then largest else nil,
				})
			end
		end
	end
end

for _, row in { { 15.5, 1 }, { 14, 1.25 }, { 16, 1.5 }, { 14.6, 1 }, { 9, 0.75 } } do
	table.insert(cases, {
		family = "BuilderSans",
		size = row[1],
		factor = row[2],
		text = "Automatic transmission",
		width = 400,
		height = 40,
	})
end

for _, text in
	{
		"<u>Save changes</u>",
		"<s>Save</s> changes",
		'<font color="#FF0000">Save</font> changes',
		'<font transparency="0.5">Save</font> changes',
		'<stroke color="#000000" thickness="2">Save</stroke> changes',
		'<mark color="#FFFF00">Save</mark> changes',
		"<!--note-->Save changes",
		"Tom &amp; Jerry &lt;3 &gt; &quot;x&quot; &apos;y&apos;",
		"line one<br />line two",
		"<uc>Save</uc> changes",
		"<b>Save changes</b>",
		'<font weight="heavy">Save changes</font>',
	}
do
	table.insert(cases, { family = "BuilderSans", size = 18, text = text, width = 1000, height = 200, rich = true })
end

for _, rich in { false, true } do
	for _, size in { 7, 14, 18, 28 } do
		for _, width in { 40, 65, 90, 140 } do
			table.insert(cases, {
				family = "BuilderSans",
				size = size,
				text = if rich then "<u>Save all of these changes now</u>" else "Save all of these changes now",
				width = width,
				height = 400,
				wrapped = true,
				rich = rich,
			})
		end
	end
end

for _, face in { { family = "BuilderSans", size = 16 }, { family = "Nunito", size = 20 } } do
	for _, text in { "--", "---", "-.", ".-", "-,", "(-)", "->", " V", "V ", "  Yo" } do
		table.insert(cases, { family = face.family, size = face.size, text = text, width = 400, height = 40 })
	end
end

for _, weight in { "Regular", "Bold", "Heavy" } do
	for _, family in { "DoesNotExist", "SourceSansPro", "BuilderSans", "Fondamento", "Michroma" } do
		for _, width in { 40, 90 } do
			table.insert(cases, {
				family = family,
				weight = weight,
				size = 14,
				text = "Unknown family text ◉",
				width = width,
				height = 0,
				wrapped = true,
				automatic = "Y",
			})
		end
	end
end

for _, family in { "BuilderSans", "LegacyArial", "SourceSansPro" } do
	for _, spacing in { 1, 1.2, 2 } do
		for _, factor in { 0.5, 1, 2 } do
			table.insert(cases, {
				family = family,
				size = 14,
				text = WRAPPED,
				width = 100,
				height = 0,
				wrapped = true,
				automatic = "Y",
				spacing = spacing,
				factor = factor,
			})
		end
	end
	for _, width in { 60, 100, 170 } do
		for _, size in { 7, 14, 19 } do
			table.insert(
				cases,
				{ family = family, size = size, text = WRAPPED, width = width, height = 50, service = true }
			)
		end
	end
end

for _, flex in { "Fill", "Shrink", "Grow" } do
	table.insert(cases, {
		family = "BuilderSans",
		size = 16,
		text = FOX .. " and keeps running far away",
		width = 100,
		height = 0,
		wrapped = true,
		automatic = "Y",
		flex = flex,
	})
end

return cases
