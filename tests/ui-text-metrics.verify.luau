--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local Lute = require "../src/lute"
local Roblox = require "../src/roblox"
local NativeMetrics = require "../src/lute/text-metrics"
local Values = require "../src/roblox/ui-values"

local call = Lute.chunk.load "local service, member = ...; return service[member](service, select(3, ...))"
local xComponent = Lute.chunk.load "local vector = ...; return vector.X"

it("default text measurements use captured native font facts", function(own)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = library.Font.new "rbxasset://fonts/families/BuilderSans.json",
		Size = 14,
		Text = "Hello world",
		Width = 100,
	})
	local service = bridge.placeEngine().service "TextService"
	expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(60, 14))
	expect(call(service, "GetTextSize", "Hello world", 14, library.Enum.Font.BuilderSans, library.Vector2.new(100, 0))):toEqual(
		library.Vector2.new(60, 14)
	)
	parameters.Width = 40
	expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(30, 28))
	parameters.Text = "Office staff affiliation"
	parameters.Width = 0
	local previous = call(service, "GetTextBoundsAsync", parameters)
	parameters.Size = 28
	expect(call(service, "GetTextBoundsAsync", parameters) == previous):toBe(false)
end)

it("captured control symbols measure across every fixture face and size", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", { Size = 14, Width = 0 })
	local service = bridge.placeEngine().service "TextService"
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
	for _, face in
		{
			{ family = "BuilderSans", weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" } },
			{ family = "Fondamento", weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" } },
			{ family = "GothamSSm", weights = { "Medium", "Bold" } },
			{ family = "Guru", weights = { "Regular" } },
			{ family = "LegacyArial", weights = { "Regular" } },
			{ family = "Michroma", weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" } },
			{ family = "Nunito", weights = { "Regular", "Medium", "SemiBold", "Bold" } },
			{ family = "RobotoMono", weights = { "Regular" } },
			{ family = "SourceSansPro", weights = { "Regular", "SemiBold", "Bold", "Heavy" } },
		}
	do
		for _, weight in face.weights do
			parameters.Font = library.Font.new(
				"rbxasset://fonts/families/" .. face.family .. ".json",
				library.Enum.FontWeight[weight]
			)
			for size = 1, 100 do
				parameters.Size = size
				for _, glyph in glyphs do
					parameters.Text = glyph
					local width = xComponent(call(service, "GetTextBoundsAsync", parameters))
					assert(type(width) == "number")
					expect(width >= 0):toBe(true)
				end
			end
		end
	end
end)

it("RobotoMono code and inspector text use captured metrics at every fixture size", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = library.Font.new "rbxasset://fonts/families/RobotoMono.json",
		Width = 0,
	})
	local service = bridge.placeEngine().service "TextService"
	for size = 1, 100 do
		parameters.Size = size
		for _, text in { "return Color3.fromRGB(13, 153, 255)", "-120.5", "#0D99FF", "0, 3, 0" } do
			parameters.Text = text
			local width = xComponent(call(service, "GetTextBoundsAsync", parameters))
			assert(type(width) == "number")
			expect(width > 0):toBe(true)
		end
		parameters.Text = "iiii"
		local narrow = call(service, "GetTextBoundsAsync", parameters)
		parameters.Text = "WWWW"
		expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(narrow)
	end
	parameters.Text = "Hello world"
	for _, sample in { { 1, 10 }, { 14, 75 }, { 15, 80 }, { 100, 505 } } do
		parameters.Size = sample[1]
		local expected = library.Vector2.new(sample[2], sample[1])
		expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(expected)
		expect(
			call(
				service,
				"GetTextSize",
				parameters.Text,
				sample[1],
				library.Enum.Font.RobotoMono,
				library.Vector2.new(0, 0)
			)
		):toEqual(expected)
	end
	parameters.Size = 15
	for _, text in { utf8.char(0x1F984), "A" .. utf8.char(0x1F984) .. "V" } do
		parameters.Text = text
		expect(function()
			call(service, "GetTextBoundsAsync", parameters)
		end):toThrow "unsupported_text_metrics"
	end
	parameters.Text = "return 42"
	for _, font in
		{
			library.Font.new("rbxasset://fonts/families/RobotoMono.json", library.Enum.FontWeight.Bold),
			library.Font.new(
				"rbxasset://fonts/families/RobotoMono.json",
				library.Enum.FontWeight.Regular,
				library.Enum.FontStyle.Italic
			),
			library.Font.new "rbxasset://fonts/families/Unknown.json",
		}
	do
		parameters.Font = font
		expect(function()
			call(service, "GetTextBoundsAsync", parameters)
		end):toThrow "unsupported_text_metrics"
	end
end)

it("measures a recorded symbol alone and next to a letter", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Size = 14,
		Width = 0,
		Font = library.Font.new("rbxasset://fonts/families/BuilderSans.json", library.Enum.FontWeight.Medium),
	})
	local service = bridge.placeEngine().service "TextService"
	for _, sample in { { "◉", 11 }, { "⇧", 10 }, { "≡", 8 } } do
		parameters.Text = sample[1]
		expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(sample[2], 14))
	end
	parameters.Text = "M≡"
	expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(18, 14))
