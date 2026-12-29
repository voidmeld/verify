--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect
local fs, process = require "@std/fs", require "@std/process"
local F = require "./lib/checks-fixture"
local be, eq = F.be, F.eq

local script = tostring(process.cwd()) .. "/tools/check-agentic.luau"
local routes = "\n## Where things are\n\n| Task | Search |\n| --- | --- |\n| Review | `rg -n review` |\n"

local function run(dir: string, policy: string?): process.ProcessResult
	if policy ~= nil then
		F.write(dir, "policy", policy)
	end
	return F.runLute(dir, script, "policy")
end
local function skillMd(name: string, desc: string, body: string?): string
	return `---\nname: {name}\ndescription: {desc}\n---\n{body or ""}`
end
local function case(name: string, tag: string, body: (string) -> ())
	it(name, function()
		F.temp(tag, body, F.scratch)
	end)
end
local function failHas(dir: string, needles: { string }, pol: string?)
	local r = run(dir, pol)
	be(r.ok, false)
	F.hasAll(r.stdout, needles)
end

describe("agent instruction policy", function()
	case("checks navigation and skill identity independently of editorial checks", "routes", function(dir)
		local skill = skillMd("review", "Inspect evidence", "Keep evidence from 2026-12-07.\n")
		F.writeTree(dir, {
			["root.md"] = "[guide](guide.md)\n\n1. Keep evidence from 2026-12-07.\n",
			["guide.md"] = "[run](run.luau)\n",
			["run.luau"] = "",
			["review/SKILL.md"] = skill .. string.rep("detail ", 1000),
			policy = "checks routes\nroot root.md\nskill review/SKILL.md\ntarget run.luau\n",
		})
		be(run(dir).ok, true)
		F.writeTree(
			dir,
			{ ["guide.md"] = "[run](missing.luau)\n", ["review/SKILL.md"] = skill:gsub("name: review", "name: other") }
		)
		failHas(dir, { "broken-link missing.luau", "missing-route run.luau", "skill-frontmatter" })
	end)

	case(
		"charges exact bytes and distinguishes broken links, repeated prose, skill shape and absent routes",
		"agentic",
		function(dir)
			local root, desc = "[guide](guide.md)\n\nKeep evidence.\n" .. routes, "Load when reviewing evidence."
			local size, skill = #root + #desc, skillMd("review", desc, "1. Inspect evidence.\n## Never\n- Guess.\n")
			F.writeTree(dir, {
				["root.md"] = root,
				["guide.md"] = "[check](check.txt)\n",
				["check.txt"] = "",
				["review/SKILL.md"] = skill,
				policy = `root root.md\nbudget {size}\ndoc guide.md\nskill review/SKILL.md\ntarget check.txt\n`,
			})
			local pass = run(dir)
			be(pass.ok, true)
			expect(pass.stdout):toContain(`{size}/{size}`)
			F.writeTree(dir, {
				["root.md"] = root .. "[missing](gone.md)\n",
				["guide.md"] = "",
				["review/SKILL.md"] = skill:gsub("name: review", "name: wrong") .. "Keep evidence.\n",
			})
			failHas(dir, { "broken-link", "missing-route", "duplicate-sentence", "skill-frontmatter", "cold-budget" })
		end
	)

	case("charges skill descriptions per skills folder and only the largest folder", "skill-folders", function(dir)
		local root = "[check](check.txt)\n\nKeep evidence.\n" .. routes
		local review, land = "Load when reviewing evidence.", "Load when landing a reviewed change."
		local pointer, long = "Use when this adapter reviews.", string.rep("x", 80) .. " when this adapter lands."
		local function add(folder: string, name: string, desc: string)
			F.write(
				dir,
				`{folder}/{name}/SKILL.md`,
				skillMd(name, desc, `1. Inspect {folder} {name} evidence.\n## Never\n- Guess {folder} {name}.\n`)
			)
		end
		local function check(ok: boolean, budget: number, listed: { string }, needles: { string })
			local lines = { `root root.md\nbudget {budget}\ntarget check.txt` }
			for _, p in listed do
				table.insert(lines, "skill " .. p)
			end
			local r = run(dir, table.concat(lines, "\n") .. "\n")
			be(r.ok, ok)
			F.hasAll(r.stdout, needles)
		end
		F.writeTree(dir, { ["root.md"] = root, ["check.txt"] = "" })
		add("one/skills", "review", review)
		add("one/skills", "land", land)
		local first, folder = { "one/skills/review/SKILL.md", "one/skills/land/SKILL.md" }, #review + #land
		local single = #root + folder
		check(true, single, first, { `cold-context {single}/{single} bytes with one/skills descriptions {folder}\n` })
		check(false, single - 1, first, {
			`root.md:1: cold-budget {single}/{single - 1} bytes from root.md {#root}, one/skills descriptions {folder} charged\n`,
		})
		add("two/skills", "review", review)
		add("two/skills", "land", land)
		check(
			true,
			single,
			{ first[1], first[2], "two/skills/review/SKILL.md", "two/skills/land/SKILL.md" },
			{ `cold-context {single}/{single} bytes with one/skills descriptions {folder}\n` }
		)
		fs.removeDirectory(dir .. "/two", { recursive = true })
		add("two/skills", "review", pointer)
		local mixed = { first[1], first[2], "two/skills/review/SKILL.md" }
		check(
			true,
			single + #pointer - 1,
			mixed,
			{ `cold-context {single}/{single + #pointer - 1} bytes with one/skills descriptions {folder}\n` }
		)
		check(false, single - 1, mixed, {
			`root.md:1: cold-budget {single}/{single - 1} bytes from root.md {#root}, one/skills descriptions {folder} charged, two/skills descriptions {#pointer} not charged\n`,
		})
		add("two/skills", "land", long)
		local every = { first[1], first[2], mixed[3], "two/skills/land/SKILL.md" }
		check(
			true,
			4096,
			every,
			{ `cold-context {#root + #pointer + #long}/4096 bytes with two/skills descriptions {#pointer + #long}\n` }
		)
		F.writeTree(
			dir,
			{ ["two/skills/review/SKILL.md"] = skillMd("review", "Review."), ["two/skills/extra/SKILL.md"] = "" }
		)
		check(false, 4096, every, {
			"two/skills/review/SKILL.md:3: skill-trigger no when",
			"two/skills/review/SKILL.md:5: skill-procedure",
			"two/skills/extra/SKILL.md:1: unlisted-skill",
			"3 findings.",
		})
	end)

	case(
		"flags long sentences, unattributed dates, cold procedures, search-less routes, unlisted skills and unlinked references, then names the rerun",
		"legible",
		function(dir)
			local root = "[guide](guide.md)\n\nOwner 2026-12-07: keep evidence.\n" .. routes
			local pol = "root root.md\nbudget 4096\ndoc guide.md\nskill skills/review/SKILL.md\ntarget check.txt\n"
			F.writeTree(dir, {
				["root.md"] = root,
				["guide.md"] = "[check](check.txt)\n",
				["check.txt"] = "",
				["skills/review/SKILL.md"] = skillMd(
					"review",
					"Load when reviewing evidence.",
					"1. Read the [detail](references/detail.md).\n## Never\n- Guess.\n"
				),
				["skills/review/references/detail.md"] = "Detail.\n",
				policy = pol,
			})
			be(run(dir).ok, true)
			F.writeTree(dir, {
				["root.md"] = root:gsub("`rg %-n review`", "review") .. "1. Released 2026-12-07.\n\n" .. string.rep(
					"word ",
					40
				) .. "end.\n",
				["skills/other/SKILL.md"] = "",
				["skills/review/references/extra.md"] = "Extra.\n",
			})
			failHas(dir, {
				"root.md:9: route-search",
				"root.md:10: calendar-date 2026-12-07",
				"root.md:10: cold-procedure",
				"root.md:12: long-sentence 41/40 words",
				"skills/other/SKILL.md:1: unlisted-skill",
				"skills/review/references/extra.md:1: skill-reference not linked from skills/review/SKILL.md",
				"6 findings.",
				"then rerun: lute run " .. script .. " policy",
			})
			failHas(dir, { "policy:6: unknown field colder", "then rerun:" }, pol .. "colder root.md\n")
		end
	)

	case(
		"refuses a skill shipped by a pinned library until a listed skill points at it",
		"library-skills",
		function(dir)
			local pol = "root root.md\nbudget 4096\ntarget run.luau\nskill skills/lane/SKILL.md\nlibrary vendor/\n"
			F.writeTree(dir, {
				["vendor/widgets@1a2b/skills/use-widgets/SKILL.md"] = "---\nname: use-widgets\n---\n",
				["skills/lane/SKILL.md"] = skillMd("lane", "Work a lane."),
				["root.md"] = "Keep evidence.\n" .. routes,
				["run.luau"] = "",
				policy = pol,
			})
			failHas(dir, { "vendor/widgets@1a2b/skills/use-widgets/SKILL.md:1: library-skill not exposed" })
			F.write(
				dir,
				"skills/use-widgets/SKILL.md",
				skillMd(
					"use-widgets",
					"Build widget screens.",
					"\nRead the widgets package skill at skills/use-widgets/SKILL.md.\n"
				)
			)
			eq(run(dir, pol .. "skill skills/use-widgets/SKILL.md\n").stdout:find("library-skill", 1, true), nil)
		end
	)

	case("audits every reachable document unless excluded and reads inline code as one word", "reachable", function(dir)
		local pol = "root root.md\nbudget 4096\ntarget run.luau\n"
		F.writeTree(dir, {
			["root.md"] = "[guide](guide.md), [other](other.md) and [notes](notes/study.md)\n\nKeep evidence.\n"
				.. routes,
			["guide.md"] = "Use `x? y` here. [run](run.luau)\n",
			["other.md"] = "Avoid `x? y` here.\n",
			["notes/study.md"] = "Published 2026-12-07.\n",
			["run.luau"] = "",
			policy = pol,
		})
		failHas(
			dir,
			{ "guide.md:1: unlisted-doc", "other.md:1: unlisted-doc", "notes/study.md:1: unlisted-doc", "3 findings." }
		)
		be(run(dir, pol .. "doc guide.md\ndoc other.md\nexclude notes/\n").ok, true)
	end)
end)
return nil
