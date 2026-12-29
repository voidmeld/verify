--!strict

local Test = require "./harness"
local Brief = require "./brief"
local throws = Brief.throws
local it, expect = Test.it, Test.expect
local Lute = require "../src/lute"
local NativeMetrics = require "../src/lute/text-metrics"
local Roblox = require "../src/roblox"
local Values = require "../src/roblox/ui-values"
local UF = require "./lib/ui-fixture"
local layoutFixture, familyUrl = UF.layoutBridge, UF.fontUrl
local call = Lute.chunk.load "local service, member = ...; return service[member](service, select(3, ...))"

it("handles uniform rich-text bold/heavy weights and missing-family GUI fallback", function()
	local measure, truncate, height = NativeMetrics.create(), NativeMetrics.truncator(), NativeMetrics.heights()
	local function mkFont(family: string, weight: string?)
		return Values.font(
			Roblox.datatypes.Font.new(
				familyUrl(family),
				if weight then Roblox.datatypes.Enum.FontWeight[weight] else nil
			)
		)
	end

	for _, family in { "BuilderSans", "Nunito", "SourceSansPro" } do
		local params: Values.TextParameters =
			{ Font = mkFont(family), Size = 14, Width = 0, Text = "", RichText = true }
		local expected = table.clone(params)
		expected.Font, expected.Text = mkFont(family, "Bold"), "Lap record & SAVE"
		for _, size in { 7, 14, 18, 28 } do
			params.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				params.Width, expected.Width = width, width
				for _, text in
					{
						"<b>Lap record &amp; SAVE</b>",
						"<b>Lap <b>record</b> &amp; SAVE</b>",
						"<u><b>Lap record &amp; <uc>save</uc></b></u>",
					}
				do
					params.Text = text
					expect(measure(params)):toEqual(measure(expected))
					expect(height(params, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						for _, mode in { "AtEnd", "SplitWord" } do
							expect(truncate(params, mode, 1, false)):toBe(truncate(expected, mode, 1, false))
						end
					end
				end
			end
		end
		params.Text, params.Width, expected.Text, expected.Font = "<b>Lap record</b>", 0, "Lap record", mkFont(family)
		expect(measure(params) == measure(expected)):toBe(false)
		params.Font, expected.Font, params.Text, expected.Text =
			mkFont(family, "Bold"), mkFont(family, "Bold"), "<b>Lap</b> record", "Lap record"
		expect(measure(params)):toEqual(measure(expected))
	end

	for _, face in { { "BuilderSans", "Bold" }, { "Fondamento", "Regular" }, { "Michroma", "Regular" } } do
		local params: Values.TextParameters =
			{ Font = mkFont(face[1]), Size = 14, Width = 0, Text = "", RichText = true }
		local expected = table.clone(params)
		expected.Font, expected.Text = mkFont(face[1], face[2]), "Lap record & SAVE"
		for _, size in { 1, 7, 14, 18, 28, 100 } do
			params.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				params.Width, expected.Width = width, width
				for _, text in
					{
						'<font weight="heavy">Lap record &amp; SAVE</font>',
						"<font weight='900'>Lap record &amp; SAVE</font>",
						'<font weight="HeAvY"><font color="#ffffff">Lap record</font> &amp; <uc>save</uc></font>',
					}
				do
					params.Text = text
					expect(measure(params)):toEqual(measure(expected))
					expect(height(params, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						expect(truncate(params, "AtEnd", 1, false)):toBe(truncate(expected, "AtEnd", 1, false))
					end
				end
			end
		end
		params.Font, params.Text = mkFont(face[1], "Heavy"), expected.Text
		expect(measure(params)):toEqual(measure(expected))
	end

	local badRich: Values.TextParameters =
		{ Font = mkFont "BuilderSans", Size = 14, Width = 0, Text = "", RichText = true }
	for _, text in
		{
			'<font weight="heavy" size="20">Lap record</font>',
			'<font face="Arial">Lap record</font>',
			"<i>Lap record</i>",
		}
	do
		badRich.Text = text
		expect(function()
			measure(badRich)
		end):toThrow "unsupported_text_metrics"
	end

	local marked: Values.TextParameters =
		{ Font = mkFont "DoesNotExist", Size = 14, Width = 0, Text = "", RichText = true, Gui = true }
	local markedWeights: { [string]: string } = {
		['<font weight="heavy">Unknown family text</font>'] = "Heavy",
		["<font weight='900'>Unknown family text</font>"] = "Heavy",
		["<b>Unknown family text</b>"] = "Bold",
	}
	for text, weight in markedWeights do
		marked.Text = text
		local expected = table.clone(marked)
		expected.Font, expected.Text = mkFont("SourceSansPro", weight), "Unknown family text"
		expect(measure(marked)):toEqual(measure(expected))
	end
	for _, weight in { "Regular", "Bold", "Heavy" } do
		local params: Values.TextParameters =
			{ Font = mkFont("DoesNotExist", weight), Size = 14, Width = 0, Text = "Unknown family text" }
		expect(function()
			measure(params)
		end):toThrow "Temp read failed."
		params.Gui = true
		local expected = table.clone(params)
		expected.Font = mkFont("SourceSansPro", weight)
		for _, size in { 7, 14, 28 } do
			params.Size, expected.Size = size, size
			for _, width in { 0, 40, 120 } do
				params.Width, expected.Width = width, width
				for _, rich in { false, true } do
					params.RichText, expected.RichText = rich, rich
					expect(measure(params)):toEqual(measure(expected))
					expect(height(params, 3, 1.2)):toBe(height(expected, 3, 1.2))
					if width > 0 then
						expect(truncate(params, "SplitWord", 1, false)):toBe(truncate(expected, "SplitWord", 1, false))
					end
				end
			end
		end
	end
end)

it("names each cut-off text and invalid input whose shown width is not known", function()
	local measure, truncate = NativeMetrics.create(), NativeMetrics.truncator()
	local function makeParams(
		family: string,
		size: number,
		text: string,
		width: number,
		rich: boolean?
	): Values.TextParameters
		return {
			Font = Values.font(Roblox.datatypes.Font.new(familyUrl(family))),
			Size = size,
			Text = text,
			Width = width,
			Gui = true,
			RichText = rich,
		}
	end
	local cutCases: { { f: string, s: number, t: string, w: number, l: number, wrap: boolean, rich: boolean?, msg: string } } =
		{
			{
				f = "BuilderSans",
				s = 16,
				t = "Automatic transmission mode",
				w = 144,
				l = 1,
				wrap = true,
				msg = "AtEnd where the last whole word ends near the middle of the line",
			},
			{
				f = "BuilderSans",
				s = 18,
				t = " Go",
				w = 12,
				l = 1,
				wrap = false,
				msg = "on a line that starts with a space and has no room for it and the ellipsis",
			},
			{
				f = "BuilderSans",
				s = 18,
				t = "  Go",
				w = 20,
				l = 1,
				wrap = false,
				msg = "AtEnd on a line that starts with several spaces where no whole word fits",
			},
			{
				f = "Nunito",
				s = 21,
				t = "one two\nthree affluent",
				w = 23,
				l = 3,
				wrap = true,
				msg = "with TextWrapped after an earlier line that also ends without a space",
			},
			{
				f = "BuilderSans",
				s = 16,
				t = "% AV Way",
				w = 8,
				l = 2,
				wrap = true,
				msg = "with TextWrapped where a character wider than the label comes before a space",
			},
			{
				f = "SourceSansPro",
				s = 18,
				t = "A ffice office",
				w = 19,
				l = 2,
				wrap = true,
				msg = "on a line that starts with a ligature wider than its room",
			},
			{
				f = "BuilderSans",
				s = 16,
				t = "one\n\ntwo ",
				w = 300,
				l = 1,
				wrap = false,
				rich = true,
				msg = "with RichText above an empty line that is out of view",
			},
		}
	for _, c in cutCases do
		expect(function()
			truncate(makeParams(c.f, c.s, c.t, c.w, c.rich), "AtEnd", c.l, c.wrap)
		end):toThrow("unsupported_text_metrics: TextTruncate " .. c.msg)
	end
	for _, c in
		{
			{ s = 14, t = string.rep("a", 10923), msg = "a text of 10923 characters; the engine stops after 10922" },
			{ s = math.nan, t = "Ready", msg = "a text size that is not a number" },
			{ s = 14, t = "Ready \255", msg = "byte 0xFF at byte 7 is not valid UTF-8" },
		}
	do
		expect(function()
			measure(makeParams("BuilderSans", c.s, c.t, 0))
		end):toThrow("unsupported_text_metrics: " .. c.msg)
	end
end)

it(
	"supports explicit providers, truncation/caching/scaling bounds, publication retry and automatic sizing",
	function(own)
		local b1 = Lute.fixture.bridge(nil, {
			ui = {
				measureBounds = function(): unknown
					return Roblox.datatypes.Vector2.new(12, 34)
				end,
				measureText = false,
			},
		})
		own(b1.close)
		local s1 = b1.placeEngine().service "TextService"
		expect(call(s1, "GetTextBoundsAsync", {})):toEqual(Roblox.datatypes.Vector2.new(12, 34))
		expect(function()
			call(s1, "GetTextSize", "Hello", 14, nil, nil)
		end):toThrow()
		local b2 = Lute.fixture.bridge(nil, { ui = { measureBounds = false } })
		own(b2.close)
		expect(function()
			call(b2.placeEngine().service "TextService", "GetTextBoundsAsync", {})
		end):toThrow()

		local shown: { unknown } = {}
		local tBridge, tRoots = layoutFixture(own, 100, 100, {
			ui = {
				truncateBounds = function(p, mode, lines, wrapped)
					table.insert(shown, { p.Text, mode, lines, wrapped })
					return 42
				end,
			},
		})
		local tLabel = tBridge.environment.createInstance("TextLabel", {
			FontFace = Roblox.datatypes.Font.new(familyUrl "BuilderSans"),
			TextSize = 16,
			Text = "Choose a driver",
			RichText = true,
			TextWrapped = true,
			TextTruncate = Roblox.datatypes.Enum.TextTruncate.AtEnd,
			Size = Roblox.datatypes.UDim2.fromOffset(60, 20),
		})
		table.insert(tRoots, tLabel)
		assert(tBridge.layout).step()
		expect(shown):toEqual { { "Choose a driver", "AtEnd", 1, true } }
		assert(tLabel.TextBounds == Roblox.datatypes.Vector2.new(42, 16) and tLabel.TextFits == false)

		local fixedCalls = 0
		local fBridge, fRoots = layoutFixture(own, 100, 100, {
			ui = {
				measureBounds = function(p)
					if p.Text == "sample" then
						fixedCalls += 1
					end
					return Roblox.datatypes.Vector2.new(#p.Text, 14)
				end,
			},
		})
		local fLabel = fBridge.environment.createInstance(
			"TextLabel",
			{ Size = Roblox.datatypes.UDim2.fromOffset(100, 20), Text = "sample" }
		)
		table.insert(fRoots, fLabel)
		assert(fBridge.layout).step()
		assert(fixedCalls == 1 and fLabel.TextBounds == Roblox.datatypes.Vector2.new(6, 14))

		local pBridge, pRoots = layoutFixture(own, 100, 100)
		local pEnv, pLayout = pBridge.environment, assert(pBridge.layout)
		local pFrame = pEnv.createInstance("Frame", { Size = Roblox.datatypes.UDim2.fromOffset(27, 33) })
		table.insert(pRoots, pFrame)
		local publish = pEnv.publish
		pEnv.publish = function(object, key, value)
			if key == "AbsoluteSize" then
				error("interrupted publication", 0)
			end
			publish(object, key, value)
		end
		throws("interrupted publication", pLayout.step)
		pEnv.publish = publish
		pLayout.step()
		expect(pFrame.AbsoluteSize):toEqual(Roblox.datatypes.Vector2.new(27, 33))

		local scaledCalls = 0
		local sBridge, sRoots = layoutFixture(own, 800, 600, {
			ui = {
				measureBounds = function(p)
					scaledCalls += 1
					return Roblox.datatypes.Vector2.new(if p.Text == "" then 0 else p.Size, p.Size)
				end,
			},
		})
		local sLabel = sBridge.environment.createInstance("TextLabel", {
			Size = Roblox.datatypes.UDim2.fromOffset(8, 8),
			Text = "X",
			TextWrapped = true,
			TextScaled = true,
		})
		table.insert(sRoots, sLabel)
		assert(sBridge.layout).step()
		assert(sLabel.TextBounds == Roblox.datatypes.Vector2.new(8, 8) and scaledCalls <= 24)

		local aBridge, aRoots = layoutFixture(own, 800, 600)
		local library = Roblox.reflectionSnapshot.library(Lute.fixture.load())
		local aEnv, aLayout = aBridge.environment, assert(aBridge.layout)
		local frame = aEnv.createInstance("Frame", { Size = library.UDim2.fromOffset(100, 100) })
		table.insert(aRoots, frame)
		local label = aEnv.createInstance("TextLabel", {
			Parent = frame,
			Size = library.UDim2.fromOffset(100, 0),
			FontFace = library.Font.new(familyUrl "BuilderSans"),
			TextSize = 14,
			Text = string.rep("Wrapped text ", 6),
			TextWrapped = true,
			AutomaticSize = library.Enum.AutomaticSize.Y,
		})
		aLayout.step()
		expect(label.AbsoluteSize):toEqual(library.Vector2.new(100, 84))
		label.Text = "Hello"
		aLayout.step()
		assert(label.AbsoluteSize == library.Vector2.new(100, 14) and label.TextBounds == library.Vector2.new(27, 14))
		label.AutomaticSize, label.Size, label.Text =
			library.Enum.AutomaticSize.None, library.UDim2.fromOffset(100, 14), string.rep("Wrapped text ", 6)
		aLayout.step()
		assert(label.TextBounds == library.Vector2.new(76, 14) and label.TextFits == false)
		label.TextWrapped, label.Text = false, "Hello\nworld"
		aLayout.step()
		expect(label.TextBounds):toEqual(library.Vector2.new(29, 28))
		expect(label.TextFits):toBe(true)
		label.TextWrapped, label.AutomaticSize, label.Text = true, library.Enum.AutomaticSize.Y, "Hello"
		frame.Size, label.Text = library.UDim2.fromOffset(200, 200), "你好"
		aLayout.step()
		expect(frame.AbsoluteSize):toEqual(library.Vector2.new(200, 200))
		for _, prop in { "TextBounds", "TextFits", "AbsoluteSize" } do
			throws("unsupported_text_metrics", aEnv.propertyOf, label, prop)
		end
	end
)

return nil
