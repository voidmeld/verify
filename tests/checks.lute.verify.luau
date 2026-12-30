--!strict

local Test = require "./harness"
local it, expect = Test.it, Test.expect
local F = require "./lib/checks-fixture"
local eq, be, noop, val = F.eq, F.be, F.noop, F.val
local fs, path, parser = require "@std/fs", require "@std/path", require "@std/syntax/parser"
local Checks = require "../src/checks"
local Denylist = require "../src/checks/denylist"
local BoundaryLint = require "../src/checks/boundary-lint"
local SpecificationLint = require "../src/checks/specification-lint"
local Consumer = require "../src/consumer"
local Corpus = require "../src/lute/corpus"
local Comments = require "../src/checks/comments"
local Provenance = require "../src/checks/provenance"
local Surface = require "../src/checks/surface"

local function fCase(name: string, body: (string) -> ())
	it(name, function()
		F.temp("checks-spec", body)
	end)
end
local function parse(source: string)
	return parser.parse(source).root
end

it("passes the complete maintained file list to one parallel lint invocation", function()
	local lint, paths, cmds: { { string } } = require "../src/checks/lint-repository", {}, {}
	for i = 1, 241 do
		table.insert(paths, "sources/file " .. i .. ".luau")
	end
	lint(function(argv)
		table.insert(cmds, argv)
		return { ok = true, stderr = "", stdout = if argv[1] == "git" then table.concat(paths, "\0") else "" }
	end, val(true))
	local first = assert(table.find(cmds[2], paths[1]))
	eq({ #cmds, table.find(cmds[2], "--sequential") }, { 2, nil })
	eq(table.move(cmds[2], first, #cmds[2], 1, {}), paths)
end)

it("lint distinguishes type escapes from ordinary identifiers and text", function()
	local tb = Checks.lintRules.typeBoundaries.lint
	local s1, s2, s3 = "local any = 'any :: number' -- any", "local x: { any } = {}", "return (1 :: number) :: number"
	eq({ #tb(parse(s1), nil), #tb(parse(s2), nil), #tb(parse(s3), nil) }, { 0, 1, 2 })
end)

it("lint checks strict directives and comments through the end of file", function()
	local sd = Checks.lintRules.sourceDirectives.inspect
	local a, b = "--!strict\nreturn '-- text'\n", "--!strict\n--!native\nreturn 1\n-- trailing"
	eq({ #sd(a, nil), #sd(b, nil), #sd("--!strict\n--!nocheck\n", nil), #sd("-- explanation", nil) }, { 0, 1, 1, 2 })
end)

fCase("checks walk sorts files skips subtrees and reports lines", function(root)
	F.writeTree(root, { ["b.luau"] = "b", ["a/nested.luau"] = "nested", ["a/ignore.txt"] = "text" })
	local files = Checks.walk.files(root, { ".luau" })
	local skip = Checks.walk.pathsSkipping(root, { "" }, function(rel, kind)
		return rel == "a" and kind == "dir"
	end)
	eq({
		#files,
		files[1].contents,
		#skip,
		Checks.walk.lineOf("a\nb\nc", 5),
		#Checks.walk.paths(root .. "/absent", { "" }),
	}, { 2, "nested", 1, 3, 0 })
end)

fCase("lint identifies host calls and harness style at their source lines", function(root)
	local src = "--!strict\nlocal Test = {}\nTest.it(os.clock())"
	local tree, rule = parse(src), SpecificationLint(Consumer.generic, true)
	F.writeTree(root, { ["portable.verify.luau"] = src, ["host.lute.verify.luau"] = src })
	local f = rule.lint(tree, path.join(root, "portable.verify.luau"))
	local h, m =
		#rule.lint(tree, path.join(root, "host.lute.verify.luau")), #rule.lint(tree, path.join(root, "module.luau"))
	eq({ #f, f[1].location.beginLine, h, m }, { 2, 3, 1, 0 })
end)

fCase("lint reports boundary matches only inside the configured source root", function(root)
	local src = "--!strict\nreturn os.clock()"
	F.write(root, "core/case.luau", src)
	local rule = BoundaryLint {
		{ root = root .. "/core", rules = { { pattern = "os.clock", plain = true, why = "Inject the clock" } } },
	}
	local tree = parse(src)
	local f = rule.lint(tree, path.join(root, "core", "case.luau"))
	eq(
		{ #f, f[1].location.beginLine, f[1].message, #rule.lint(tree, path.join(root, "core-extra", "case.luau")) },
		{ 1, 2, "Inject the clock", 0 }
	)
end)

it("checks temporary directory cleans exceptions and rejects traversal", function()
	local allocated = ""
	local ok, fail = pcall(function()
		F.temp("checks-spec", function(root)
			allocated = root
			F.write(root, "evidence", "x")
			error("body failed", 0)
		end)
	end)
	local esc = pcall(Checks.temporaryDirectory.run, Checks.temporaryDirectory.root(), "../escape", val(true))
	eq({ ok, fs.exists(allocated), esc }, { false, false, false })
	expect(tostring(fail)):toContain "body failed"
end)

it("checks denylist preserves lines applies literal masks and scoped exemptions", function()
	local scan = Checks.denylist.scan
	local rules: { Denylist.Rule } = { { pattern = "secret", why = "private" } }
	local ex: { Denylist.Rule } = { { pattern = "secret", why = "private", exempt = { a = "reviewed" } } }
	local lit: { Denylist.Rule } = { { pattern = "a.b", plain = true, why = "literal" } }
	local sc: { Denylist.Rule } =
		{ { pattern = "value%d+", why = "private", allMatches = true, exempt = { ["a:value1"] = "fixture" } } }
	expect(scan("a", "safe\nsecret", rules)[1]):toContain "a:2:"
	local a = {
		#scan("a", "safe", rules),
		#scan("a", "secret", rules, { a = { "secret" } }),
		#scan("b", "secret", rules, { a = { "secret" } }),
		#scan("a", "secret", ex),
	}
	local b = {
		#scan("a", "aXb", lit),
		#scan("a", "value1", sc),
		#scan("a", "value1 value2 value3", sc),
		#scan("b", "value1", sc),
	}
	eq({ a, b }, { { 0, 0, 1, 0 }, { 0, 0, 2, 1 } })
end)

fCase("checks boundary rejects empty and forbidden roots with configured exclusions", function(root)
	local rules: { Denylist.Rule }, b = { { pattern = "HOST", why = "host" } }, Checks.boundary
	local r1 = #b { root = root, rules = rules }
	F.write(root, "pure.luau", "return 1")
	local r2 = #b { root = root, rules = rules }
	F.write(root, "sample.verify.luau", "HOST")
	local r3, r4, r5 =
		#b { root = root, rules = rules },
		#b { root = root, rules = rules, exclude = "%.verify%.luau$" },
		#b { root = root .. "/absent", rules = rules, allowMissing = true }
	eq({ r1, r2, r3, r4, r5 }, { 1, 0, 1, 0, 0 })
end)

fCase("checks manifest detects omissions duplicates order and writes discovery", function(root)
	F.writeTree(root, { ["b.verify.luau"] = "return nil", ["a.verify.luau"] = "return nil" })
	local rules: { Corpus.Rule }, tm = { { root = root, pattern = "%.verify%.luau$" } }, Checks.testManifest
	local e, m = { root .. "/a.verify.luau", root .. "/b.verify.luau" }, root .. "/manifest.luau"
	local got = {
		#tm { path = m, rules = rules, entries = e },
		#tm { path = "manifest", rules = rules, entries = { e[2], e[1] } },
		#tm { path = "manifest", rules = rules, entries = { e[1], e[1] } },
		#tm { path = "manifest", rules = rules, entries = {} },
		#tm { path = m, rules = rules, write = true },
	}
	eq(got, { 0, 2, 1, 2, 0 })
	expect(fs.readFileToString(m)):toContain(e[2])
end)

fCase("checks public surface detects undocumented stale failed and nested exports", function(root)
	local api, more = root .. "/api.md", root .. "/more.md"
	local pkgs: { Surface.Package } = { { prefix = "Sample", entry = root .. "/init.luau", load = val { run = noop } } }
	local function surf(docs: string | { string }): { string }
		return Checks.publicSurface { docs = docs, packages = pkgs }
	end
	F.writeTree(root, { ["init.luau"] = "export type Item = string\nreturn {}", ["api.md"] = "### `Sample.run`\n" })
	local ok = #surf(api)
	F.write(root, "api.md", "### `Sample.stale`\n")
	local stale = #surf(api)
	F.writeTree(root, { ["api.md"] = "### `Sample.run`\n", ["more.md"] = "### `Sample.stop`\n" })
	pkgs[1].load = val { run = noop, stop = noop }
	local pages = { api, more }
	eq({ ok, stale, #surf(pages), (pcall(surf, {})) }, { 0, 2, 0, false })
	eq(surf(api), { "Sample.stop is exported but undocumented" })
	F.write(root, "more.md", "### `Sample.stop`\n### `Sample.run`\n")
	eq(surf(pages), { `Sample.run is documented in {api} and {more}` })
	F.write(root, "api.md", "`Sample.nested.call` `Sample.Item`\n")
	pkgs[1].load = val { nested = { call = noop } }
	be(#Checks.publicSurface {
		docs = api,
		packages = pkgs,
		recursive = true,
		codeReferences = true,
		includeTypes = true,
	}, 0)
	pkgs[1].load = function(): unknown
		error "load refused"
	end
	be(#surf(api) > 0, true)
end)

fCase("checks comments handle interpolation directives licenses and reversible rewriting", function(root)
	local file, toml, cm = root .. "/code.luau", root .. "/config.toml", Checks.comments
	local cfg: Comments.Config = { files = { file }, allowed = { "^%-%-!" } }
	local lic = { "Copyright", "Permission" }
	F.write(
		root,
		"code.luau",
		"--!strict\nlocal quoted = '-- ordinary text'\nlocal value = `{(function() -- forbidden\nreturn 1 end)()}`\n-- tail\n"
	)
	local c1, c2, c3 = #cm(cfg), #cm { files = { file }, allowed = cfg.allowed, write = true }, #cm(cfg)
	expect(fs.readFileToString(file)):toContain "-- ordinary text"
	F.write(root, "code.luau", "local text = '\u{e9}' --[[same]] --[[same]]\nreturn text\n")
	local c4 = #cm(cfg)
	cm { files = { file }, write = true }
	local c5 = #cm(cfg)
	F.write(root, "code.luau", "-- Copyright\nreturn 1\n")
	local c6 = #cm { files = { file }, licenseFragments = lic }
	F.write(root, "code.luau", "--[[Copyright Permission]]\nreturn 1\n")
	local c7 = #cm { files = { file }, licenseFragments = lic }
	F.write(root, "config.toml", "text = '# literal' # forbidden\n#! permitted only as first bytes\n")
	local c8 = #cm { configFiles = { toml } }
	cm { configFiles = { toml }, write = true }
	eq({ c1, c2, c3, c4, c5, c6, c7, c8 }, { 2, 0, 0, 2, 0, 1, 0, 2 })
	expect(fs.readFileToString(toml)):toContain "'# literal'"
end)

fCase("checks comments skip only sources whose comments are all allowed directives", function(root)
	local cfg: Comments.Config =
		{ files = { root .. "/code.luau" }, allowed = { "^%-%-![A-Za-z]+" }, lineDirectives = true }
	local counts: { number } = {}
	for i, source in { "--!strict\n", "return 1 --!strict\n", "--!strict\n--[[x]]\n", "return '--'\n", "return 1 -- x" } do
		F.write(root, "code.luau", source)
		counts[i] = #Checks.comments(cfg)
	end
	eq(counts, { 0, 1, 1, 0, 1 })
	F.write(root, "code.luau", "--!strict\nlocal x = (\n")
	expect(pcall(Checks.comments, cfg)):toBe(false)
end)

fCase("checks leakage and type policy honor git selection and ignored files", function(root)
	F.gitInit(root, true)
	F.writeTree(root, { [".gitignore"] = "ignored.luau\n", ["tracked.luau"] = "--!strict\nreturn 1\n" })
	F.git(root, "add", ".")
	F.writeTree(root, { ["fresh.luau"] = "--!strict\nlocal x: any = 'private'\n", ["ignored.luau"] = "private" })
	local rules: { Denylist.Rule }, na = { { pattern = "private", why = "private" } }, Checks.noAny
	local got = {
		#Checks.leakage { root = root, rules = rules },
		#Checks.leakage { root = root, rules = rules, untracked = true },
		#na { root = root },
		#na { root = root, untracked = true },
	}
	for _, step in
		{
			{ "fresh.luau", "--!nonstrict\nreturn 1\n" },
			{ "fresh.luau", "--!strict\nreturn (1 :: number)\n" },
			{ "escape.lua", "--!strict\nreturn (1 :: unknown)\n" },
		}
	do
		F.write(root, step[1], step[2])
		table.insert(got, #na { root = root, untracked = true })
	end
	local cast = "--!strict\nreturn (1 :: number)\n"
	F.writeTree(root, { ["src/kept.luau"] = cast, ["src/vendor/copied.luau"] = cast, ["srcs/beside.luau"] = cast })
	local scoped = na { root = root, untracked = true, include = { "src" }, exempt = { "src/vendor/" } }
	eq(got, { 0, 1, 0, 1, 2, 1, 2 })
	eq({ #scoped, #na { root = root, untracked = true, exempt = { "src", "srcs" } } }, { 1, 2 })
	expect(scoped[1]):toContain "src/kept.luau:2"
end)

fCase("checks spec style rejects colon registration and dotted harness calls", function(root)
	F.gitInit(root)
	F.writeTree(root, {
		["compact.verify.luau"] = "--!strict\nlocal describe, it, expect = T.describe, T.it, T.expect\ndescribe('a', function()\n\tit('b', function()\n\t\texpect(1):toBe(1)\n\tend)\nend)\n",
		["colon.verify.luau"] = "--!strict\nsuite:case('b', function(context)\n\tcontext\n\t\t:expect(1)\nend)\n",
		["dotted.verify.luau"] = "--!strict\nTest.it('b', function()\n\tTest.expect(1):toBe(1)\nend)\n",
		["module.luau"] = "--!strict\nreturn suite:case\n",
	})
	F.git(root, "add", ".")
	local f = Checks.specStyle { root = root }
	local ex =
		Checks.specStyle { root = root, exclude = { ["colon.verify.luau"] = true, ["dotted.verify.luau"] = true } }
	eq({ #f, #ex }, { 4, 0 })
	F.hasAll(table.concat(f, "\n"), { "colon.verify.luau:2", "dotted.verify.luau:2" })
end)

fCase("checks provenance rejects missing license unmanaged notices scripts and dependency failure", function(root)
	local cfg: Provenance.Config =
		{ forbiddenPaths = { root .. "/vendor" }, license = root .. "/LICENSE", licenseFragments = { "Grant" } }
	local a = #Checks.provenance(cfg)
	F.write(root, "LICENSE", "Grant" .. string.rep(" ", 40))
	local b = #Checks.provenance(cfg)
	fs.createDirectory(root .. "/vendor")
	local c = #Checks.provenance(cfg)
	F.writeTree(root, { ["nested/NOTICE"] = "unreviewed", ["nested/tool.sh"] = "echo", ["nested/package.json"] = "{}" })
	local d = #Checks.provenance {
		forbiddenPaths = {},
		license = cfg.license,
		licenseFragments = cfg.licenseFragments,
		root = root,
		noticeNames = { "LICENSE", "NOTICE" },
		expectedNotices = { LICENSE = "reviewed" },
		justifiedSuffixes = { ".sh" },
		descriptors = { "package.json" },
	}
	local e = #Checks.provenance {
		forbiddenPaths = {},
		license = cfg.license,
		licenseFragments = {},
		dependencyCommand = { "git", "checks-nonexistent-command" },
	}
	eq({ a, b, c, d, e }, { 1, 0, 1, 3, 1 })
end)

fCase("checks clean clone proves committed content gate failure and dirty refusal", function(root)
	F.gitInit(root, true)
	F.writeTree(root, {
		["gate.luau"] = "--!strict\nlocal fs = require '@std/fs'\nassert(fs.readFileToString('payload') == 'committed')\n",
		payload = "committed",
	})
	F.git(root, "add", ".")
	F.git(root, "commit", "--quiet", "-m", "fixture")
	local cc = Checks.cleanClone
	local a = table.concat(cc { root = root, command = { F.lute, "run", "gate.luau" } }, "\n")
	local b, c =
		#cc { root = root, command = { "git", "checks-nonexistent-command" } },
		#cc { root = root, command = { "git", "status" }, requiredPaths = { root .. "/absent" } }
	F.write(root, "payload", "dirty")
	eq({ a, b, c, #cc { root = root, command = { "git", "status" } } }, { "", 1, 1, 1 })
end)

it("checks lint rules reject shared globals misplaced comparisons and invalid escapes", function()
	local r = Checks.lintRules
	local g, t, b = r.globalTableUsage.lint, r.typeCheckInsideCall.lint, r.badStringEscape.lint
	local a = {
		#g(parse "return _G.value", nil, {}),
		#g(parse "local _G = {}; return _G.value", nil, {}),
		#t(parse "return type(value == 'table')", nil, {}),
		#t(parse "return type(value) == 'table'", nil, {}),
	}
	local c = {
		#b(parse 'return "\\q"', nil, {}),
		#b(parse 'return "\\n"', nil, {}),
		#b(parse "return `a \\{ {1} b`", nil, {}),
		#b(parse 'return "a \\{ b"', nil, {}),
	}
	eq({ a, c }, { { 1, 0, 1, 0 }, { 1, 0, 0, 1 } })
end)
return nil
