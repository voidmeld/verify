--!strict

type Core = { family: string, size: number, text: string, width: number, height: number }
type A = { weight: string?, wrapped: boolean?, rich: boolean?, truncate: string?, scaled: boolean? }
type B = { largest: number?, factor: number?, spacing: number?, automatic: string?, flex: string? }
type C = { service: boolean?, bounds: boolean?, copies: number?, smallest: number?, outset: number? }
type D = { within: { number }?, canvas: { number }?, offset: { number }?, anchor: { number }? }
type Extra = A & B & C & D
export type Case = Core & Extra

type Spec = {
	f: { string }?,
	wt: { string }?,
	sz: { number }?,
	tx: { string }?,
	w: { number }?,
	h: { number }?,
	b: { { number } }?,
	wr: { boolean }?,
	ri: { boolean }?,
	tr: { string }?,
	sc: { boolean }?,
	lg: { number }?,
	fa: { number }?,
	sp: { number }?,
	au: { string }?,
	fl: { string }?,
	base: Extra?,
	skip: ((Case) -> boolean)?,
	fix: ((Case) -> ())?,
}

local BS, MODE = "BuilderSans", "Automatic transmission mode"
local FOX = "The quick brown fox jumps over the lazy dog"
local CONFIRM = "Confirm the selected driver and race details before continuing."
local WRAPPED = string.rep("Wrapped text ", 6)
local SENTENCES = {
	"Yes — save  the affluent office’s waffles, “Tom” & re-roll 1,250 AV ",
	"To. fly on-off (maybe) A/B What? difficult Way 100% e.g. ready",
	"速度制限 AV 設定画面 Type → ★★★ next",
	"one two\nthree affluent four\nfive",
}
local RICH = string.split(
	'<u>Save changes</u>|<s>Save</s> changes|<font color="#FF0000">Save</font> changes|<font transparency="0.5">Save</font> changes|<stroke color="#000000" thickness="2">Save</stroke> changes|<mark color="#FFFF00">Save</mark> changes|<!--note-->Save changes|Tom &amp; Jerry &lt;3 &gt; &quot;x&quot; &apos;y&apos;|line one<br />line two|<uc>Save</uc> changes|<b>Save changes</b>|<font weight="heavy">Save changes</font>',
	"|"
)
local NL = string.split(
	"\nHi|\n\nHi there|Hi\n\n\nthere|Hi\n\n|To \nAV Way|To  \n  “Way”|  \n  |office \n\nA×B é ñ ü ß ö",
	"|"
)
local TR, TR2, BOOL, AUTO =
	{ "None", "AtEnd", "SplitWord" }, { "AtEnd", "SplitWord" }, { false, true }, { "None", "X", "Y", "XY" }
local FACES: { { family: string, weight: string? } } = {
	{ family = BS },
	{ family = "Nunito", weight = "Bold" },
	{ family = "SourceSansPro", weight = "Heavy" },
	{ family = "GothamSSm", weight = "Medium" },
}
local cases: { Case } = {}

local function cloneCase(e: Extra?): Case
	local r: Case = { family = BS, size = 16, text = "", width = 0, height = 0 }
	if e then
		r.weight, r.wrapped, r.rich, r.truncate, r.scaled = e.weight, e.wrapped, e.rich, e.truncate, e.scaled
		r.largest, r.factor, r.spacing, r.automatic, r.flex = e.largest, e.factor, e.spacing, e.automatic, e.flex
		r.service, r.bounds, r.copies, r.smallest, r.outset = e.service, e.bounds, e.copies, e.smallest, e.outset
		r.within, r.canvas, r.offset, r.anchor = e.within, e.canvas, e.offset, e.anchor
	end
	return r
end

