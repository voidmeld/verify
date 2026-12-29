--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws = Brief.throws
local it, expect = Test.it, Test.expect
local Lute = require "../src/lute"
local UF = require "./lib/ui-fixture"
local textService, familyUrl = UF.textSvc, UF.fontUrl
local call = Lute.chunk.load "local service, member = ...; return service[member](service, select(3, ...))"
local xComponent = Lute.chunk.load "local vector = ...; return vector.X"

it("default, Latin, Japanese, symbol and LegacyArial text measurements use captured native facts", function(own)
	local _, library, params, service = textService(own, "BuilderSans", 14, 100)
	params.Text = "Hello world"
	expect(call(service, "GetTextBoundsAsync", params)):toEqual(library.Vector2.new(60, 14))
	expect(call(service, "GetTextSize", "Hello world", 14, library.Enum.Font.BuilderSans, library.Vector2.new(100, 0))):toEqual(
		library.Vector2.new(60, 14)
	)
	params.Width = 40
	expect(call(service, "GetTextBoundsAsync", params)):toEqual(library.Vector2.new(30, 28))
	params.Text, params.Width = "Office staff affiliation", 0
	local previous = call(service, "GetTextBoundsAsync", params)
	params.Size = 28
	expect(call(service, "GetTextBoundsAsync", params) == previous):toBe(false)

	params.Size = 14
	for _, row in
		{
			{ text = "þṽĥ", width = 0, x = 20, y = 14 },
			{ text = "þṽĥ", width = 40, x = 20, y = 14 },
			{ text = "東京", width = 0, x = 20, y = 14 },
			{ text = "東京", width = 40, x = 20, y = 14 },
			{ text = "速度制限標識と設定画面", width = 0, x = 112, y = 14 },
			{ text = "速度制限標識と設定画面", width = 40, x = 40, y = 56 },
			{ text = "速度制限標識と設定画面", width = 100, x = 91, y = 28 },
		}
	do
		params.Text, params.Width = row.text, row.width
		expect(call(service, "GetTextBoundsAsync", params)):toEqual(library.Vector2.new(row.x, row.y))
	end

	params.Font, params.Width = library.Font.new(familyUrl "BuilderSans", library.Enum.FontWeight.Medium), 0
	for _, sample in { { "◉", 11 }, { "⇧", 10 }, { "≡", 8 }, { "M≡", 18 } } do
		params.Text = sample[1]
		expect(call(service, "GetTextBoundsAsync", params)):toEqual(library.Vector2.new(sample[2], 14))
	end

	params.Font = library.Font.new(familyUrl "LegacyArial")
	for _, entry in { { "A", 13 }, { " A", 18 }, { "H A", 31 }, { "K2A", 36 } } do
		params.Text = entry[1]
		expect(call(service, "GetTextBoundsAsync", params)):toEqual(library.Vector2.new(entry[2], 21))
	end
	expect(
		call(
			service,
			"GetTextSize",
			string.rep("Wrapped text ", 6),
			14,
			library.Enum.Font.Legacy,
			library.Vector2.new(100, 50)
		)
	):toEqual(library.Vector2.new(78, 42))
end)

it("captured control symbols measure across every fixture face and size", function(own)
	local _, library, params, service = textService(own)
	local glyphs = {
		"·",
		"×",
		"—",
		"→",
		"≡",
		"■",
		"□",
		"▢",
		"▣",
		"▲",
		"▶",
		"▸",
		"▾",
		"◆",
		"◇",
		"◉",
		"○",
		"◎",
		"●",
		"◩",
		"☰",
		"⚡",
		"⛓",
		"⬡",
		"〜",
		"⇧",
		"⌘",
		"⌫",
	}
	local allWeights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" }
	for _, face in
		{
			{ family = "BuilderSans", weights = allWeights },
			{ family = "Fondamento", weights = allWeights },
			{ family = "GothamSSm", weights = { "Medium", "Bold" } },
			{ family = "Guru", weights = { "Regular" } },
			{ family = "LegacyArial", weights = { "Regular" } },
			{ family = "Michroma", weights = allWeights },
			{ family = "Nunito", weights = { "Regular", "Medium", "SemiBold", "Bold" } },
			{ family = "RobotoMono", weights = { "Regular" } },
			{ family = "SourceSansPro", weights = { "Regular", "SemiBold", "Bold", "Heavy" } },
		}
	do
		for _, weight in face.weights do
			params.Font = library.Font.new(familyUrl(face.family), library.Enum.FontWeight[weight])
			for size = 1, 100 do
				params.Size = size
				for _, glyph in glyphs do
					params.Text = glyph
					local width = xComponent(call(service, "GetTextBoundsAsync", params))
					assert(type(width) == "number" and width >= 0)
				end
			end
		end
	end
end)

