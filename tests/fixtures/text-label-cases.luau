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
	bounds: boolean?,
	copies: number?,
	smallest: number?,
	within: { number }?,
	canvas: { number }?,
	offset: { number }?,
	anchor: { number }?,
	outset: number?,
}

local MODE = "Automatic transmission mode"
local FOX = "The quick brown fox jumps over the lazy dog"
local CONFIRM = "Confirm the selected driver and race details before continuing."
local WRAPPED = string.rep("Wrapped text ", 6)

local cases: { Case } = {}

for _, truncate in { "AtEnd", "SplitWord" } do
	for _, text in { MODE, "AAAAAAAAAA", "affluent waffle, To. AV " } do
		for _, width in { 2, 14, 26, 40, 55, 70, 85, 100, 115, 130, 160, 175, 190, 205 } do
			table.insert(
				cases,
				{ family = "BuilderSans", size = 16, text = text, width = width, height = 20, truncate = truncate }
			)
		end
	end
	for _, width in { 15, 45, 75, 105, 155 } do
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

local SENTENCES = {
	"Yes — save  the affluent office’s waffles, “Tom” & re-roll 1,250 AV ",
	"To. fly on-off (maybe) A/B What? difficult Way 100% e.g. ready",
	"速度制限 AV 設定画面 Type → ★★★ next",
	"one two\nthree affluent four\nfive",
}

for _, face in
	{
		{ family = "BuilderSans", size = 16, widths = { 29, 118, 207, 333 } },
		{ family = "Nunito", size = 21, widths = { 29, 84, 118, 207, 333 } },
		{ family = "SourceSansPro", size = 13, widths = { 38, 84, 118, 207, 333 } },
		{ family = "Michroma", size = 18, widths = { 52, 84, 118, 207, 333 } },
	}
do
	for _, text in SENTENCES do
		for _, width in face.widths do
			for _, truncate in { "None", "AtEnd", "SplitWord" } do
				for _, wrapped in { false, true } do
					for _, height in if wrapped then { 30, 64, 97 } else { 90 } do
						local refused = width == 29 and height == 64 and truncate ~= "None" and text == SENTENCES[3]
						if refused and face.family == "BuilderSans" then
							continue
						end
						table.insert(cases, {
							family = face.family,
							size = face.size,
							text = text,
							width = width,
							height = height,
							wrapped = wrapped,
							truncate = truncate,
						})
					end
				end
			end
		end
	end
end

for _, text in { "Hi world", "A  B  C", "Hi world ", " Hi world", "one two three", "a  b c   d" } do
	for width = 6, 78 do
		table.insert(cases, { family = "BuilderSans", size = 14, text = text, width = width, height = 40 })
	end
end

for _, text in { SENTENCES[4], "one\n\ntwo ", "affluent\n" } do
	for _, truncate in { "None", "AtEnd", "SplitWord" } do
		for _, rich in { false, true } do
			for _, width in { 40, 300 } do
				for _, height in { 8, 20, 40, 60 } do
					if rich and truncate ~= "None" and height < 40 and text ~= SENTENCES[4] then
						continue
					end
					table.insert(cases, {
						family = "BuilderSans",
						size = 16,
						text = text,
						width = width,
						height = height,
						truncate = truncate,
						rich = rich,
					})
				end
			end
		end
	end
end

for _, text in { SENTENCES[1], SENTENCES[4] } do
	for _, width in { 61, 118, 207 } do
		for _, truncate in { "None", "AtEnd", "SplitWord" } do
			for _, wrapped in { false, true } do
				local cut = wrapped and truncate ~= "None"
				if cut and text ~= SENTENCES[4] then
					continue
				end
				table.insert(cases, {
					family = "BuilderSans",
					size = 16,
					text = `<b>{(string.gsub(text, "&", "&amp;"))}</b>`,
					width = width,
					height = if cut then 200 else 40,
					rich = true,
					wrapped = wrapped,
					truncate = truncate,
				})
			end
		end
	end
	for _, box in { { 61, 40 }, { 118, 90 }, { 207, 30 }, { 20, 10 } } do
		for _, automatic in { "None", "X", "Y", "XY" } do
			for _, scaled in { false, true } do
				table.insert(cases, {
					family = "BuilderSans",
					size = 16,
					text = text,
					width = box[1],
					height = box[2],
					wrapped = true,
					scaled = scaled,
					automatic = automatic,
				})
			end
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

local FACES: { { family: string, weight: string? } } = {
	{ family = "BuilderSans" },
	{ family = "Nunito", weight = "Bold" },
	{ family = "SourceSansPro", weight = "Heavy" },
	{ family = "GothamSSm", weight = "Medium" },
}
local function bounds(text: string, size: number, width: number, copies: number?)
	for _, face in FACES do
		table.insert(cases, {
			family = face.family,
			weight = face.weight,
			size = size,
			text = text,
			width = width,
			height = 0,
			bounds = true,
			copies = copies,
		})
	end
end
for _, size in { 0, 0.4, 0.5, 1.9, 14.4, 14.5, 14.99, 99.6, 100.5, 101, 250 } do
	bounds("Hello AV world", size, 0)
	bounds("Hello AV world", size, 60)
end
for _, width in { -5, 0.4, 13.5, 33.3, 59.9 } do
	bounds("Hello AV world", 14, width)
end
for _, text in
	{
		"\nHi",
		"\n\nHi there",
		"Hi\n\n\nthere",
		"Hi\n\n",
		"To \nAV Way",
		"To  \n  “Way”",
		"  \n  ",
		"office \n\nA×B é ñ ü ß ö",
	}
do
	for _, width in { 0, 14, 57, 120 } do
		bounds(text, 14, width)
	end
end
for _, width in { 0, 100, 333 } do
	bounds("Hello world, ", 14, width, 30)
	bounds("Hello world, ", 14, width, 200)
end

local function scaled(within: { number }, more: Case)
	for _, text in { FOX, "Ready", "one two \nthree four" } do
		for _, automatic in { "None", "X", "Y", "XY" } do
			for _, box in { { 90, 30 }, { 40, 9 } } do
				local case = table.clone(more)
				case.text, case.automatic, case.within = text, automatic, within
				case.width, case.height, case.wrapped, case.scaled = box[1], box[2], true, true
				table.insert(cases, case)
			end
		end
	end
end
local BASE: Case = { family = "BuilderSans", size = 16, text = "", width = 0, height = 0 }
local function based(change: (Case) -> ()): Case
	local case = table.clone(BASE)
	change(case)
	return case
end
scaled({ 500, 300 }, BASE)
scaled(
	{ 500, 300 },
	based(function(case)
		case.offset = { 100, 50 }
	end)
)
scaled(
	{ 500, 300 },
	based(function(case)
		case.offset, case.anchor = { 100, 50 }, { 0.5, 0.5 }
	end)
)
scaled(
	{ 500, 300 },
	based(function(case)
		case.offset, case.anchor = { 500, 300 }, { 1, 1 }
	end)
)
scaled(
	{ 500, 300 },
	based(function(case)
		case.canvas = { 900, 700 }
	end)
)
scaled(
	{ 500, 300 },
	based(function(case)
		case.outset = 20
	end)
)
scaled(
	{ 200, 100 },
	based(function(case)
		case.smallest, case.largest = 2, 30
	end)
)
for box = 1, 6 do
	table.insert(cases, {
		family = "BuilderSans",
		size = 16,
		text = "Ready",
		width = 300,
		height = box,
		wrapped = true,
		scaled = true,
	})
end

return cases
