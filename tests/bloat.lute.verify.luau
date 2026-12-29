--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local Checks = require "../src/checks"
local Bloat = require "../src/checks/bloat"
local Destination = require "../src/checks/markdown-destination"

type Files = { [string]: string }

local TOOL = "tools/check-bloat.luau"
local cwd = tostring(process.cwd())

local function sized(counts: { [string]: number }): Files
	local files: Files = {}
	for path, count in counts do
		files[path] = string.rep("x()\n", count)
	end
	return files
end

local function inDirectory(name: string, body: (root: string, write: (path: string, text: string) -> ()) -> ())
	Checks.temporaryDirectory.run(cwd .. "/.lute/tmp", name, function(root)
		body(root, function(path, text)
			fs.writeStringToFile(root .. "/" .. path, text)
		end)
		return true
	end)
end

local function inspect(value: unknown, files: Files, cache: Bloat.Cache?): (Bloat.Report, Bloat.Cache, { string })
	local policy, paths: { string }, reads: { string } = Bloat.policy(value), {}, {}
	for path in files do
		table.insert(paths, path)
	end
	local function text(path: string): string
		return files[path]
	end
	local report, saved = Bloat.auditCached(policy, paths, function(path)
		table.insert(reads, path)
		return files[path]
	end, text, cache)
	expect(report):toEqual(Bloat.audit(policy, paths, text))
	return report, saved, reads
end

local function audit(value: unknown, files: Files, ...: string)
	local found: { string } = {}
	for index, finding in inspect(value, files).findings do
		found[index] = `{finding.path}:{finding.line} {finding.rule} {finding.detail:match "^[^;]+"}`
	end
	expect(found):toEqual { ... }
end

local function each(values: { string }, expected: string, measure: (value: string) -> unknown)
	for _, value in values do
		expect(`{value}: {measure(value)}`):toBe(`{value}: {expected}`)
	end
end

