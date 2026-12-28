--!strict

local Repository = require "@self/repository"

return table.freeze {
	walk = require "@self/walk",
	countBaseline = require "@self/count-baseline",
	exemptions = require "@self/exemptions",
	sourceHost = require "@self/source-host",
	temporaryDirectory = require "@self/temporary-directory",
	denylist = require "@self/denylist",
	cleanClone = require "@self/clean-clone",
	testManifest = require "@self/manifest",
	publicSurface = require "@self/surface",
	harnessBoundary = require "@self/harness-boundary",
	leakage = Repository.leakage,
	boundary = Repository.boundary,
	noAny = Repository.noAny,
	specStyle = Repository.specStyle,
	specSource = require "@self/spec-source",
	comments = require "@self/comments",
	provenance = require "@self/provenance",
	agentic = require "@self/agentic",
	agenticCli = require "@self/agentic-cli",
	bloat = require "@self/bloat",
	bloatCli = require "@self/bloat-cli",
	lintRules = table.freeze {
		globalTableUsage = require "@self/lint-rules/global_table_usage",
		typeCheckInsideCall = require "@self/lint-rules/type_check_inside_call",
		badStringEscape = require "@self/lint-rules/bad_string_escape",
		typeBoundaries = require "@self/lint-rules/type_boundaries",
		sourceDirectives = require "@self/lint-rules/source_directives",
	},
}