end)

it("symbols that a family lacks take the SourceSansPro width of the requested weight", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", { Width = 0 })
	local service = bridge.placeEngine().service "TextService"
	local function measured(family: string, weight: string, text: string, size: number)
		parameters.Font =
			library.Font.new("rbxasset://fonts/families/" .. family .. ".json", library.Enum.FontWeight[weight])
		parameters.Text, parameters.Size = text, size
		return call(service, "GetTextBoundsAsync", parameters)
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
	expect(measured("Nunito", "Bold", "◉", 4)):toEqual(library.Vector2.new(3, 4))
	expect(measured("Nunito", "SemiBold", "◉", 11)):toEqual(library.Vector2.new(8, 11))
	expect(measured("Michroma", "Bold", "→", 55)):toEqual(library.Vector2.new(27, 55))
	expect(measured("Fondamento", "SemiBold", "→", 61)):toEqual(library.Vector2.new(30, 61))
	expect(measured("Nunito", "Regular", "◉", 4)):toEqual(library.Vector2.new(4, 4))
end)

it("uncaptured Unicode remains unsupported in measured body weights", function(own)
	local bridge = Lute.fixture.bridge()
	own(bridge.close)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", { Size = 14, Width = 0 })
	local service = bridge.placeEngine().service "TextService"
	for _, weight in { "Regular", "Medium", "SemiBold" } do
		parameters.Font =
			library.Font.new("rbxasset://fonts/families/BuilderSans.json", library.Enum.FontWeight[weight])
		parameters.Text = "A"
		local width = xComponent(call(service, "GetTextBoundsAsync", parameters))
		assert(type(width) == "number")
		expect(width > 0):toBe(true)
		for _, text in { utf8.char(0x1F984), "A" .. utf8.char(0x1F984) .. "V" } do
			parameters.Text = text
			expect(function()
				call(service, "GetTextBoundsAsync", parameters)
			end):toThrow "unsupported_text_metrics: character U+1F984"
		end
	end
end)

it("captured Latin and Japanese text preserves service widths and wrapping", function(own)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = library.Font.new "rbxasset://fonts/families/BuilderSans.json",
		Size = 14,
	})
	local service = bridge.placeEngine().service "TextService"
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
		parameters.Text, parameters.Width = row.text, row.width
		expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(row.x, row.y))
	end
end)