local function gen(order: string, s: Spec)
	local keys = if order == "" then {} else string.split(order, ",")
	local row = cloneCase(s.base)
	local function step(i: number)
		local k = keys[i]
		if not k then
			local c = table.clone(row)
			if s.fix then
				s.fix(c)
			end
			if not s.skip or not s.skip(c) then
				table.insert(cases, c)
			end
			return
		end
		if k == "f" and s.f then
			for _, v in s.f do
				row.family = v
				step(i + 1)
			end
		elseif k == "wt" and s.wt then
			for _, v in s.wt do
				row.weight = v
				step(i + 1)
			end
		elseif k == "sz" and s.sz then
			for _, v in s.sz do
				row.size = v
				step(i + 1)
			end
		elseif k == "tx" and s.tx then
			for _, v in s.tx do
				row.text = v
				step(i + 1)
			end
		elseif k == "w" and s.w then
			for _, v in s.w do
				row.width = v
				step(i + 1)
			end
		elseif k == "h" and s.h then
			for _, v in s.h do
				row.height = v
				step(i + 1)
			end
		elseif k == "b" and s.b then
			for _, v in s.b do
				row.width, row.height = v[1], v[2]
				step(i + 1)
			end
		elseif k == "wr" and s.wr then
			for _, v in s.wr do
				row.wrapped = v
				step(i + 1)
			end
		elseif k == "ri" and s.ri then
			for _, v in s.ri do
				row.rich = v
				step(i + 1)
			end
		elseif k == "tr" and s.tr then
			for _, v in s.tr do
				row.truncate = v
				step(i + 1)
			end
		elseif k == "sc" and s.sc then
			for _, v in s.sc do
				row.scaled = v
				step(i + 1)
			end
		elseif k == "lg" and s.lg then
			for _, v in s.lg do
				row.largest = if v > 0 then v else nil
				step(i + 1)
			end
		elseif k == "fa" and s.fa then
			for _, v in s.fa do
				row.factor = v
				step(i + 1)
			end
		elseif k == "sp" and s.sp then
			for _, v in s.sp do
				row.spacing = v
				step(i + 1)
			end
		elseif k == "au" and s.au then
			for _, v in s.au do
				row.automatic = v
				step(i + 1)
			end
		elseif k == "fl" and s.fl then
			for _, v in s.fl do
				row.flex = v
				step(i + 1)
			end
		end
	end
	step(1)
end

for _, tr in TR2 do
	gen("sz,tx,w,h", {
		sz = { 16 },
		tx = { MODE, "AAAAAAAAAA", "affluent waffle, To. AV " },
		w = { 2, 14, 26, 40, 55, 70, 85, 100, 115, 130, 160, 175, 190, 205 },
		h = { 20 },
		base = { truncate = tr },
	})
	gen("w,f,sz,tx,h", {
		w = { 15, 45, 75, 105, 155 },
		f = { "SourceSansPro", "Nunito", "LegacyArial", "RobotoMono" },
		sz = { 14 },
		tx = { MODE },
		h = { 24 },
		base = { truncate = tr },
	})
	gen("sz,tx,b", {
		sz = { 16 },
		tx = { MODE, FOX, CONFIRM },
		b = { { 100, 40 }, { 140, 40 }, { 180, 20 }, { 120, 60 }, { 200, 36 }, { 90, 200 } },
		base = { wrapped = true, truncate = tr },
	})
end
gen("sz,tx,wr,b,lg", {
	sz = { 8 },
	tx = { "Score", MODE, "99" },
	wr = BOOL,
	b = { { 100, 30 }, { 200, 50 }, { 60, 60 }, { 300, 200 } },
	lg = { 0, 24 },
	base = { scaled = true },
})
for _, r in { { 15.5, 1 }, { 14, 1.25 }, { 16, 1.5 }, { 14.6, 1 }, { 9, 0.75 } } do
	gen(
		"sz,tx,w,h",
		{ sz = { r[1] }, tx = { "Automatic transmission" }, w = { 400 }, h = { 40 }, base = { factor = r[2] } }
	)
end
gen("sz,tx,w,h", { sz = { 18 }, tx = RICH, w = { 1000 }, h = { 200 }, base = { rich = true } })
gen("ri,sz,w,h", {
	ri = BOOL,
	sz = { 7, 14, 18, 28 },
	w = { 40, 65, 90, 140 },
	h = { 400 },
	base = { wrapped = true },
	fix = function(c)
		c.text = if c.rich then "<u>Save all of these changes now</u>" else "Save all of these changes now"
	end,
})
for _, fc in { { f = BS, sz = 16 }, { f = "Nunito", sz = 20 } } do
	gen("f,sz,tx,w,h", {
		f = { fc.f },
		sz = { fc.sz },
		tx = { "--", "---", "-.", ".-", "-,", "(-)", "->", " V", "V ", "  Yo" },
		w = { 400 },
		h = { 40 },
	})
end
gen("wt,f,sz,tx,w,h", {
	wt = { "Regular", "Bold", "Heavy" },
	f = { "DoesNotExist", "SourceSansPro", BS, "Fondamento", "Michroma" },
	sz = { 14 },
	tx = { "Unknown family text ◉" },
	w = { 40, 90 },
	h = { 0 },
	base = { wrapped = true, automatic = "Y" },
})
for _, fam in { BS, "LegacyArial", "SourceSansPro" } do
	gen("f,sz,tx,w,h,sp,fa", {
		f = { fam },
		sz = { 14 },
		tx = { WRAPPED },
		w = { 100 },
		h = { 0 },
		sp = { 1, 1.2, 2 },
		fa = { 0.5, 1, 2 },
		base = { wrapped = true, automatic = "Y" },
	})
	gen("f,w,sz,tx,h", {
		f = { fam },
		w = { 60, 100, 170 },
		sz = { 7, 14, 19 },
		tx = { WRAPPED },
		h = { 50 },
		base = { service = true },
	})
