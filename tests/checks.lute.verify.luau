--!strict
--!nolint LocalUnused

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local fs = require "@std/fs"
local process = require "@std/process"
local parser = require "@std/syntax/parser"
local Checks = require "../src/checks"
local Denylist = require "../src/checks/denylist"
local BoundaryLint = require "../src/checks/boundary-lint"
local SpecificationLint = require "../src/checks/specification-lint"
local Consumer = require "../src/consumer"
local path = require "@std/path"
local Corpus = require "../src/lute/corpus"
local Comments = require "../src/checks/comments"
local Provenance = require "../src/checks/provenance"

local function fixture(body: (string) -> ())
	Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "checks-spec", function(root)
		body(root)
		return true
	end)
end

local function write(root: string, path: string, source: string)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent ~= nil then
		fs.createDirectory(root .. "/" .. parent, { makeParents = true })
	end
	fs.writeStringToFile(root .. "/" .. path, source)
end

local function git(root: string, args: { string })
	local argv = { "git" }
	for _, arg in args do
		table.insert(argv, arg)
	end
	local result = process.run(argv, { cwd = root })
	assert(result.ok, result.stdout .. result.stderr)
end

it("passes the complete maintained file list to one parallel lint invocation", function()
	local lint = require "../src/checks/lint-repository"
	local paths = {}
	for index = 1, 241 do
		table.insert(paths, "sources/file " .. index .. ".luau")
	end
	local commands: { { string } } = {}
	lint(function(argv)
		table.insert(commands, argv)
		return { ok = true, stderr = "", stdout = if argv[1] == "git" then table.concat(paths, "\0") else "" }
	end, function()
		return true
	end)
	expect(#commands):toBe(2)
	local lintCommand = commands[2]
	expect(table.find(lintCommand, "--sequential")):toBe(nil)
	local first = assert(table.find(lintCommand, paths[1]))
	expect(table.move(lintCommand, first, #lintCommand, 1, {})):toEqual(paths)
end)

it("lint distinguishes type escapes from ordinary identifiers and text", function()
	local function count(source: string): number
		return #Checks.lintRules.typeBoundaries.lint(parser.parse(source).root, nil)
	end
	expect(count "local any = 'any :: number' -- any"):toBe(0)
	expect(count "local x: { any } = {}"):toBe(1)
	expect(count "return (1 :: number) :: number"):toBe(2)
end)

it("lint checks strict directives and comments through the end of file", function()
	expect(#Checks.lintRules.sourceDirectives.inspect("--!strict\nreturn '-- text'\n", nil)):toBe(0)
	expect(#Checks.lintRules.sourceDirectives.inspect("--!strict\n--!native\nreturn 1\n-- trailing", nil)):toBe(1)
	expect(#Checks.lintRules.sourceDirectives.inspect("--!strict\n--!nocheck\n", nil)):toBe(1)
	expect(#Checks.lintRules.sourceDirectives.inspect("-- explanation", nil)):toBe(2)
end)

it("checks walk sorts files skips subtrees and reports lines", function()
	fixture(function(root)
		write(root, "b.luau", "b")
		write(root, "a/nested.luau", "nested")
		write(root, "a/ignore.txt", "text")
		expect(#Checks.walk.files(root, { ".luau" })):toBe(2)
		expect(Checks.walk.files(root, { ".luau" })[1].contents):toBe "nested"
		expect(#Checks.walk.pathsSkipping(root, { "" }, function(relative, kind)
			return relative == "a" and kind == "dir"
		end)):toBe(1)
		expect(Checks.walk.lineOf("a\nb\nc", 5)):toBe(3)
		expect(#Checks.walk.paths(root .. "/absent", { "" })):toBe(0)
	end)
end)

it("lint identifies host calls and harness style at their source lines", function()
	fixture(function(root)
		local source = "--!strict\nlocal Test = {}\nTest.it(os.clock())"
		local tree = parser.parse(source).root
		local rule = SpecificationLint(Consumer.generic, true)
		write(root, "portable.verify.luau", source)
		write(root, "host.lute.verify.luau", source)
		local found = rule.lint(tree, path.join(root, "portable.verify.luau"))
		expect(#found):toBe(2)
		expect(found[1].location.beginLine):toBe(3)
		expect(#rule.lint(tree, path.join(root, "host.lute.verify.luau"))):toBe(1)
		expect(#rule.lint(tree, path.join(root, "module.luau"))):toBe(0)
	end)
end)

it("lint reports boundary matches only inside the configured source root", function()
	fixture(function(root)
		local source = "--!strict\nreturn os.clock()"
		write(root, "core/case.luau", source)
		local rule = BoundaryLint {
			{ root = root .. "/core", rules = { { pattern = "os.clock", plain = true, why = "Inject the clock" } } },
		}
		local tree = parser.parse(source).root
		local found = rule.lint(tree, path.join(root, "core", "case.luau"))
		expect(#found):toBe(1)
		expect(found[1].location.beginLine):toBe(2)
		expect(found[1].message):toBe "Inject the clock"
		expect(#rule.lint(tree, path.join(root, "core-extra", "case.luau"))):toBe(0)
	end)
end)

it("checks temporary directory cleans exceptions and rejects traversal", function()
	local allocated = ""
	local ok, failure = pcall(function()
		fixture(function(root)
			allocated = root
			write(root, "evidence", "x")
			error("body failed", 0)
		end)
	end)
	expect(ok):toBe(false)
	expect(tostring(failure)):toContain "body failed"
	expect(fs.exists(allocated)):toBe(false)
	expect(pcall(function()
		Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "../escape", function()
			return true
		end)
	end)):toBe(false)
end)

it("checks denylist preserves lines applies literal masks and scoped exemptions", function()
	local rules: { Denylist.Rule } = { { pattern = "secret", why = "private" } }
	expect(#Checks.denylist.scan("a", "safe", rules)):toBe(0)
	expect(Checks.denylist.scan("a", "safe\nsecret", rules)[1]):toContain "a:2:"
	expect(#Checks.denylist.scan("a", "secret", rules, { a = { "secret" } })):toBe(0)
	expect(#Checks.denylist.scan("b", "secret", rules, { a = { "secret" } })):toBe(1)
	expect(
		#Checks.denylist.scan("a", "secret", { { pattern = "secret", why = "private", exempt = { a = "reviewed" } } })
	):toBe(0)
	expect(#Checks.denylist.scan("a", "aXb", { { pattern = "a.b", plain = true, why = "literal" } })):toBe(0)
	local scoped: { Denylist.Rule } =
		{ { pattern = "value%d+", why = "private", allMatches = true, exempt = { ["a:value1"] = "fixture" } } }
	expect(#Checks.denylist.scan("a", "value1", scoped)):toBe(0)
	expect(#Checks.denylist.scan("a", "value1 value2 value3", scoped)):toBe(2)
	expect(#Checks.denylist.scan("b", "value1", scoped)):toBe(1)
end)

it("checks boundary rejects empty and forbidden roots with configured exclusions", function()
	fixture(function(root)
		local rules: { Denylist.Rule } = { { pattern = "HOST", why = "host" } }
		expect(#Checks.boundary { root = root, rules = rules }):toBe(1)
		write(root, "pure.luau", "return 1")
		expect(#Checks.boundary { root = root, rules = rules }):toBe(0)
		write(root, "sample.verify.luau", "HOST")
		expect(#Checks.boundary { root = root, rules = rules }):toBe(1)
		expect(#Checks.boundary { root = root, rules = rules, exclude = "%.verify%.luau$" }):toBe(0)
		expect(#Checks.boundary { root = root .. "/absent", rules = rules, allowMissing = true }):toBe(0)
	end)
end)

it("checks manifest detects omissions duplicates order and writes discovery", function()
	fixture(function(root)
		write(root, "b.verify.luau", "return nil")
		write(root, "a.verify.luau", "return nil")
		local rules: { Corpus.Rule } = { { root = root, pattern = "%.verify%.luau$" } }
		local entries = { root .. "/a.verify.luau", root .. "/b.verify.luau" }
		expect(#Checks.testManifest { path = root .. "/manifest.luau", rules = rules, entries = entries }):toBe(0)
		expect(#Checks.testManifest { path = "manifest", rules = rules, entries = { entries[2], entries[1] } }):toBe(2)
		expect(#Checks.testManifest { path = "manifest", rules = rules, entries = { entries[1], entries[1] } }):toBe(1)
		expect(#Checks.testManifest { path = "manifest", rules = rules, entries = {} }):toBe(2)
		expect(#Checks.testManifest { path = root .. "/manifest.luau", rules = rules, write = true }):toBe(0)
		expect(fs.readFileToString(root .. "/manifest.luau")):toContain(entries[2])
	end)
end)

it("checks public surface detects undocumented stale failed and nested exports", function()
	fixture(function(root)
		write(root, "init.luau", "export type Item = string\nreturn {}")
		write(root, "api.md", "### `Sample.run`\n")
		local packages = {
			{
				prefix = "Sample",
				entry = root .. "/init.luau",
				load = function(): unknown
					return { run = function() end }
				end,
			},
		}
		expect(#Checks.publicSurface { docs = root .. "/api.md", packages = packages }):toBe(0)
		write(root, "api.md", "### `Sample.stale`\n")
		expect(#Checks.publicSurface { docs = root .. "/api.md", packages = packages }):toBe(2)
		write(root, "api.md", "### `Sample.run`\n")
		write(root, "more.md", "### `Sample.stop`\n")
		packages[1].load = function(): unknown
			return { run = function() end, stop = function() end }
		end
		local pages: { string } = { root .. "/api.md", root .. "/more.md" }
		local function surfaceOf(docs: string | { string }): { string }
			return Checks.publicSurface { docs = docs, packages = packages }
		end
		expect(surfaceOf(pages)):toEqual {}
		expect(Checks.publicSurface { docs = root .. "/api.md", packages = packages }):toEqual {
			"Sample.stop is exported but undocumented",
		}
		write(root, "more.md", "### `Sample.stop`\n### `Sample.run`\n")
		expect(surfaceOf(pages)):toEqual {
			`Sample.run is documented in {pages[1]} and {pages[2]}`,
		}
		expect((pcall(surfaceOf, {}))):toBe(false)
		write(root, "api.md", "`Sample.nested.call` `Sample.Item`\n")
		packages[1].load = function(): unknown
			return { nested = { call = function() end } }
		end
		expect(#Checks.publicSurface {
			docs = root .. "/api.md",
			packages = packages,
			recursive = true,
			codeReferences = true,
			includeTypes = true,
		}):toBe(0)
		packages[1].load = function(): unknown
			error "load refused"
		end
		expect(#Checks.publicSurface { docs = root .. "/api.md", packages = packages } > 0):toBe(true)
	end)
end)

it("checks comments handle interpolation directives licenses and reversible rewriting", function()
	fixture(function(root)
		local path = root .. "/code.luau"
		write(
			root,
			"code.luau",
			"--!strict\nlocal quoted = '-- ordinary text'\nlocal value = `{(function() -- forbidden\nreturn 1 end)()}`\n-- tail\n"
		)
		local config: Comments.Config = { files = { path }, allowed = { "^%-%-!" } }
		expect(#Checks.comments(config)):toBe(2)
		expect(#Checks.comments { files = { path }, allowed = config.allowed, write = true }):toBe(0)
		expect(#Checks.comments(config)):toBe(0)
		expect(fs.readFileToString(path)):toContain "-- ordinary text"
		write(root, "code.luau", "local text = '\u{e9}' --[[same]] --[[same]]\nreturn text\n")
		expect(#Checks.comments(config)):toBe(2)
		Checks.comments { files = { path }, write = true }
		expect(#Checks.comments(config)):toBe(0)
		write(root, "code.luau", "-- Copyright\nreturn 1\n")
		expect(#Checks.comments { files = { path }, licenseFragments = { "Copyright", "Permission" } }):toBe(1)
		write(root, "code.luau", "--[[Copyright Permission]]\nreturn 1\n")
		expect(#Checks.comments { files = { path }, licenseFragments = { "Copyright", "Permission" } }):toBe(0)
		write(root, "config.toml", "text = '# literal' # forbidden\n#! permitted only as first bytes\n")
		expect(#Checks.comments { configFiles = { root .. "/config.toml" } }):toBe(2)
		Checks.comments { configFiles = { root .. "/config.toml" }, write = true }
		expect(fs.readFileToString(root .. "/config.toml")):toContain "'# literal'"
	end)
end)

it("checks leakage and type policy honor git selection and ignored files", function()
	fixture(function(root)
		git(root, { "init", "--quiet" })
		git(root, { "config", "user.name", "voidmeld" })
		git(root, { "config", "user.email", "158495725+voidmeld@users.noreply.github.com" })
		write(root, ".gitignore", "ignored.luau\n")
		write(root, "tracked.luau", "--!strict\nreturn 1\n")
		git(root, { "add", "." })
		write(root, "fresh.luau", "--!strict\nlocal x: any = 'private'\n")
		write(root, "ignored.luau", "private")
		local rules: { Denylist.Rule } = { { pattern = "private", why = "private" } }
		expect(#Checks.leakage { root = root, rules = rules }):toBe(0)
		expect(#Checks.leakage { root = root, rules = rules, untracked = true }):toBe(1)
		expect(#Checks.noAny { root = root }):toBe(0)
		expect(#Checks.noAny { root = root, untracked = true }):toBe(1)
		write(root, "fresh.luau", "--!nonstrict\nreturn 1\n")
		expect(#Checks.noAny { root = root, untracked = true }):toBe(2)
		write(root, "fresh.luau", "--!strict\nreturn (1 :: number)\n")
		expect(#Checks.noAny { root = root, untracked = true }):toBe(1)
		write(root, "escape.lua", "--!strict\nreturn (1 :: unknown)\n")
		expect(#Checks.noAny { root = root, untracked = true }):toBe(2)
		write(root, "src/kept.luau", "--!strict\nreturn (1 :: number)\n")
		write(root, "src/vendor/copied.luau", "--!strict\nreturn (1 :: number)\n")
		write(root, "srcs/beside.luau", "--!strict\nreturn (1 :: number)\n")
		local scoped = Checks.noAny { root = root, untracked = true, include = { "src" }, exempt = { "src/vendor/" } }
		expect(#scoped):toBe(1)
		expect(scoped[1]):toContain "src/kept.luau:2"
		expect(#Checks.noAny { root = root, untracked = true, exempt = { "src", "srcs" } }):toBe(2)
	end)
end)

it("checks spec style rejects colon registration and dotted harness calls", function()
	fixture(function(root)
		git(root, { "init", "--quiet" })
		write(
			root,
			"compact.verify.luau",
			"--!strict\nlocal describe, it, expect = T.describe, T.it, T.expect\ndescribe('a', function()\n\tit('b', function()\n\t\texpect(1):toBe(1)\n\tend)\nend)\n"
		)
		write(
			root,
			"colon.verify.luau",
			"--!strict\nsuite:case('b', function(context)\n\tcontext\n\t\t:expect(1)\nend)\n"
		)
		write(root, "dotted.verify.luau", "--!strict\nTest.it('b', function()\n\tTest.expect(1):toBe(1)\nend)\n")
		write(root, "module.luau", "--!strict\nreturn suite:case\n")
		git(root, { "add", "." })
		local findings = Checks.specStyle { root = root }
		expect(#findings):toBe(4)
		expect(table.concat(findings, "\n")):toContain "colon.verify.luau:2"
		expect(table.concat(findings, "\n")):toContain "dotted.verify.luau:2"
		expect(
			#Checks.specStyle { root = root, exclude = { ["colon.verify.luau"] = true, ["dotted.verify.luau"] = true } }
		):toBe(0)
	end)
end)

it("checks provenance rejects missing license unmanaged notices scripts and dependency failure", function()
	fixture(function(root)
		local config: Provenance.Config = {
			forbiddenPaths = { root .. "/vendor" },
			license = root .. "/LICENSE",
			licenseFragments = { "Grant" },
		}
		expect(#Checks.provenance(config)):toBe(1)
		write(root, "LICENSE", "Grant" .. string.rep(" ", 40))
		expect(#Checks.provenance(config)):toBe(0)
		fs.createDirectory(root .. "/vendor")
		expect(#Checks.provenance(config)):toBe(1)
		write(root, "nested/NOTICE", "unreviewed")
		write(root, "nested/tool.sh", "echo")
		write(root, "nested/package.json", "{}")
		expect(#Checks.provenance {
			forbiddenPaths = {},
			license = config.license,
			licenseFragments = config.licenseFragments,
			root = root,
			noticeNames = { "LICENSE", "NOTICE" },
			expectedNotices = { LICENSE = "reviewed" },
			justifiedSuffixes = { ".sh" },
			descriptors = { "package.json" },
		}):toBe(3)
		expect(#Checks.provenance {
			forbiddenPaths = {},
			license = config.license,
			licenseFragments = {},
			dependencyCommand = { "git", "checks-nonexistent-command" },
		}):toBe(1)
	end)
end)

it("checks clean clone proves committed content gate failure and dirty refusal", function()
	fixture(function(root)
		git(root, { "init", "--quiet" })
		git(root, { "config", "user.name", "voidmeld" })
		git(root, { "config", "user.email", "158495725+voidmeld@users.noreply.github.com" })
		write(
			root,
			"gate.luau",
			"--!strict\nlocal fs = require '@std/fs'\nassert(fs.readFileToString('payload') == 'committed')\n"
		)
		write(root, "payload", "committed")
		git(root, { "add", "." })
		git(root, { "commit", "--quiet", "-m", "fixture" })
		expect(
			table.concat(
				Checks.cleanClone { root = root, command = { tostring(process.execPath()), "run", "gate.luau" } },
				"\n"
			)
		):toBe ""
		expect(#Checks.cleanClone { root = root, command = { "git", "checks-nonexistent-command" } }):toBe(1)
		expect(#Checks.cleanClone {
			root = root,
			command = { "git", "status" },
			requiredPaths = { root .. "/absent" },
		}):toBe(1)
		write(root, "payload", "dirty")
		expect(#Checks.cleanClone { root = root, command = { "git", "status" } }):toBe(1)
	end)
end)

it("checks lint rules reject shared globals misplaced comparisons and invalid escapes", function()
	local function parse(source: string)
		return parser.parse(source).root
	end
	expect(#Checks.lintRules.globalTableUsage.lint(parse "return _G.value", nil, {})):toBe(1)
	expect(#Checks.lintRules.globalTableUsage.lint(parse "local _G = {}; return _G.value", nil, {})):toBe(0)
	expect(#Checks.lintRules.typeCheckInsideCall.lint(parse "return type(value == 'table')", nil, {})):toBe(1)
	expect(#Checks.lintRules.typeCheckInsideCall.lint(parse "return type(value) == 'table'", nil, {})):toBe(0)
	expect(#Checks.lintRules.badStringEscape.lint(parse 'return "\\q"', nil, {})):toBe(1)
	expect(#Checks.lintRules.badStringEscape.lint(parse 'return "\\n"', nil, {})):toBe(0)
	expect(#Checks.lintRules.badStringEscape.lint(parse "return `a \\{ {1} b`", nil, {})):toBe(0)
	expect(#Checks.lintRules.badStringEscape.lint(parse 'return "a \\{ b"', nil, {})):toBe(1)
end)

return nil