it("uniform bold rich text uses the captured bold face across measurement operations", function()
	local measure, truncate, height = NativeMetrics.create(), NativeMetrics.truncator(), NativeMetrics.heights()
	for _, family in { "BuilderSans", "Nunito", "SourceSansPro" } do
		local parameters: Values.TextParameters = {
			Font = Values.font(Roblox.datatypes.Font.new(`rbxasset://fonts/families/{family}.json`)),
			Size = 14,
			Width = 0,
			Text = "",
			RichText = true,
		}
		local expected = table.clone(parameters)
		expected.Font =
			Values.font(Roblox.datatypes.Font.new(parameters.Font.Family, Roblox.datatypes.Enum.FontWeight.Bold))
		expected.Text = "Lap record & SAVE"
		for _, size in { 7, 14, 18, 28 } do
			parameters.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				parameters.Width, expected.Width = width, width
				for _, text in
					{
						"<b>Lap record &amp; SAVE</b>",
						"<b>Lap <b>record</b> &amp; SAVE</b>",
						"<u><b>Lap record &amp; <uc>save</uc></b></u>",
					}
				do
					parameters.Text = text
					expect(measure(parameters)):toEqual(measure(expected))
					expect(height(parameters, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						for _, mode in { "AtEnd", "SplitWord" } do
							expect(truncate(parameters, mode, 1, false)):toBe(truncate(expected, mode, 1, false))
						end
					end
				end
			end
		end
		parameters.Text, parameters.Width = "<b>Lap record</b>", 0
		expected.Text = "Lap record"
		expected.Font = Values.font(Roblox.datatypes.Font.new(parameters.Font.Family))
		expect(measure(parameters) == measure(expected)):toBe(false)
		parameters.Font =
			Values.font(Roblox.datatypes.Font.new(parameters.Font.Family, Roblox.datatypes.Enum.FontWeight.Bold))
		expected.Font = parameters.Font
		parameters.Text, expected.Text = "<b>Lap</b> record", "Lap record"
		expect(measure(parameters)):toEqual(measure(expected))
	end
end)

it("uniform font weights preserve native Heavy selection and nested weight scopes", function()
	local measure, truncate, height = NativeMetrics.create(), NativeMetrics.truncator(), NativeMetrics.heights()
	for _, face in { { "BuilderSans", "Bold" }, { "Fondamento", "Regular" }, { "Michroma", "Regular" } } do
		local family = `rbxasset://fonts/families/{face[1]}.json`
		local parameters: Values.TextParameters = {
			Font = Values.font(Roblox.datatypes.Font.new(family)),
			Size = 14,
			Width = 0,
			Text = "",
			RichText = true,
		}
		local expected = table.clone(parameters)
		expected.Font = Values.font(Roblox.datatypes.Font.new(family, Roblox.datatypes.Enum.FontWeight[face[2]]))
		expected.Text = "Lap record & SAVE"
		for _, size in { 1, 7, 14, 18, 28, 100 } do
			parameters.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				parameters.Width, expected.Width = width, width
				for _, text in
					{
						'<font weight="heavy">Lap record &amp; SAVE</font>',
						"<font weight='900'>Lap record &amp; SAVE</font>",
						'<font weight="HeAvY"><font color="#ffffff">Lap record</font> &amp; <uc>save</uc></font>',
					}
				do
					parameters.Text = text
					expect(measure(parameters)):toEqual(measure(expected))
					expect(height(parameters, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						expect(truncate(parameters, "AtEnd", 1, false)):toBe(truncate(expected, "AtEnd", 1, false))
					end
				end
			end
		end
		parameters.Font = Values.font(Roblox.datatypes.Font.new(family, Roblox.datatypes.Enum.FontWeight.Heavy))
		parameters.Text = expected.Text
		expect(measure(parameters)):toEqual(measure(expected))
	end
	local parameters: Values.TextParameters = {
		Font = Values.font(Roblox.datatypes.Font.new "rbxasset://fonts/families/BuilderSans.json"),
		Size = 14,
		Width = 0,
		Text = "",
		RichText = true,
	}
	for _, text in
		{
			'<font weight="heavy">Lap</font> record',
			'<font weight="invalid">Lap record</font>',
			"<font weight=heavy>Lap record</font>",
			'<font weight="heavy" size="20">Lap record</font>',
		}
	do
		parameters.Text = text
		expect(function()
			measure(parameters)
		end):toThrow "unsupported_text_metrics"
	end
end)

it("the missing family fails in the service and uses the native GUI fallback at every weight", function()
	local measure, truncate, height = NativeMetrics.create(), NativeMetrics.truncator(), NativeMetrics.heights()
	local marked: Values.TextParameters = {
		Font = Values.font(Roblox.datatypes.Font.new "rbxasset://fonts/families/DoesNotExist.json"),
		Size = 14,
		Width = 0,
		Text = "",
		RichText = true,
		Gui = true,
	}
	local weights: { [string]: string } = {
		['<font weight="heavy">Unknown family text</font>'] = "Heavy",
		["<font weight='900'>Unknown family text</font>"] = "Heavy",
		["<b>Unknown family text</b>"] = "Bold",
	}
	for text, weight in weights do
		marked.Text = text
		local expected = table.clone(marked)
		expected.Font = Values.font(
			Roblox.datatypes.Font.new(
				"rbxasset://fonts/families/SourceSansPro.json",
				Roblox.datatypes.Enum.FontWeight[weight]
			)
		)
		expected.Text = "Unknown family text"
		expect(measure(marked)):toEqual(measure(expected))
	end
	for _, weight in { "Regular", "Bold", "Heavy" } do
		local parameters: Values.TextParameters = {
			Font = Values.font(
				Roblox.datatypes.Font.new(
					"rbxasset://fonts/families/DoesNotExist.json",
					Roblox.datatypes.Enum.FontWeight[weight]
				)
			),
			Size = 14,
			Width = 0,
			Text = "Unknown family text",
		}
		expect(function()
			measure(parameters)
		end):toThrow "Temp read failed."
		parameters.Gui = true
		local expected = table.clone(parameters)
		expected.Font = Values.font(
			Roblox.datatypes.Font.new(
				"rbxasset://fonts/families/SourceSansPro.json",
				Roblox.datatypes.Enum.FontWeight[weight]
			)
		)
		for _, size in { 7, 14, 28 } do
			parameters.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				parameters.Width, expected.Width = width, width
				for _, rich in { false, true } do
					parameters.RichText, expected.RichText = rich, rich
					expect(measure(parameters)):toEqual(measure(expected))
					expect(height(parameters, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						expect(truncate(parameters, "SplitWord", 1, false)):toBe(
							truncate(expected, "SplitWord", 1, false)
						)
					end
				end
			end
		end
	end
end)

it("text measurements refuse unmodeled shaping and split narrow words", function(own)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = library.Font.new "rbxasset://fonts/families/BuilderSans.json",
		Size = 14,
		Text = "Hello",
		Width = 100,
	})
	local service = bridge.placeEngine().service "TextService"
	for _, scenario in { "mixed rich text", "unicode", "rich text", "font", "narrow" } do
		parameters.Text, parameters.Width, parameters.RichText = "Hello", 100, false
		parameters.Font = library.Font.new "rbxasset://fonts/families/BuilderSans.json"
		if scenario == "mixed rich text" then
			parameters.Text, parameters.RichText = "<b>Hello</b> world", true
		elseif scenario == "unicode" then
			parameters.Text = "你好"
		elseif scenario == "rich text" then
			parameters.Text, parameters.RichText = '<font size="20">Hello</font>', true
		elseif scenario == "font" then
			parameters.Font = library.Font.new "rbxasset://fonts/families/Unknown.json"
		else
			parameters.Width = 1
		end
		if scenario == "narrow" then
			local actual = call(service, "GetTextBoundsAsync", parameters)
			parameters.Width = 0
			local widest = 0
			for _, codepoint in utf8.codes "Hello" do
				parameters.Text = utf8.char(codepoint)
				local measured = call(service, "GetTextBoundsAsync", parameters)
				local width = xComponent(measured)
				assert(type(width) == "number")
				widest = math.max(widest, width)
			end
			expect(actual):toEqual(library.Vector2.new(widest, 6 * 14))
			continue
		end
		expect(function()
			call(service, "GetTextBoundsAsync", parameters)
		end):toThrow "unsupported_text_metrics"
	end
end)

it("names each cut-off text whose shown width is not known", function()
	local measure, truncate = NativeMetrics.create(), NativeMetrics.truncator()
	local function parameters(family: string, size: number, text: string, width: number): Values.TextParameters
		return {
			Font = Values.font(Roblox.datatypes.Font.new(`rbxasset://fonts/families/{family}.json`)),
			Size = size,
			Text = text,
			Width = width,
			Gui = true,
		}
	end
	local function refuses(cut: Values.TextParameters, lines: number, wrapped: boolean, message: string)
		expect(function()
			truncate(cut, "AtEnd", lines, wrapped)
		end):toThrow("unsupported_text_metrics: TextTruncate " .. message)
	end
	local mode = parameters("BuilderSans", 16, "Automatic transmission mode", 18)
	refuses(mode, 1, false, "AtEnd where the ellipsis takes half of the line and no whole word fits")
	mode.Width = 144
	refuses(mode, 1, false, "AtEnd where the last whole word ends near the middle of the line")
	refuses(
		parameters("Nunito", 21, "one two\nthree affluent", 23),
		3,
		true,
		"with TextWrapped after an earlier line that also ends without a space"
	)
	refuses(
		parameters("BuilderSans", 16, "% AV Way", 8),
		2,
		true,
		"with TextWrapped where a character wider than the label comes before a space"
	)
	refuses(
		parameters("SourceSansPro", 18, "A ffice office", 19),
		2,
		true,
		"on a line that starts with a ligature wider than its room"
	)
	local rich = parameters("BuilderSans", 16, "one\n\ntwo ", 300)
	rich.RichText = true
	refuses(rich, 1, false, "with RichText above an empty line that is out of view")
	local function unmeasured(size: number, text: string, message: string)
		expect(function()
			measure(parameters("BuilderSans", size, text, 0))
		end):toThrow("unsupported_text_metrics: " .. message)
	end
	unmeasured(14, string.rep("a", 10923), "a text of 10923 characters; the engine stops after 10922")
	unmeasured(math.nan, "Ready", "a text size that is not a number")
	unmeasured(14, "Ready \255", "byte 0xFF at byte 7 is not valid UTF-8")
end)

it("text measurement providers remain explicit overrides and can be disabled", function(own)
	local bridge = Lute.fixture.bridge(nil, {
		ui = {
			measureBounds = function(): unknown
				return Roblox.datatypes.Vector2.new(12, 34)
			end,
			measureText = false,
		},
	})
	own(function()
		bridge.close()
	end)
	local service = bridge.placeEngine().service "TextService"
	expect(call(service, "GetTextBoundsAsync", {})):toEqual(Roblox.datatypes.Vector2.new(12, 34))
	expect(function()
		call(service, "GetTextSize", "Hello", 14, nil, nil)
	end):toThrow()
	local disabled = Lute.fixture.bridge(nil, { ui = { measureBounds = false } })
	own(function()
		disabled.close()
	end)
	expect(function()
		local service = disabled.placeEngine().service "TextService"
		call(service, "GetTextBoundsAsync", {})
	end):toThrow()
end)
it("takes the width of cut-off rich text from a truncateBounds provider", function(own)
	local roots: { Roblox.Instance } = {}
	local shown: { unknown } = {}
	local bridge = Lute.fixture.bridge(nil, {
		ui = {
			truncateBounds = function(parameters, mode, lines, wrapped)
				table.insert(shown, { parameters.Text, mode, lines, wrapped })
				return 42
			end,
		},
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 100, Y = 100 }
			end,
		},
	})
	own(bridge.close)
	local env, font = bridge.environment, "rbxasset://fonts/families/BuilderSans.json"
	local label = env.createInstance("TextLabel", {
		FontFace = Roblox.datatypes.Font.new(font),
		TextSize = 16,
		Text = "Choose a driver",
		RichText = true,
		TextWrapped = true,
		TextTruncate = Roblox.datatypes.Enum.TextTruncate.AtEnd,
		Size = Roblox.datatypes.UDim2.fromOffset(60, 20),
	})
	table.insert(roots, label)
	assert(bridge.layout).step()
	expect(shown):toEqual { { "Choose a driver", "AtEnd", 1, true } }
	expect(label.TextBounds):toEqual(Roblox.datatypes.Vector2.new(42, 16))
	expect(label.TextFits):toBe(false)
end)

it("measures fixed text once before publishing the completed layout", function(own)
	local roots: { Roblox.Instance } = {}
	local calls = 0
	local bridge = Lute.fixture.bridge(nil, {
		ui = {
			measureBounds = function(parameters)
				if parameters.Text == "sample" then
					calls += 1
				end
				return Roblox.datatypes.Vector2.new(#parameters.Text, 14)
			end,
		},
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 100, Y = 100 }
			end,
		},
	})
	own(bridge.close)
	local label = bridge.environment.createInstance(
		"TextLabel",
		{ Size = Roblox.datatypes.UDim2.fromOffset(100, 20), Text = "sample" }
	)
	table.insert(roots, label)
	assert(bridge.layout).step()
	expect(calls):toBe(1)
	expect(label.TextBounds):toEqual(Roblox.datatypes.Vector2.new(6, 14))
end)

it("retries geometry that a failed publication left pending", function(own)
	local roots: { Roblox.Instance } = {}
	local options: Lute.FixtureOptions = {
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 100, Y = 100 }
			end,
		},
	}
	local bridge = Lute.fixture.bridge(nil, options)
	own(bridge.close)
	local env = bridge.environment
	local frame = env.createInstance("Frame", { Size = Roblox.datatypes.UDim2.fromOffset(27, 33) })
	table.insert(roots, frame)
	local publish = env.publish
	env.publish = function(object, key, value)
		if key == "AbsoluteSize" then
			error("interrupted publication", 0)
		end
		publish(object, key, value)
	end
	local layout = assert(bridge.layout)
	expect(function()
		layout.step()
	end):toThrow "interrupted publication"
	env.publish = publish
	layout.step()
	expect(frame.AbsoluteSize):toEqual(Roblox.datatypes.Vector2.new(27, 33))
