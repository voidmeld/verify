--!strict

local Test = require "./harness"
local describe, it, expect = Test.describe, Test.it, Test.expect

local throws = require("./brief").throws
local temporary = require "./temporary"

local fs = require "@std/fs"
local Checks = require "../src/checks"
local Denylist = require "../src/checks/denylist"
local Core = require "../src/core"
local Files = require "../src/lute/files"
local Place = require "../src/lute/place"
local Model = require "../src/lute/model"

local function instrumentedPlace(overrides: { [string]: unknown })
	local Chunk = require "../src/lute/chunk"
	local import: (string) -> unknown = require
	local function dependency(path: string): unknown
		local replacement = overrides[path]
		if replacement ~= nil then
			return replacement
		end
		return import(if path:sub(1, 1) == "@" then path else "../src/lute/" .. path)
	end
	local module = Chunk.load(fs.readFileToString "src/lute/place.luau", { environment = { require = dependency } })()
	assert(type(module) == "table")
	local build, bundle = module.build, module.bundle
	assert(type(build) == "function" and type(bundle) == "function")
	return { build = build, bundle = bundle }
end

local function directory(context: Core.Context, files: { [string]: string }?): string
	local root = temporary(context, "verify-place-tests")
	for path, contents in files or {} do
		Files.ensureDirectory(assert(string.match(root .. "/" .. path, "^(.*)/")))
		fs.writeStringToFile(root .. "/" .. path, contents)
	end
	return root
end

local function moduleSources(bundled: { Model.Instance }): { [string]: string }
	local sources: { [string]: string } = {}
	for _, item in Model.descendants(bundled) do
		if item.className == "ModuleScript" then
			sources[item.name] = item.properties.Source.value
		else
			expect(item.className):toBe "Folder"
		end
	end
	return sources
end

local function builds(root: string, roots: { string }, modules: { string }): boolean
	local options: Place.Options = { output = root .. "/result.rbxlx", roots = roots, modules = modules }
	return (pcall(Place.build, options))
end

local function containsAll(text: string, needles: { string })
	for _, needle in needles do
		expect(text):toContain(needle)
	end
end

local function occurrences(text: string, pattern: string): number
	return select(2, string.gsub(text, pattern, ""))
end

