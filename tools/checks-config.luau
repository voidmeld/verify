--!strict

local Policy = require "./checks-policy"
local Repository = require "../src/checks/repository"
local Clone = require "../src/checks/clean-clone"
local Comments = require "../src/checks/comments"
local Manifest = require "../src/checks/manifest"
local Provenance = require "../src/checks/provenance"
local Surface = require "../src/checks/surface"
local import: (string) -> unknown = require
local function package(prefix: string, module: string, entry: string?): Surface.Package
	return {
		prefix = prefix,
		entry = entry or module .. "/init.luau",
		load = function()
			return import("../" .. module)
		end,
	}
end
local packages = {
	package("SimulatedPlayers", "src/simulated-players", "src/simulated-players.luau"),
	package("Scenario", "src/scenario"),
	package("Core", "src/core"),
	package("Lute", "src/lute"),
	package("Codec", "src/codec"),
	package("Roblox", "src/roblox"),
	package("Gate", "src/gate"),
	package("Evidence", "src/evidence"),
	package("Consumer", "src/consumer"),
	package("AgentEval", "src/agent-eval"),
	package("Bdd", "src/bdd", "src/bdd.luau"),
	package("Benchmark", "src/benchmark"),
	package("Checks", "src/checks"),
}

local coreRules: { Policy.Rule } = {}
for _, token in { "@std/", "@lute/", "game", "script", "Instance", "task.", "process", "filesystem" } do
	table.insert(coreRules, { pattern = token, plain = true, why = "forbidden core token" })
end

local config: {
	boundary: Repository.Boundary,
	leakage: Repository.Scan,
	provenance: Provenance.Config,
	comments: Comments.Config,
	manifest: Manifest.Config,
	publicSurface: Surface.Config,
	cleanClone: Clone.Config,
} =
	{
		boundary = { root = "src/core", allowEmpty = true, rules = coreRules },
		leakage = {
			suffixes = { ".luau", ".lua", ".md", ".json", ".toml", ".txt", ".yml", ".yaml" },
			exclude = { [Policy.selfPath] = true, LICENSE = true },
			rules = Policy.leakage,
			allowedLiterals = Policy.allowedLiterals,
		},
		provenance = {
			forbiddenPaths = {
				"vendor",
				"packages",
				"node_modules",
				"COPYING",
				"NOTICE",
				"package.json",
				"pesde.toml",
				"wally.toml",
			},
			license = "LICENSE",
			licenseFragments = {
				"MIT License",
				"Copyright (c) 2026 voidmeld",
				"Permission is hereby granted, free of charge, to any person obtaining a copy",
				'THE SOFTWARE IS PROVIDED "AS IS"',
			},
			requiredText = { ["PROVENANCE.md"] = { "licensed under the MIT License" } },
		},
		comments = {
			roots = { "examples", "src", "tests", "tools" },
			files = { "lint.config.luau" },
			configFiles = { "rokit.toml", "stylua.toml" },
			allowed = { "^%-%-![A-Za-z]+", "^%-%-# selene" },
			lineDirectives = true,
		},
		manifest = { path = "tests/manifest.luau", rules = { { root = "tests", pattern = "%.verify%.luau$" } } },
		publicSurface = {
			docs = {
				"docs/api/core.md",
				"docs/api/core-reports.md",
				"docs/api/bdd.md",
				"docs/api/simulated-players.md",
				"docs/api/roblox-environment.md",
				"docs/api/roblox-fakes.md",
				"docs/api/roblox-input.md",
				"docs/api/roblox-place.md",
				"docs/api/lute.md",
				"docs/api/scenario.md",
				"docs/api/gate.md",
				"docs/api/evidence.md",
				"docs/api/benchmark.md",
				"docs/api/codec.md",
				"docs/api/consumer.md",
				"docs/api/agent-eval.md",
				"docs/api/checks.md",
			},
			packages = packages,
		},
		cleanClone = {
			prefix = "verify-clean-clone",
			command = { "lute", "run", "tools/gate.luau", "--tier", "static", "--tier", "behavior" },
		},
	}

return config