end)

it("finds a scaled text size with a bounded number of provider calls", function(own)
	local roots: { Roblox.Instance } = {}
	local calls = 0
	local bridge = Lute.fixture.bridge(nil, {
		ui = {
			measureBounds = function(parameters)
				calls += 1
				return Roblox.datatypes.Vector2.new(
					if parameters.Text == "" then 0 else parameters.Size,
					parameters.Size
				)
			end,
		},
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
		},
	})
	own(bridge.close)
	local label = bridge.environment.createInstance("TextLabel", {
		Size = Roblox.datatypes.UDim2.fromOffset(8, 8),
		Text = "X",
		TextWrapped = true,
		TextScaled = true,
	})
	table.insert(roots, label)
	assert(bridge.layout).step()
	expect(label.TextBounds):toEqual(Roblox.datatypes.Vector2.new(8, 8))
	expect(calls <= 24):toBe(true)
end)

it("automatic text shrinks after edits and rejects unmodeled text before publishing geometry", function(own)
	local roots: { Roblox.Instance } = {}
	local bridge = Lute.fixture.bridge(nil, {
		layout = {
			roots = function()
				return roots
			end,
			viewport = function()
				return { X = 800, Y = 600 }
			end,
		},
	})
	own(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local env, layout = bridge.environment, assert(bridge.layout)
	local frame = env.createInstance("Frame", { Size = library.UDim2.fromOffset(100, 100) })
	table.insert(roots, frame)
	local label = env.createInstance("TextLabel", {
		Parent = frame,
		Size = library.UDim2.fromOffset(100, 0),
		FontFace = library.Font.new "rbxasset://fonts/families/BuilderSans.json",
		TextSize = 14,
		Text = string.rep("Wrapped text ", 6),
		TextWrapped = true,
		AutomaticSize = library.Enum.AutomaticSize.Y,
	})
	layout.step()
	expect(label.AbsoluteSize):toEqual(library.Vector2.new(100, 84))
	label.Text = "Hello"
	layout.step()
	expect(label.AbsoluteSize):toEqual(library.Vector2.new(100, 14))
	expect(label.TextBounds):toEqual(library.Vector2.new(27, 14))
	label.AutomaticSize = library.Enum.AutomaticSize.None
	label.Size = library.UDim2.fromOffset(100, 14)
	label.Text = string.rep("Wrapped text ", 6)
	layout.step()
	expect(label.TextBounds):toEqual(library.Vector2.new(76, 14))
	expect(label.TextFits):toBe(false)
	label.TextWrapped = false
	label.Text = "Hello\nworld"
	layout.step()
	expect(label.TextBounds):toEqual(library.Vector2.new(29, 28))
	expect(label.TextFits):toBe(true)
	label.TextWrapped = true
	label.AutomaticSize = library.Enum.AutomaticSize.Y
	label.Text = "Hello"
	local beforeFrame, beforeLabel = frame.AbsoluteSize, label.TextBounds
	frame.Size = library.UDim2.fromOffset(200, 200)
	label.Text = "你好"
	expect(layout.step):toThrow "unsupported_text_metrics"
	expect(env.propertyOf(frame, "AbsoluteSize")):toEqual(beforeFrame)
	expect(env.propertyOf(label, "TextBounds")):toEqual(beforeLabel)
end)

it("Legacy Arial kerns across spaces and keeps its own line height", function(own)
	local bridge = Lute.fixture.bridge()
	own(function()
		bridge.close()
	end)
	local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
	local parameters = bridge.environment.createInstance("GetTextBoundsParams", {
		Font = library.Font.new "rbxasset://fonts/families/LegacyArial.json",
		Size = 14,
		Width = 0,
	})
	local service = bridge.placeEngine().service "TextService"
	for _, entry in
		{
			{ text = "A", width = 13 },
			{ text = " A", width = 18 },
			{ text = "H A", width = 31 },
			{ text = "K2A", width = 36 },
		}
	do
		parameters.Text = entry.text
		expect(call(service, "GetTextBoundsAsync", parameters)):toEqual(library.Vector2.new(entry.width, 21))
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

return nil