describe("native place bundler", function()
	it("parses the base place once when adding multiple scripts and missing services", function(_, context)
		local Xml = require "../src/codec/xml"
		local calls = 0
		local place = instrumentedPlace {
			["../codec/xml"] = {
				children = Xml.children,
				first = Xml.first,
				parse = function(source: string)
					calls += 1
					return Xml.parse(source)
				end,
			},
		}
		local root = directory(context)
		local base, output = root .. "/base.rbxlx", root .. "/out.rbxlx"
		fs.writeStringToFile(base, '<roblox version="4"></roblox>')
		place.build {
			roots = {},
			basePlace = base,
			output = output,
			clientSource = "return",
			serverSource = "return",
			logCollectors = true,
		}
		expect(calls):toBe(1)
		local document = Xml.parse(fs.readFileToString(output))
		expect(#Xml.children(document, "Item")):toBe(3)
	end)

	it("scans each module once and copies bounded source slices", function()
		local comment = "--" .. string.rep("x", 128)
		local source = string.rep("local x = 1\n", 256) .. comment
		local bytes, comments = 0, 0
		local instrumented = setmetatable({
			sub = function(_: unknown, first: number, last: number?): string
				local piece = source:sub(first, last)
				bytes += #piece
				if piece == comment then
					comments += 1
				end
				return piece
			end,
			find = function(_: unknown, pattern: string, start: number, plain: boolean?)
				return source:find(pattern, start, plain)
			end,
			match = function(_: unknown, pattern: string, start: number?)
				return source:match(pattern, start)
			end,
			byte = function(_: unknown, at: number)
				return source:byte(at)
			end,
		}, {
			__len = function()
				return #source
			end,
		})
		local place =
			instrumentedPlace { ["@std/fs"] = {
				readFileToString = function()
					return instrumented
				end,
			} }
		local bundled = place.bundle { roots = {}, modules = { "entry.luau" } }
		expect(type(bundled)):toBe "string"
		expect(comments):toBe(1)
		expect(bytes <= 4 * #source):toBe(true)
	end)

	it("mounts literal import closures and escapes script source", function(_, caseContext)
		local root = directory(caseContext, {
			["library/init.luau"] = "local child = require '@self/child'\nreturn child",
			["library/child.luau"] = "return '<widget & value>'",
			["case.luau"] = 'local library=require("./library")\nlocal text="require \\"./missing\\""\nreturn library',
		})
		Place.build {
			output = root .. "/result.rbxlx",
			roots = { root .. "/library" },
			modules = { root .. "/case.luau" },
			clientSource = "print('<client>')",
			serverSource = "print('<server>')",
		}
		local output = fs.readFileToString(root .. "/result.rbxlx")
		containsAll(output, {
			"VerifyModules",
			'<token name="Technology">4</token>',
			"&lt;widget &amp; value&gt;",
			"VerifyClient",
			"VerifyServer",
			"&lt;client&gt;",
			"./missing",
		})
		expect(output:find("require(&quot;", 1, true) == nil):toBe(true)
	end)
	it("bundles a standalone module closure without world or bootstrap instances", function(_, caseContext)
		local root = directory(caseContext, {
			["child.luau"] = "return '<child & value>'",
			["entry.luau"] = 'return require "./child"',
		})
		local bundled =
			Model.read(Place.bundle { roots = {}, modules = { root .. "/entry.luau" }, rootName = "Mounted" })
		expect(#bundled):toBe(1)
		expect(bundled[1].name):toBe "Mounted"
		local sources = moduleSources(bundled)
		expect(sources.child):toBe "return '<child & value>'"
		expect(sources.entry):toBe("return require(" .. Place.moduleExpression(root .. "/child.luau", "Mounted") .. ")")
	end)
	it("mounts verbatim modules at their paths without rewriting their imports", function(_, caseContext)
		local root = directory(caseContext)
		fs.writeStringToFile(root .. "/entry.luau", 'return require "./child"')
		fs.writeStringToFile(root .. "/child.luau", "return 1")
		local verbatim = {
			["packages/library"] = "return require(script.Value)",
			["packages/library/Value"] = 'return require("./Other")',
			["packages/Other"] = "return 2",
		}
		local bundled = Model.read(Place.bundle {
			roots = {},
			modules = { root .. "/entry.luau" },
			verbatim = verbatim,
			rootName = "Mounted",
		})
		local sources, parents: { [string]: string } = moduleSources(bundled), {}
		local function walk(item: Model.Instance, parent: string)
			parents[item.name] = parent
			for _, child in item.children do
				walk(child, item.name)
			end
		end
		walk(bundled[1], "")
		expect(sources.library):toBe "return require(script.Value)"
		expect(sources.Value):toBe 'return require("./Other")'
		expect(sources.Other):toBe "return 2"
		expect(parents.Value):toBe "library"
		expect(parents.library):toBe "packages"
		expect(parents.packages):toBe "Mounted"
		expect(function()
			Place.bundle { roots = {}, verbatim = { [""] = "return 1" } }
		end):toThrow "verbatim module needs a path"
	end)

	it("references a verbatim module from a literal import without following it", function(_, caseContext)
		local root = directory(caseContext)
		fs.writeStringToFile(root .. "/entry.luau", 'return require "./packages/library"')
		local bundled = Model.read(Place.bundle {
			roots = {},
			modules = { root .. "/entry.luau" },
			verbatim = { [root .. "/packages/library"] = "return require(script.Parent.Missing)" },
			rootName = "Mounted",
		})
		local sources = moduleSources(bundled)
		expect(sources.entry):toBe(
			"return require(" .. Place.moduleExpression(root .. "/packages/library", "Mounted") .. ")"
		)
		expect(sources.library):toBe "return require(script.Parent.Missing)"
	end)

	it("rejects missing external and dynamic imports and ambiguous module mounts", function(_, caseContext)
		local root = directory(caseContext)
		local source = root .. "/case.luau"
		for _, contents in { 'return require "./missing"', 'return require "@std/fs"', "return require(variable)" } do
			fs.writeStringToFile(source, contents)
			expect(builds(root, {}, { source })):toBe(false)
			expect(fs.exists(root .. "/result.rbxlx")):toBe(false)
		end
		fs.writeStringToFile(source, "return true")
		fs.createDirectory(root .. "/case")
		fs.writeStringToFile(root .. "/case/init.luau", "return false")
		expect(builds(root, { root .. "/case" }, { source })):toBe(false)
	end)
	it("does not rewrite comments or string examples and normalizes module expressions", function(_, caseContext)
		local root = directory(caseContext)
		local source = root .. "/example.luau"
		fs.writeStringToFile(
			source,
			'-- require "./absent"\nlocal a=[=[require("@bad/import")]=]\nlocal b="require \\"bad\\""\nreturn a..b'
		)
		Place.build { output = root .. "/result.rbxlx", roots = {}, modules = { source } }
		local text = fs.readFileToString(root .. "/result.rbxlx")
		expect(text:find("@bad/import", 1, true) ~= nil):toBe(true)
		expect(Place.moduleExpression "src/./core/../core/init.luau"):toBe 'game:GetService("ReplicatedStorage"):WaitForChild("VerifyModules"):WaitForChild("src"):WaitForChild("core")'
		expect(Place.moduleExpression("runtime/children.luau"):find(':WaitForChild("children")', 1, true) ~= nil):toBe(
			true
		)
		expect(pcall(Place.moduleExpression, "../escape.luau", nil)):toBe(false)
	end)
	it("resolves relative imports as the runtime does for ordinary files and init files", function(_, caseContext)
		local root = directory(caseContext, {
			["src/core/init.luau"] = "return 'core'",
			["src/roblox/x.luau"] = "return 'child'",
			["src/plain/leaf.luau"] = "return 'leaf'",
			["src/roblox/init.luau"] = [[
local a = require "./core"
local b = require "@self/x"
local c = require "../src/plain/leaf"
return { a, b, c }]],
			["src/plain/sibling.luau"] = [[
local a = require "./leaf"
local b = require "../core"
local c = require "../roblox"
return { a, b, c }]],
		})
		Place.build {
			output = root .. "/result.rbxlx",
			roots = { root .. "/src/roblox", root .. "/src/plain" },
			modules = {},
		}
		local output = fs.readFileToString(root .. "/result.rbxlx")
		local function expression(path: string): string
			return (Place.moduleExpression(path):gsub("&", "&amp;"):gsub('"', "&quot;"))
		end
		local rooted = root:gsub("^/", "")
		for _, path in { "/src/core", "/src/roblox/x", "/src/plain/leaf", "/src/roblox" } do
			expect(output):toContain(expression(rooted .. path))
		end
	end)
	it("rejects an init import that only resolves from the init directory", function(_, caseContext)
		local root = directory(caseContext, {
			["lib/inner/init.luau"] = 'return require "./only"',
			["lib/inner/only.luau"] = "return 1",
		})
		expect(builds(root, { root .. "/lib/inner" }, {})):toBe(false)
		expect(fs.exists(root .. "/result.rbxlx")):toBe(false)
		fs.writeStringToFile(root .. "/lib/inner/init.luau", 'return require "@self/only"')
		Place.build { output = root .. "/result.rbxlx", roots = { root .. "/lib/inner" }, modules = {} }
		expect(fs.exists(root .. "/result.rbxlx")):toBe(true)
	end)
	it("merges the mounted tree and entry scripts into a copy of a base place", function(_, caseContext)
		local base = '<roblox version="4"><Item class="ReplicatedStorage"><Item class="Folder"><Properties><string name="Name">Keep</string></Properties></Item></Item>'
			.. '<Item class="Workspace"><Item class="Part"><Properties><string name="Name">Base &lt;part&gt;</string></Properties></Item></Item>'
			.. '<Item class="ServerScriptService"><Item class="Script"><Properties><string name="Name">Other</string><ProtectedString name="Source"><![CDATA[print("</Item>")]]></ProtectedString></Properties></Item></Item></roblox>'
		local root = directory(caseContext, {
			["lib/init.luau"] = "local child = require '@self/child'\nreturn child",
			["lib/child.luau"] = "return 1",
			["base.rbxlx"] = base,
		})
		Place.build {
			output = root .. "/merged.rbxlx",
			basePlace = root .. "/base.rbxlx",
			roots = { root .. "/lib" },
			modules = {},
			clientSource = "print('c')",
			serverSource = "print('s')",
			rootName = "Mounted",
			request = "return 'request body'",
		}
		local merged = fs.readFileToString(root .. "/merged.rbxlx")
		containsAll(merged, {
			"Base &lt;part&gt;",
			'<string name="Name">Keep</string>',
			'<![CDATA[print("</Item>")]]>',
			'<string name="Name">Mounted</string>',
			'<string name="Name">Other</string>',
			"VerifyClient",
			"VerifyServer",
			"game:GetService(&quot;ReplicatedStorage&quot;):WaitForChild(&quot;Mounted&quot;)",
			"return function(runId, progressToken, studioInput)\nreturn 'request body'",
			"local ROOT = &quot;Mounted&quot;",
		})
		expect(merged:find('<string name="Name">Floor</string>', 1, true) == nil):toBe(true)
		for _, service in { "ReplicatedStorage", "ServerScriptService", "StarterPlayerScripts" } do
			expect({ [service] = occurrences(merged, `class="{service}"`) }):toEqual { [service] = 1 }
		end
		expect(occurrences(merged, '<string name="Name">VerifyRunner</string>')):toBe(2)
		local plain = root .. "/plain.rbxlx"
		Place.build { output = plain, roots = { root .. "/lib" }, request = "return 1" }
		expect(occurrences(fs.readFileToString(plain), '<string name="Name">VerifyRunner</string>')):toBe(2)
		Place.build { output = plain, roots = { root .. "/lib" } }
		expect(fs.readFileToString(plain):find("VerifyRunner", 1, true)):toBeNil()
		expect(base):toBe(fs.readFileToString(root .. "/base.rbxlx"))
	end)
	it("refuses a base that holds the module root name, a binary base and a clashing script", function(_, caseContext)
		local root = directory(caseContext, { ["m.luau"] = "return 1" })
		local function build(base: string, serverSource: string?)
			fs.writeStringToFile(root .. "/base.rbxlx", base)
			Place.build {
				output = root .. "/out.rbxlx",
				basePlace = root .. "/base.rbxlx",
				roots = {},
				modules = { root .. "/m.luau" },
				serverSource = serverSource,
			}
		end
		local taken =
			'<roblox version="4"><Item class="ReplicatedStorage"><Item class="Folder"><Properties><string name="Name">VerifyModules</string></Properties></Item></Item></roblox>'
		throws("already contains an instance named VerifyModules", build, taken, nil)
		throws("only an XML place", build, "<roblox!\137\255\13\10", nil)
		local clash =
			'<roblox version="4"><Item class="ServerScriptService"><Item class="Script"><Properties><string name="Name">VerifyServer</string></Properties></Item></Item></roblox>'
		throws("VerifyServer", build, clash, "print(1)")
		expect(fs.exists(root .. "/out.rbxlx")):toBe(false)
		build '<roblox version="4"></roblox>'
		expect(fs.readFileToString(root .. "/out.rbxlx"):find('class="ReplicatedStorage"', 1, true) ~= nil):toBe(true)
	end)
	it("resolves .luaurc and explicit aliases when bundling closures", function(_, caseContext)
		local root = directory(caseContext, {
			[".luaurc"] = '{"aliases":{"lib":"./packages/lib","std":"~/.lute/typedefs/std"}}',
			["packages/lib/helper.luau"] = "return 'helper'",
			["packages/lib/entry.luau"] = 'return require "./helper"',
			["extra/item.luau"] = "return 'extra'",
			["nested/case.luau"] = 'local a = require "@lib/entry"\nlocal b = require "@extra/item"\nreturn { a, b }',
		})
		local bundled = Model.read(Place.bundle {
			roots = {},
			modules = { root .. "/nested/case.luau" },
			aliases = { extra = root .. "/extra" },
			rootName = "Mounted",
		})
		local sources = moduleSources(bundled)
		expect(sources.helper):toBe "return 'helper'"
		expect(sources.item):toBe "return 'extra'"
		expect(sources.entry):toBe(
			"return require(" .. Place.moduleExpression(root .. "/packages/lib/helper.luau", "Mounted") .. ")"
		)
		expect(sources.case):toContain(Place.moduleExpression(root .. "/packages/lib/entry.luau", "Mounted"))
		expect(sources.case):toContain(Place.moduleExpression(root .. "/extra/item.luau", "Mounted"))
		fs.writeStringToFile(root .. "/nested/std.luau", 'return require "@std/fs"')
		expect(pcall(function()
			Place.bundle { roots = {}, modules = { root .. "/nested/std.luau" }, rootName = "Mounted" }
		end)):toBe(false)
	end)
	it("needs only the core root beside the roblox root in a place", function()
		local rules: { Denylist.Rule } = {}
		for _, entry in fs.listDirectory "src" do
			if entry.type == "dir" and entry.name ~= "core" and entry.name ~= "roblox" then
				local pattern = 'require "../' .. entry.name
				table.insert(rules, { pattern = pattern, plain = true, why = "a place may mount only core and roblox" })
			end
		end
		expect(#rules > 0):toBe(true)
		expect(Checks.boundary { root = "src/roblox", exclude = "attribute%-access", rules = rules }):toEqual {}
	end)
	it("bundles the real portable framework dependency graph", function(_, caseContext)
		local root = directory(caseContext)
		Place.build {
			output = root .. "/framework.rbxlx",
			roots = { "src/core", "src/roblox" },
			modules = { "examples/instance-case.luau" },
			rootName = "VerifySemanticFixture",
		}
		expect(#fs.readFileToString(root .. "/framework.rbxlx") > 100000):toBe(true)
	end)
end)

return nil