it("RobotoMono metrics, symbol fallback widths and unsupported Unicode/shaping behave accurately", function(own)
	local _, library, params, service = textService(own, "RobotoMono")
	for size = 1, 100 do
		params.Size = size
		for _, text in { "return Color3.fromRGB(13, 153, 255)", "-120.5", "#0D99FF", "0, 3, 0" } do
			params.Text = text
			local width = xComponent(call(service, "GetTextBoundsAsync", params))
			assert(type(width) == "number" and width > 0)
		end
		params.Text = "iiii"
		local narrow = call(service, "GetTextBoundsAsync", params)
		params.Text = "WWWW"
		expect(call(service, "GetTextBoundsAsync", params)):toEqual(narrow)
	end
	params.Text = "Hello world"
	for _, sample in { { 1, 10 }, { 14, 75 }, { 15, 80 }, { 100, 505 } } do
		params.Size = sample[1]
		local expected = library.Vector2.new(sample[2], sample[1])
		expect(call(service, "GetTextBoundsAsync", params)):toEqual(expected)
		expect(
			call(
				service,
				"GetTextSize",
				params.Text,
				sample[1],
				library.Enum.Font.RobotoMono,
				library.Vector2.new(0, 0)
			)
		):toEqual(expected)
	end
	params.Size = 15
	for _, text in { utf8.char(0x1F984), "A" .. utf8.char(0x1F984) .. "V" } do
		params.Text = text
		throws("unsupported_text_metrics", call, service, "GetTextBoundsAsync", params)
	end
	params.Text = "return 42"
	for _, font in
		{
			library.Font.new(familyUrl "RobotoMono", library.Enum.FontWeight.Bold),
			library.Font.new(familyUrl "RobotoMono", library.Enum.FontWeight.Regular, library.Enum.FontStyle.Italic),
			library.Font.new(familyUrl "Unknown"),
		}
	do
		params.Font = font
		throws("unsupported_text_metrics", call, service, "GetTextBoundsAsync", params)
	end

	local function measured(family: string, weight: string, text: string, size: number)
		params.Font, params.Text, params.Size, params.Width =
			library.Font.new(familyUrl(family), library.Enum.FontWeight[weight]), text, size, 0
		return call(service, "GetTextBoundsAsync", params)
	end
	for _, weight in { "SemiBold", "Bold" } do
		for _, text in { "→", "■", "▲", "▶", "◆", "◉" } do
			for _, size in { 4, 11, 14, 55, 61, 100 } do
				local expected = measured("SourceSansPro", weight, text, size)
				for _, family in { "Nunito", "Michroma", "Fondamento" } do
					expect(measured(family, weight, text, size)):toEqual(expected)
				end
				if text == "◉" then
					expect(measured("BuilderSans", weight, text, size)):toEqual(expected)
				end
			end
		end
	end
	local fallbackSamples: { { family: string, weight: string, text: string, size: number, width: number } } = {
		{ family = "Nunito", weight = "Bold", text = "◉", size = 4, width = 3 },
		{ family = "Nunito", weight = "SemiBold", text = "◉", size = 11, width = 8 },
		{ family = "Michroma", weight = "Bold", text = "→", size = 55, width = 27 },
		{ family = "Fondamento", weight = "SemiBold", text = "→", size = 61, width = 30 },
		{ family = "Nunito", weight = "Regular", text = "◉", size = 4, width = 4 },
	}
	for _, row in fallbackSamples do
		expect(measured(row.family, row.weight, row.text, row.size)):toEqual(library.Vector2.new(row.width, row.size))
	end

	for _, weight in { "Regular", "Medium", "SemiBold" } do
		local w = xComponent(measured("BuilderSans", weight, "A", 14))
		assert(type(w) == "number" and w > 0)
		for _, text in { utf8.char(0x1F984), "A" .. utf8.char(0x1F984) .. "V" } do
			throws("unsupported_text_metrics: character U+1F984", measured, "BuilderSans", weight, text, 14)
		end
	end

	for _, scenario in { "unicode", "rich text", "font", "narrow" } do
		params.Text, params.Width, params.Size, params.RichText = "Hello", 100, 14, false
		params.Font = library.Font.new(familyUrl "BuilderSans")
		if scenario == "unicode" then
			params.Text = "你好"
		elseif scenario == "rich text" then
			params.Text, params.RichText = '<font size="20">Hello</font>', true
		elseif scenario == "font" then
			params.Font = library.Font.new(familyUrl "Unknown")
		else
			params.Width = 1
			local actual, widest = call(service, "GetTextBoundsAsync", params), 0
			params.Width = 0
			for _, cp in utf8.codes "Hello" do
				params.Text = utf8.char(cp)
				local w = xComponent(call(service, "GetTextBoundsAsync", params))
				assert(type(w) == "number")
				widest = math.max(widest, w)
			end
			expect(actual):toEqual(library.Vector2.new(widest, 6 * 14))
			continue
		end
		throws("unsupported_text_metrics", call, service, "GetTextBoundsAsync", params)
	end
end)

return nil
