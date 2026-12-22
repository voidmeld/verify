--!strict

export type Face =
	{ name: string, family: string, weight: string, style: string, borrows: { string }, swaps: { string } }

local FALLBACK = "rbxasset://fonts/families/SourceSansPro.json"
local ACCENTED = "e\u{301}"
local FAMILY = "👨\u{200D}👩\u{200D}👧"
local JAPANESE = "〜東京速度制限標識と設定画面😀"
local SYMBOLS = JAPANESE .. "≡▢▣◉○◎●★☆♡♥♦⚡⛓✓"
local SHAPES = SYMBOLS .. "→←↑↓⇧⌘■□▲▶▼◀◆◇"
local BORROWED_BY_WEIGHT: { [string]: string } = {
	Regular = "ṽ",
	SemiBold = "ṽ",
	Bold = "ṽ",
	Heavy = "ṽ⌫",
}
type Family = {
	family: string,
	weights: { string },
	borrows: string?,
	clusters: { string }?,
	swaps: { [string]: { string } }?,
}
local FAMILIES: { Family } = {
	{
		family = "BuilderSans",
		weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" },
		borrows = SYMBOLS .. "□◇",
	},
	{
		family = "Fondamento",
		weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" },
		borrows = SHAPES,
		clusters = { ACCENTED },
	},
	{ family = "GothamSSm", weights = { "Medium", "Bold" }, borrows = SYMBOLS .. "⇧⌘" },
	{ family = "Guru", weights = { "Regular" }, borrows = JAPANESE },
	{ family = "LegacyArial", weights = { "Regular" } },
	{ family = "Michroma", weights = { "Regular", "Medium", "SemiBold", "Bold", "Heavy" }, borrows = SHAPES .. "ţ" },
	{
		family = "Nunito",
		weights = { "Regular", "Medium", "SemiBold", "Bold" },
		borrows = SHAPES,
		swaps = { SemiBold = { "ß" }, Bold = { "ß" } },
	},
	{ family = "RobotoMono", weights = { "Regular" }, borrows = SHAPES },
	{ family = "SourceSansPro", weights = { "Regular", "SemiBold", "Bold", "Heavy" } },
}

local EXTENDED = "°·×ßàáäçèéêëíðñóôöúüþĝĥŞşţŵÑÉṽ–—’“”•…›−→←↑↓≡⇧⌘⌫■□▢▣▲▶▸▼▾◀◆◇◉○◎●◩★☆☰♡♥♦⚡⛓✓⬡〜"
	.. "東京速度制限標識と設定画面😀"
local CLUSTERS = { ACCENTED, FAMILY }

local function borrowed(characters: string?, clusters: { string }?, weight: string): { string }
	local result: { string } = if clusters ~= nil then table.clone(clusters) else {}
	if characters == nil then
		return result
	end
	local own = if characters == JAPANESE then nil else BORROWED_BY_WEIGHT[weight]
	for _, codepoint in utf8.codes(characters .. (own or "")) do
		table.insert(result, utf8.char(codepoint))
	end
	table.insert(result, FAMILY)
	return result
end

local faces: { Face } = {}
for _, entry in FAMILIES do
	local none: { [string]: { string } } = {}
	local swaps = entry.swaps or none
	for _, weight in entry.weights do
		local swapped: { string } = swaps[weight] or {}
		table.insert(faces, {
			name = `{entry.family}-{weight}-Normal`,
			family = `rbxasset://fonts/families/{entry.family}.json`,
			weight = weight,
			style = "Normal",
			borrows = borrowed(entry.borrows, entry.clusters, weight),
			swaps = swapped,
		})
	end
end

local function named(name: string): Face
	for _, face in faces do
		if face.name == name then
			return face
		end
	end
	error(`unknown text face {name}; tools/lib/text-faces.luau lists the recorded faces`, 0)
end

local CHARACTERS: { string } = {}
for codepoint = 32, 126 do
	table.insert(CHARACTERS, utf8.char(codepoint))
end
for _, codepoint in utf8.codes(EXTENDED) do
	table.insert(CHARACTERS, utf8.char(codepoint))
end
for _, cluster in CLUSTERS do
	table.insert(CHARACTERS, cluster)
end

local TEXTS = {
	"Hello world ",
	"  Office staff affiliation  ",
	"The quick brown fox jumps over the lazy dog",
	"AV To. We, Ya? LT “r” f, P. A",
	"Score: 1,250 (+15%) — ready…",
	"W.n W.m .LL -> <- —^ ",
	"one\ntwo words\n three ",
	"MMMMM iiiii WWWWW",
	"“To” (AV) re-roll W.A.V.E. or A/B",
	"1,250 fly offices; waffles, shuffle & afford ",
	"速度制限標識と設定画面",
	"東京 速度 設定",
	"→ ▶ ◉ ⛓ ⚡",
}

return {
	faces = faces,
	named = named,
	CHARACTERS = CHARACTERS,
	TEXTS = TEXTS,
	FALLBACK = FALLBACK,
}