end
for _, fc in
	{
		{ f = BS, sz = 16, w = { 29, 118, 207, 333 } },
		{ f = "Nunito", sz = 21, w = { 29, 84, 118, 207, 333 } },
		{ f = "SourceSansPro", sz = 13, w = { 38, 84, 118, 207, 333 } },
		{ f = "Michroma", sz = 18, w = { 52, 84, 118, 207, 333 } },
	}
do
	gen("f,sz,tx,w,tr,wr,h", {
		f = { fc.f },
		sz = { fc.sz },
		tx = SENTENCES,
		w = fc.w,
		tr = TR,
		wr = BOOL,
		h = { 90, 30, 64, 97 },
		skip = function(c)
			if c.wrapped then
				if c.height == 90 then
					return true
				end
			else
				if c.height ~= 90 then
					return true
				end
			end
			return c.width == 29
				and c.height == 64
				and c.truncate ~= "None"
				and c.text == SENTENCES[3]
				and c.family == BS
		end,
	})
end
local ws: { number } = {}
for w = 6, 78 do
	table.insert(ws, w)
end
gen("sz,tx,w,h", {
	sz = { 14 },
	tx = { "Hi world", "A  B  C", "Hi world ", " Hi world", "one two three", "a  b c   d" },
	w = ws,
	h = { 40 },
})
gen("sz,tx,tr,ri,w,h", {
	sz = { 16 },
	tx = { SENTENCES[4], "one\n\ntwo ", "affluent\n" },
	tr = TR,
	ri = BOOL,
	w = { 40, 300 },
	h = { 8, 20, 40, 60 },
	skip = function(c)
		return c.rich == true and c.truncate ~= "None" and c.height < 40 and c.text ~= SENTENCES[4]
	end,
})
for _, tx in { SENTENCES[1], SENTENCES[4] } do
	local bold = `<b>{(string.gsub(tx, "&", "&amp;"))}</b>`
	gen("sz,w,tr,wr", {
		sz = { 16 },
		w = { 61, 118, 207 },
		tr = TR,
		wr = BOOL,
		base = { rich = true },
		fix = function(c)
			c.text, c.height = bold, if c.wrapped and c.truncate ~= "None" then 200 else 40
		end,
		skip = function(c)
			return c.wrapped == true and c.truncate ~= "None" and tx ~= SENTENCES[4]
		end,
	})
	gen("sz,tx,b,au,sc", {
		sz = { 16 },
		tx = { tx },
		b = { { 61, 40 }, { 118, 90 }, { 207, 30 }, { 20, 10 } },
		au = AUTO,
		sc = BOOL,
		base = { wrapped = true },
	})
end
gen("sz,tx,w,h,fl", {
	sz = { 16 },
	tx = { FOX .. " and keeps running far away" },
	w = { 100 },
	h = { 0 },
	fl = { "Fill", "Shrink", "Grow" },
	base = { wrapped = true, automatic = "Y" },
})

local function bounds(tx: string, sz: number, w: number, copies: number?)
	for _, fc in FACES do
		local c = cloneCase { weight = fc.weight, bounds = true, copies = copies }
		c.family, c.size, c.text, c.width = fc.family, sz, tx, w
		table.insert(cases, c)
	end
end
for _, sz in { 0, 0.4, 0.5, 1.9, 14.4, 14.5, 14.99, 99.6, 100.5, 101, 250 } do
	bounds("Hello AV world", sz, 0)
	bounds("Hello AV world", sz, 60)
end
for _, w in { -5, 0.4, 13.5, 33.3, 59.9 } do
	bounds("Hello AV world", 14, w)
end
for _, tx in NL do
	for _, w in { 0, 14, 57, 120 } do
		bounds(tx, 14, w)
	end
end
for _, w in { 0, 100, 333 } do
	bounds("Hello world, ", 14, w, 30)
	bounds("Hello world, ", 14, w, 200)
end

local function scaled(within: { number }, e: Extra?)
	local b: Extra = if e then table.clone(e) else {}
	b.within, b.wrapped, b.scaled = within, true, true
	gen("sz,tx,au,b", {
		sz = { 16 },
		tx = { FOX, "Ready", "one two \nthree four" },
		au = AUTO,
		b = { { 90, 30 }, { 40, 9 } },
		base = b,
	})
end
scaled { 500, 300 }
for _, at in { { { 100, 50 } }, { { 100, 50 }, { 0.5, 0.5 } }, { { 500, 300 }, { 1, 1 } } } do
	scaled({ 500, 300 }, { offset = at[1], anchor = at[2] })
end
scaled({ 500, 300 }, { canvas = { 900, 700 } })
scaled({ 500, 300 }, { outset = 20 })
scaled({ 200, 100 }, { smallest = 2, largest = 30 })
gen(
	"sz,tx,w,h",
	{ sz = { 16 }, tx = { "Ready" }, w = { 300 }, h = { 1, 2, 3, 4, 5, 6 }, base = { wrapped = true, scaled = true } }
)

return cases
