--!strict

export type Face = { name: string, family: string, weight: string, style: string }

local FAMILIES: { { family: string, weights: { string } } } = {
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

local EXTENDED = "°·×ßàáäçèéêëíðñóôöúüþĝĥŞşţŵÑÉṽ–—’“”•…›−→←↑↓≡⇧⌘⌫■□▢▣▲▶▸▼▾◀◆◇◉○◎●◩★☆☰♡♥♦⚡⛓✓⬡〜"
	.. "東京速度制限標識と設定画面😀"
local SHARED = { "e\u{301}", "👨\u{200D}👩\u{200D}👧", "ff", "fi", "fl", "ffi", "ffl" }
local LIGATURES: { [string]: { string } } = {
	BuilderSans = { "->", "-^", "–>", "–^", "—>", "—^", "<-", "<–", "<—", "^-", "^–", "^—" },
	Guru = {
		".D",
		".H",
		".L",
		".M",
		".N",
		".R",
		".S",
		".T",
		".d",
		".h",
		".l",
		".m",
		".n",
		".r",
		".s",
		".t",
		".LL",
		".RR",
		".ll",
		".rr",
	},
}

local faces: { Face } = {}
for _, entry in FAMILIES do
	for _, weight in entry.weights do
		table.insert(faces, {
			name = `{entry.family}-{weight}-Normal`,
			family = `rbxasset://fonts/families/{entry.family}.json`,
			weight = weight,
			style = "Normal",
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

local function tokens(face: Face): { string }
	local result: { string } = {}
	for codepoint = 32, 126 do
		table.insert(result, utf8.char(codepoint))
	end
	for _, codepoint in utf8.codes(EXTENDED) do
		table.insert(result, utf8.char(codepoint))
	end
	for _, token in SHARED do
		table.insert(result, token)
	end
	local family = string.match(face.name, "^(%w+)%-") or ""
	for _, token in LIGATURES[family] or {} do
		table.insert(result, token)
	end
	return result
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
	"速度制限標識と設定画面",
	"東京 速度 設定",
	"→ ▶ ◉ ⛓ ⚡",
}

return { faces = faces, named = named, tokens = tokens, TEXTS = TEXTS }