describe("bloat check", function()
	it("matches exact paths, directories and globs without crossing a folder on one star", function()
		local function matches(pair: string): boolean
			return Bloat.matches(table.unpack(pair:split " "))
		end
		each({ "src/a.luau src/a.luau", "src/deep/a.luau src/", "src/a.verify.luau src/*.luau" }, "true", matches)
		each({ "a.luau **/*.luau", "src/deep/a.luau **/*.luau", "src/deep/a.luau src/**/a.luau" }, "true", matches)
		each({ "src/a-luau src/a.luau", "srcs/a.luau src/" }, "false", matches)
		each({ "src/deep/a.luau src/*.luau", "src/deep/b.luau src/**/a.luau" }, "false", matches)
	end)

	it("holds each file to the first matching ceiling and counts an unterminated last line", function()
		local ceilings = { { match = "**/*.verify.luau", lines = 5 }, { match = "**/*.luau", lines = 3 } }
		local policy = { exclude = { "vendor/" }, files = ceilings }
		local files = sized { ["a.luau"] = 3, ["a.verify.luau"] = 5, ["notes.md"] = 90, ["vendor/a.luau"] = 90 }
		files["empty.luau"], files["image.luau"] = "", "\0" .. string.rep("x\n", 90)
		audit(policy, files)
		files = sized { ["a.luau"] = 3, ["b.verify.luau"] = 6 }
		files["a.luau"] ..= "x()"
		local first, second = "a.luau:1 file-ceiling 4 lines exceed 3", "b.verify.luau:1 file-ceiling 6 lines exceed 5"
		audit(policy, files, first, second)
	end)

	it("lets a ratcheted file shrink only, and retires a ratchet that no longer applies", function()
		local policy = { files = { { match = "**", lines = 3 } }, ratchets = { ["old.luau"] = 8 } }
		audit(policy, sized { ["old.luau"] = 8 })
		audit(policy, sized { ["old.luau"] = 9 }, "old.luau:1 ratchet-growth 9 lines exceed the recorded 8")
		audit(policy, sized { ["old.luau"] = 6 }, "old.luau:1 ratchet-stale 6 lines are below the recorded 8")
		audit(policy, sized { ["old.luau"] = 3 }, "old.luau:1 ratchet-stale 3 lines fit the ceiling of 3")
		audit(policy, {}, "old.luau:1 ratchet-stale no checked file has this path")
	end)

	it("caps each tree and the whole repository, and refuses a tree without files", function()
		local files = sized { ["src/a.luau"] = 4, ["src/deep/b.luau"] = 4, ["srcs.md"] = 1 }
		audit({ trees = { ["src/"] = 8, ["src/deep"] = 4, ["."] = 9 } }, files)
		local root, source = ".:1 tree-ceiling 9 lines exceed 8", "src:1 tree-ceiling 8 lines exceed 7"
		audit({ trees = { src = 7, ["."] = 8 } }, files, root, source)
		audit({ trees = { gone = 5 } }, files, "gone:1 tree-empty no checked file is under this tree")
	end)

	it("measures only bare literal fields and lone braces", function()
		local literal =
			{ "\t{", "\t},", 'name = "a, \\"b\\"",', "['k'] = -1.5e-3,", "[2] = 0xFF;", "on = true,", "n = 1_000," }
		local computed =
			{ "local a = 1", "a = b,", "a = f(1),", "a = 1 + 2,", 'a = "x" .. "y",', "a = `{b}`,", "a = {", "end", "" }
		each(literal, "1", Bloat.literalShare)
		each(computed, "0", Bloat.literalShare)
		each({ "a = 1,\n\n\nf()\n" }, "0.5", Bloat.literalShare)
	end)

	it("refuses a large expanded table but not a small, compact or generated one", function()
		local dump = "return {\n" .. string.rep('\t{\n\t\tname = "a",\n\t\tcost = 3,\n\t},\n', 10) .. "}\n"
		local compact = "return {\n" .. string.rep('\trow("a", 3),\n', 40) .. "}\n"
		local policy = { literals = { match = { "**/*.luau" }, minLines = 20, share = 0.45, exempt = { "made/" } } }
		audit(policy, { ["compact.luau"] = compact, ["small.luau"] = "return {\n\ta = 1,\n}\n" })
		audit(policy, { ["made/data.luau"] = dump, ["data.json"] = dump })
		local refusal = "data.luau:1 literal-share 98% of lines spell out table literals, over 45%"
		audit(policy, { ["data.luau"] = dump }, refusal)
	end)

	it("refuses dated entries in timeless documents outside code", function()
		local policy = { dates = { match = { "docs/" }, exempt = { "docs/history.md" } } }
		local guide = "Use `2026-01-02`.\n```\n2026-01-02\n~~~\n```\nPart 12026-01-02 and 2026-13-40.\n"
		audit(policy, { ["docs/guide.md"] = guide, ["docs/history.md"] = "2026-01-02", ["notes.md"] = "2026-01-02" })
		audit(policy, { ["docs/log.md"] = "# Log\n\n- 2026-01-02: moved\n" }, "docs/log.md:3 dated-entry 2026-01-02")
	end)

	it("reuses cached files only while the policy and the content key stay the same", function()
		local limits, docs = { { match = "**/*.luau", lines = 3 } }, { match = { "docs/" } }
		local ratchets, trees = { ["legacy.luau"] = 5 }, { ["."] = 15, docs = 4 }
		local policy = { exclude = { "vendor/" }, files = limits, ratchets = ratchets, trees = trees, dates = docs }
		local files = sized { ["ok.luau"] = 2, ["big.luau"] = 4, ["legacy.luau"] = 5, ["vendor/x.luau"] = 20 }
		files["docs/a.md"], files["bin.dat"] = "Note 2026-01-02\n", "\0x\n"
		local first, cache, cold = inspect(policy, files)
		first.findings[1].detail = "changed by the caller"
		local _, warmCache, warm = inspect(policy, files, cache)
		files["ok.luau"] ..= "x()\nx()\n"
		local _, editedCache, edited = inspect(policy, files, warmCache)
		files["legacy.luau"] = nil
		local _, removedCache, removed = inspect(policy, files, editedCache)
		limits[1].lines = 2
		local _, changedCache, changed = inspect(policy, files, removedCache)
		expect({ #cold, #warm, #removed, #changed }):toEqual { 5, 0, 0, 4 }
		expect(edited):toEqual { "ok.luau" }
		expect(removedCache.entries["legacy.luau"]):toBe(nil)
		expect(changedCache.policy == removedCache.policy):toBe(false)
	end)

	it("resolves explicit HTML anchors beside headings and ignores examples", function()
		inDirectory("anchors", function(root, write)
			local lines = {
				'# <a id="Start"></a>First steps',
				"<a class='x' name='legacy-name'></a> <A ID = \"upper\">text</A>",
				'`<a id="inline"></a>` <!-- <a id="hidden"></a> --> <a data-id="data"></a> <abbr id="other">',
				'```html\n<a id="fenced"></a>\n```',
			}
			write("page.md", table.concat(lines, "\n"))
			local function always(): boolean
				return true
			end
			local function resolves(fragment: string): boolean
				return (pcall(Destination.check, root .. "/page.md", "#" .. fragment, {}, always))
			end
			each({ "start", "Start", "first-steps", "legacy-name", "upper" }, "true", resolves)
			each({ "inline", "hidden", "data", "other", "fenced", "missing" }, "false", resolves)
		end)
	end)

	it("refuses a policy that is empty, misspelled or out of range", function()
		local function refuses(value: unknown, expected: string)
			local ok, problem = pcall(Bloat.policy, value)
			expect(ok):toBe(false)
			expect(tostring(problem)):toContain(expected)
		end
		refuses(nil, "policy must be a table")
		refuses({}, "policy checks nothing")
		refuses({ file = {} }, "unknown field file;")
		refuses({ files = { { lines = 3 } } }, "files[1].match must be")
		refuses({ files = { { match = "**", lines = 1.5 } } }, "files[1].lines must be")
		refuses({ ratchets = { a = -1 } }, 'ratchets["a"] must be')
		refuses({ trees = { 5 } }, "trees must map")
		refuses({ exclude = { a = "b" } }, "exclude must be a list")
		refuses({ literals = { match = { "**" }, share = 45 } }, "literals.share must be")
		refuses({ dates = {} }, "dates.match needs")
	end)

	it("runs a policy file over tracked and new files and explains each refusal", function()
		inDirectory("bloat", function(root, write)
			local function run(...: string): process.ProcessResult
				return process.run({ tostring(process.execPath()), "run", `{cwd}/{TOOL}`, ... }, { cwd = root })
			end
			assert(process.run({ "git", "init", "-q", root }).ok)
			fs.createDirectory(root .. "/tools")
			write(".gitignore", "ignored.luau\n")
			write("tools/bloat.policy", 'return { files = { { match = "*", lines = 4 } }, trees = { ["."] = 9 } }\n')
			write("ignored.luau", string.rep("x()\n", 50))
			write("main.luau", string.rep("x()\n", 4))
			assert(process.run({ "git", "add", "main.luau" }, { cwd = root }).ok)
			local pass = run()
			expect(pass.stdout):toBe "tree . 6/9\ncheck-bloat: ok (3 files, 6 lines)\n"
			expect(pass.ok):toBe(true)
			write("new.luau", string.rep("x()\n", 5))
			local fail = run "tools/bloat.policy"
			expect(fail.exitcode):toBe(1)
			expect(fail.stdout):toContain "new.luau:1: file-ceiling 5 lines exceed 4; split or shorten the file\n"
			expect(fail.stdout):toContain ".:1: tree-ceiling 11 lines exceed 9; remove 2 from the tree\n"
			expect(fail.stdout):toContain "2 findings. Fix each, then rerun: lute run "
			expect(fail.stdout):toContain "check-bloat.luau tools/bloat.policy\n"
		end)
	end)

	it("returns the exit code and refuses a missing, failing or extra policy argument", function()
		inDirectory("bloat-policy", function(root, write)
			local policy = root .. "/bloat.policy"
			local function run(expected: string, code: number, ...: string)
				local printed: { string } = {}
				expect(Checks.bloatCli({ TOOL, ... }, function(line)
					table.insert(printed, line)
				end)):toBe(code)
				expect(table.concat(printed, "\n")):toContain(expected)
			end
			write("bloat.policy", 'return { trees = { ["."] = 1000000 } }\n')
			run("check-bloat: ok (", 0, policy)
			write("bloat.policy", "return { files = os.clock() }\n")
			run(policy .. ":1: policy ", 1, policy)
			run("missing policy file", 1, root .. "/gone.policy")
			run("usage: lute run tools/check-bloat.luau [policy file]", 1, "--help")
			run("usage:", 1, policy, "extra")
		end)
	end)
end)

return nil
