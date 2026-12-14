--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local Checks = require "../src/checks"

local Temporary = Checks.temporaryDirectory
local script = tostring(process.cwd()) .. "/tools/check-agentic.luau"
local routes = "\n## Where things are\n\n| Task | Search |\n| --- | --- |\n| Review | `rg -n review` |\n"
describe("agent instruction policy", function()
	it("checks navigation and skill identity independently of editorial checks", function()
		local command = { "lute", "run", script, "policy" }
		Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "routes", function(dir)
			fs.createDirectory(dir .. "/review")
			fs.writeStringToFile(dir .. "/root.md", "[guide](guide.md)\n\n1. Keep evidence from 2026-12-07.\n")
			fs.writeStringToFile(dir .. "/guide.md", "[run](run.luau)\n")
			fs.writeStringToFile(dir .. "/run.luau", "")
			local skill = "---\nname: review\ndescription: Inspect evidence\n---\nKeep evidence from 2026-12-07.\n"
			fs.writeStringToFile(dir .. "/review/SKILL.md", skill .. string.rep("detail ", 1000))
			fs.writeStringToFile(
				dir .. "/policy",
				"checks routes\nroot root.md\nskill review/SKILL.md\ntarget run.luau\n"
			)
			expect(process.run(command, { cwd = dir }).ok):toBe(true)
			fs.writeStringToFile(dir .. "/guide.md", "[run](missing.luau)\n")
			fs.writeStringToFile(dir .. "/review/SKILL.md", skill:gsub("name: review", "name: other"))
			local fail = process.run(command, { cwd = dir })
			expect(fail.ok):toBe(false)
			for _, rule in { "broken-link missing.luau", "missing-route run.luau", "skill-frontmatter" } do
				expect(fail.stdout:find(rule, 1, true) ~= nil):toBe(true)
			end
			return true
		end)
	end)
	it("charges exact bytes and distinguishes broken links, repeated prose, skill shape and absent routes", function()
		local command = { "lute", "run", script, "policy" }
		Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "agentic", function(dir)
			local root = "[guide](guide.md)\n\nKeep evidence.\n" .. routes
			local desc = "Load when reviewing evidence."
			local size = #root + #desc
			fs.createDirectory(dir .. "/review")
			fs.writeStringToFile(dir .. "/root.md", root)
			fs.writeStringToFile(dir .. "/guide.md", "[check](check.txt)\n")
			fs.writeStringToFile(dir .. "/check.txt", "")
			local skill = "---\nname: review\ndescription: "
				.. desc
				.. "\n---\n1. Inspect evidence.\n## Never\n- Guess.\n"
			fs.writeStringToFile(dir .. "/review/SKILL.md", skill)
			fs.writeStringToFile(
				dir .. "/policy",
				"root root.md\nbudget " .. size .. "\ndoc guide.md\nskill review/SKILL.md\ntarget check.txt\n"
			)
			local pass = process.run(command, { cwd = dir })
			expect(pass.ok):toBe(true)
			expect(pass.stdout:find(size .. "/" .. size, 1, true) ~= nil):toBe(true)
			fs.writeStringToFile(dir .. "/root.md", root .. "[missing](gone.md)\n")
			fs.writeStringToFile(dir .. "/guide.md", "")
			fs.writeStringToFile(
				dir .. "/review/SKILL.md",
				skill:gsub("name: review", "name: wrong") .. "Keep evidence.\n"
			)
			local fail = process.run(command, { cwd = dir })
			expect(fail.ok):toBe(false)
			for _, rule in { "broken-link", "missing-route", "duplicate-sentence", "skill-frontmatter", "cold-budget" } do
				expect(fail.stdout:find(rule, 1, true) ~= nil):toBe(true)
			end
			return true
		end)
	end)
	it("charges skill descriptions per skills folder and only the largest folder", function()
		local command = { "lute", "run", script, "policy" }
		Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "skill-folders", function(dir)
			local root = "[check](check.txt)\n\nKeep evidence.\n" .. routes
			local review = "Load when reviewing evidence."
			local land = "Load when landing a reviewed change."
			local pointer = "Use when this adapter reviews."
			local long = string.rep("x", 80) .. " when this adapter lands."
			local function skill(folder: string, name: string, desc: string)
				fs.createDirectory(dir .. "/" .. folder .. "/" .. name, { makeParents = true })
				fs.writeStringToFile(
					dir .. "/" .. folder .. "/" .. name .. "/SKILL.md",
					"---\nname: "
						.. name
						.. "\ndescription: "
						.. desc
						.. "\n---\n1. Inspect "
						.. folder
						.. " "
						.. name
						.. " evidence.\n## Never\n- Guess "
						.. folder
						.. " "
						.. name
						.. ".\n"
				)
			end
			local function check(budget: number, listed: { string })
				local policy = "root root.md\nbudget " .. budget .. "\ntarget check.txt\n"
				for _, path in listed do
					policy ..= "skill " .. path .. "\n"
				end
				fs.writeStringToFile(dir .. "/policy", policy)
				return process.run(command, { cwd = dir })
			end
			local function has(output: string, text: string, ...: number): boolean
				return output:find(text:format(...), 1, true) ~= nil
			end
			fs.writeStringToFile(dir .. "/root.md", root)
			fs.writeStringToFile(dir .. "/check.txt", "")
			skill("one/skills", "review", review)
			skill("one/skills", "land", land)
			local first = { "one/skills/review/SKILL.md", "one/skills/land/SKILL.md" }
			local folder = #review + #land
			local single = #root + folder

			local one = check(single, first)
			expect(one.ok):toBe(true)
			expect(
				has(one.stdout, "cold-context %d/%d bytes with one/skills descriptions %d\n", single, single, folder)
			):toBe(true)
			local tight = check(single - 1, first)
			expect(tight.ok):toBe(false)
			expect(
				has(
					tight.stdout,
					"root.md:1: cold-budget %d/%d bytes from root.md %d, one/skills descriptions %d charged\n",
					single,
					single - 1,
					#root,
					folder
				)
			):toBe(true)

			skill("two/skills", "review", review)
			skill("two/skills", "land", land)
			local same = check(single, { first[1], first[2], "two/skills/review/SKILL.md", "two/skills/land/SKILL.md" })
			expect(same.ok):toBe(true)
			expect(
				has(same.stdout, "cold-context %d/%d bytes with one/skills descriptions %d\n", single, single, folder)
			):toBe(true)

			fs.removeDirectory(dir .. "/two", { recursive = true })
			skill("two/skills", "review", pointer)
			local mixed = { first[1], first[2], "two/skills/review/SKILL.md" }
			local formerSum = single + #pointer
			local larger = check(formerSum - 1, mixed)
			expect(larger.ok):toBe(true)
			expect(
				has(
					larger.stdout,
					"cold-context %d/%d bytes with one/skills descriptions %d\n",
					single,
					formerSum - 1,
					folder
				)
			):toBe(true)

			local over = check(single - 1, mixed)
			expect(over.ok):toBe(false)
			expect(
				has(
					over.stdout,
					"root.md:1: cold-budget %d/%d bytes from root.md %d, one/skills descriptions %d charged, two/skills descriptions %d not charged\n",
					single,
					single - 1,
					#root,
					folder,
					#pointer
				)
			):toBe(true)

			skill("two/skills", "land", long)
			local every = { first[1], first[2], mixed[3], "two/skills/land/SKILL.md" }
			local swapped = check(4096, every)
			expect(swapped.ok):toBe(true)
			expect(
				has(
					swapped.stdout,
					"cold-context %d/4096 bytes with two/skills descriptions %d\n",
					#root + #pointer + #long,
					#pointer + #long
				)
			):toBe(true)

			fs.writeStringToFile(dir .. "/two/skills/review/SKILL.md", "---\nname: review\ndescription: Review.\n---\n")
			fs.createDirectory(dir .. "/two/skills/extra")
			fs.writeStringToFile(dir .. "/two/skills/extra/SKILL.md", "")
			local shaped = check(4096, every)
			expect(shaped.ok):toBe(false)
			for _, finding in
				{
					"two/skills/review/SKILL.md:3: skill-trigger no when",
					"two/skills/review/SKILL.md:5: skill-procedure",
					"two/skills/extra/SKILL.md:1: unlisted-skill",
					"3 findings.",
				}
			do
				expect(has(shaped.stdout, finding)):toBe(true)
			end
			return true
		end)
	end)
	it(
		"flags long sentences, unattributed dates, cold procedures, search-less routes, unlisted skills and unlinked references, then names the rerun",
		function()
			local command = { "lute", "run", script, "policy" }
			Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "legible", function(dir)
				local root = "[guide](guide.md)\n\nOwner 2026-12-07: keep evidence.\n" .. routes
				fs.createDirectory(dir .. "/skills")
				fs.createDirectory(dir .. "/skills/review")
				fs.createDirectory(dir .. "/skills/review/references")
				fs.writeStringToFile(dir .. "/root.md", root)
				fs.writeStringToFile(dir .. "/guide.md", "[check](check.txt)\n")
				fs.writeStringToFile(dir .. "/check.txt", "")
				fs.writeStringToFile(
					dir .. "/skills/review/SKILL.md",
					"---\nname: review\ndescription: Load when reviewing evidence.\n---\n"
						.. "1. Read the [detail](references/detail.md).\n## Never\n- Guess.\n"
				)
				fs.writeStringToFile(dir .. "/skills/review/references/detail.md", "Detail.\n")
				local policy =
					"root root.md\nbudget 4096\ndoc guide.md\nskill skills/review/SKILL.md\ntarget check.txt\n"
				fs.writeStringToFile(dir .. "/policy", policy)
				local pass = process.run(command, { cwd = dir })
				expect(pass.ok):toBe(true)
				local long = string.rep("word ", 40) .. "end.\n"
				fs.writeStringToFile(
					dir .. "/root.md",
					root:gsub("`rg %-n review`", "review") .. "1. Released 2026-12-07.\n\n" .. long
				)
				fs.createDirectory(dir .. "/skills/other")
				fs.writeStringToFile(dir .. "/skills/other/SKILL.md", "")
				fs.writeStringToFile(dir .. "/skills/review/references/extra.md", "Extra.\n")
				local fail = process.run(command, { cwd = dir })
				expect(fail.ok):toBe(false)
				for _, finding in
					{
						"root.md:9: route-search",
						"root.md:10: calendar-date 2026-12-07",
						"root.md:10: cold-procedure",
						"root.md:12: long-sentence 41/40 words",
						"skills/other/SKILL.md:1: unlisted-skill",
						"skills/review/references/extra.md:1: skill-reference not linked from skills/review/SKILL.md",
						"6 findings.",
						"then rerun: lute run " .. script .. " policy",
					}
				do
					expect(fail.stdout:find(finding, 1, true) ~= nil):toBe(true)
				end
				fs.writeStringToFile(dir .. "/policy", policy .. "colder root.md\n")
				local refused = process.run(command, { cwd = dir })
				expect(refused.ok):toBe(false)
				expect(refused.stdout:find("policy:6: unknown field colder", 1, true) ~= nil):toBe(true)
				expect(refused.stdout:find("then rerun:", 1, true) ~= nil):toBe(true)
				return true
			end)
		end
	)
	it("refuses a skill shipped by a pinned library until a listed skill points at it", function()
		local command = { "lute", "run", script, "policy" }
		Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "library-skills", function(dir)
			fs.createDirectory(dir .. "/vendor")
			fs.createDirectory(dir .. "/vendor/widgets@1a2b")
			fs.createDirectory(dir .. "/vendor/widgets@1a2b/skills")
			fs.createDirectory(dir .. "/vendor/widgets@1a2b/skills/use-widgets")
			fs.writeStringToFile(
				dir .. "/vendor/widgets@1a2b/skills/use-widgets/SKILL.md",
				"---\nname: use-widgets\n---\n"
			)
			fs.createDirectory(dir .. "/skills")
			fs.createDirectory(dir .. "/skills/lane")
			fs.writeStringToFile(dir .. "/skills/lane/SKILL.md", "---\nname: lane\ndescription: Work a lane.\n---\n")
			fs.writeStringToFile(dir .. "/root.md", "Keep evidence.\n" .. routes)
			fs.writeStringToFile(dir .. "/run.luau", "")
			local policy = "root root.md\nbudget 4096\ntarget run.luau\nskill skills/lane/SKILL.md\nlibrary vendor/\n"
			fs.writeStringToFile(dir .. "/policy", policy)
			local fail = process.run(command, { cwd = dir })
			expect(fail.ok):toBe(false)
			expect(
				fail.stdout:find(
					"vendor/widgets@1a2b/skills/use-widgets/SKILL.md:1: library-skill not exposed",
					1,
					true
				) ~= nil
			):toBe(true)
			fs.createDirectory(dir .. "/skills/use-widgets")
			fs.writeStringToFile(
				dir .. "/skills/use-widgets/SKILL.md",
				"---\nname: use-widgets\ndescription: Build widget screens.\n---\n\nRead the widgets package skill at skills/use-widgets/SKILL.md.\n"
			)
			fs.writeStringToFile(dir .. "/policy", policy .. "skill skills/use-widgets/SKILL.md\n")
			local pass = process.run(command, { cwd = dir })
			expect(pass.stdout:find("library-skill", 1, true) == nil):toBe(true)
			return true
		end)
	end)
	it("audits every reachable document unless excluded and reads inline code as one word", function()
		local command = { "lute", "run", script, "policy" }
		Temporary.run(tostring(process.cwd()) .. "/.lute/tmp", "reachable", function(dir)
			local root = "[guide](guide.md), [other](other.md) and [notes](notes/study.md)\n\nKeep evidence.\n"
				.. routes
			fs.createDirectory(dir .. "/notes")
			fs.writeStringToFile(dir .. "/root.md", root)
			fs.writeStringToFile(dir .. "/guide.md", "Use `x? y` here. [run](run.luau)\n")
			fs.writeStringToFile(dir .. "/other.md", "Avoid `x? y` here.\n")
			fs.writeStringToFile(dir .. "/notes/study.md", "Published 2026-12-07.\n")
			fs.writeStringToFile(dir .. "/run.luau", "")
			local policy = "root root.md\nbudget 4096\ntarget run.luau\n"
			fs.writeStringToFile(dir .. "/policy", policy)
			local fail = process.run(command, { cwd = dir })
			expect(fail.ok):toBe(false)
			for _, finding in
				{
					"guide.md:1: unlisted-doc",
					"other.md:1: unlisted-doc",
					"notes/study.md:1: unlisted-doc",
					"3 findings.",
				}
			do
				expect(fail.stdout:find(finding, 1, true) ~= nil):toBe(true)
			end
			fs.writeStringToFile(dir .. "/policy", policy .. "doc guide.md\ndoc other.md\nexclude notes/\n")
			local pass = process.run(command, { cwd = dir })
			expect(pass.ok):toBe(true)
			return true
		end)
	end)
end)

return nil
