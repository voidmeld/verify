# Checks API

`Checks` holds reusable checks for a Luau repository.

## Repository checks

The Lute-only `Checks` package returns findings without exiting.
[Repository checks](../checks.md) owns configuration fields and contract falsifiers.
Paths are relative to the working directory unless that configuration states otherwise.

### `Checks.walk`

Source: [src/checks/walk.luau](../../src/checks/walk.luau).

`paths(root, suffixes, into?) -> { string }`; `pathsSkipping(root, suffixes, skip) -> { string }`; `files(root, suffixes) -> { File }`; `filesSkipping(root, suffixes, skip) -> { File }`; `lineOf(source, offset) -> number`

Returns: Sorted paths, file contents or a one-based source line. Missing roots return no files.

Failures: Filesystem read errors propagate.

```luau
assert(Checks.walk.lineOf("first\nsecond", 7) == 2)
```

### `Checks.countBaseline`

Source: [src/checks/count-baseline.luau](../../src/checks/count-baseline.luau).

`decode(source) -> Counts`, `read(path) -> Counts`, `write(path, counts)`,
`compare(counts, limits) -> failures, reducedKeys, total`, `check(counts, limits, report) -> number`

Returns: `compare` lists increases and reductions separately in key order. The total sums the current counts.
`check` sends each failure and the total to `report` and returns 1 for any increase, otherwise 0.

Failures: Invalid data and file errors raise. Writing an increase to an existing baseline raises before writing.

```luau
local status = Checks.countBaseline.check({ ["src/a.luau"] = 1 }, { ["src/a.luau"] = 2 }, print)
assert(status == 0)
```

### `Checks.exemptions`

Source: [src/checks/exemptions.luau](../../src/checks/exemptions.luau).

`exemptions(entries, minimum) -> { [string]: number }`

Returns: An allowance per exact path or path and category. See [repository checks](../checks.md#per-file-counts)
for key construction and the minimum reason length.

Failures: Duplicate keys, missing or short reasons and invalid paths, categories or limits raise.

```luau
local allowed = Checks.exemptions({ { path = "adapter.luau", reason = "Owns the host connection." } }, 12)
assert(allowed["adapter.luau"] == math.huge)
```

### `Checks.sourceHost`

Source: [src/checks/source-host.luau](../../src/checks/source-host.luau).

Returns: A Lute filesystem host with `exists`, `kind` and `children` for the portable source scanner.

Failures: Filesystem errors propagate. The scanner skips missing roots.

```luau
local SourceScan = require "@verify/src/checks/source-scan"
local files = SourceScan.collect({ "src" }, Checks.sourceHost, "%.luau$")
```

### `Checks.temporaryDirectory`

Source: [src/checks/temporary-directory.luau](../../src/checks/temporary-directory.luau).

`root() -> string`; `run<T>(parent: string, prefix: string, body: (string) -> T) -> T`

Returns: The temporary root or the body result after removing its unique directory.

Failures: Invalid prefixes, allocation failures, body errors and cleanup failures raise. Cleanup also runs when the body raises.

```luau
local result = Checks.temporaryDirectory.run(Checks.temporaryDirectory.root(), "docs", function(path) return path ~= "" end)
assert(result)
```

### `Checks.denylist`

Source: [src/checks/denylist.luau](../../src/checks/denylist.luau).

`scan(path: string, source: string, rules: { Rule }, allowedLiterals: Allowances?) -> { string }`

Returns: Findings for the caller rules and exact path allowances.

Failures: Invalid Luau patterns raise. Allowances preserve source line positions.

```luau
local findings = Checks.denylist.scan("sample", "blocked", { { pattern = "blocked", plain = true, why = "example rule" } })
assert(#findings == 1)
```

### `Checks.boundary`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).

`boundary(config: Config) -> { string }`

Returns: Source-boundary findings. An empty array passes. The check does not exit the process.

Failures: Invalid or missing discovery roots raise unless the configuration permits them.

```luau
local findings = Checks.boundary { root = "src/core", rules = {} }
```

### `Checks.leakage`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).

`leakage(config: Config) -> { string }`

Returns: Findings over Git-selected files. An empty array passes. The check does not exit the process.

Failures: Failed Git enumeration and unreadable files raise.

```luau
local findings = Checks.leakage { rules = {} }
```

### `Checks.noAny`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).

`noAny(config: Config) -> { string }`

Returns: Strict-type policy findings. An empty array passes. The check does not exit the process.

Failures: Malformed source fails closed. Git and file errors raise.

```luau
local findings = Checks.noAny { include = { "src/core" } }
```

### `Checks.specStyle`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).

`specStyle(config: Config) -> { string }`

Returns: Specification-style findings. An empty array passes. The check does not exit the process.

Failures: Git and file errors raise. Exclusions are exact paths.

```luau
local findings = Checks.specStyle { include = { "tests" } }
```

### `Checks.testManifest`

Source: [src/checks/manifest.luau](../../src/checks/manifest.luau).

`testManifest(config: Config) -> { string }`

Returns: Manifest findings, or no findings after a successful write. An empty array passes. The check does not exit the process.

Failures: Discovery, load, write and formatter failures raise.

```luau
local findings = Checks.testManifest(manifestConfig)
```

### `Checks.publicSurface`

Source: [src/checks/surface.luau](../../src/checks/surface.luau).

`publicSurface(config: Config) -> { string }`

Returns: Missing, stale or repeated API entries. An empty array passes. The check does not exit the process.

Failures: Unreadable documentation raises. Missing entries and failed package loads produce findings.

```luau
local findings = Checks.publicSurface(surfaceConfig)
```

### `Checks.comments`

Source: [src/checks/comments.luau](../../src/checks/comments.luau).

`comments(config: Config) -> { string }`

Returns: Comment-policy findings, or no findings after a successful rewrite. An empty array passes. The check does not exit the process.

Failures: Parser, read and write errors raise.

```luau
local findings = Checks.comments { files = { "src/bdd.luau" }, allowed = { "^%-%-!" } }
```

### `Checks.provenance`

Source: [src/checks/provenance.luau](../../src/checks/provenance.luau).

`provenance(config: Config) -> { string }`

Returns: License and source-provenance findings. An empty array passes. The check does not exit the process.

Failures: Unreadable required files and failed host operations cannot pass.

```luau
local findings = Checks.provenance(provenanceConfig)
```

### `Checks.agentic`

Source: [src/checks/agentic.luau](../../src/checks/agentic.luau).

`agentic(config: { policy: string }) -> ({ string }, { bytes: number, budget: number, skills: { folder: string, bytes: number }? }?)`

Returns: Agentic standard findings for the instruction files the policy lists, and the cold-context bytes when the policy sets a budget. A policy refusal is the single finding. An empty array passes. The check does not exit the process.

Cold context is every `root` and `cold` file in full plus the skill descriptions of one skills folder. A skills folder is the directory that holds the `<name>/SKILL.md` folders, such as `.agents/skills` or `.claude/skills`. The check sums the descriptions of each folder and charges only the largest sum, because a harness discovers skills in one folder. Equal sums charge the folder that sorts first. `skills` names the charged folder and its bytes, and is nil when the policy lists no skill. Every other skill rule still applies to each listed skill in every folder.

A `cold-budget` finding lists each `root` and `cold` file with its bytes, then each skills folder with its description bytes, marked `charged` or `not charged`.

A `library <dir>` policy line names a folder of pinned packages. A listed `skill` file must point at each `<dir>/<package>/skills/<name>/SKILL.md` by naming the package (without any `@version` suffix) and `skills/<name>/SKILL.md`. Otherwise the check reports `library-skill not exposed`.

Failures: Unreadable listed files and failed host operations cannot pass.

```luau
local findings, cold = Checks.agentic { policy = "tools/agentic.policy" }
```

### `Checks.agenticCli`

Source: [src/checks/agentic-cli.luau](../../src/checks/agentic-cli.luau).

`agenticCli(args: { string }, write: ((string) -> ())?) -> number`

Returns: The exit code after writing the cold-context line, each finding and the rerun command. `args` is the script path and the policy path.

The cold-context line names the charged skills folder and its description bytes:

```text
cold-context 2039/4096 bytes with .agents/skills descriptions 75
```

```luau
process.exit(Checks.agenticCli(process.args))
```

### `Checks.cleanClone`

Source: [src/checks/clean-clone.luau](../../src/checks/clean-clone.luau).

`cleanClone(config: Config) -> { string }`

Returns: Clean-HEAD and clone-command findings. An empty array passes. The check does not exit the process.

Failures: Dirty HEAD and command failures produce findings. Git or cleanup failures cannot pass.

```luau
local findings = Checks.cleanClone(cloneConfig)
```

### `Checks.lintRules`

Source: [src/checks/init.luau](../../src/checks/init.luau).

`globalTableUsage: Rule`; `typeCheckInsideCall: Rule`; `badStringEscape: Rule`; `typeBoundaries: Rule`; `sourceDirectives: Rule`

Returns: Lute lint rules with `name` and `lint` fields. Configure their paths in a Lute lint configuration.

Failures: Lint findings use the Lute diagnostic route. Invalid host configuration can raise.

```luau
local rule = Checks.lintRules.badStringEscape
assert(type(rule.lint) == "function")
```

### `Checks.specSource`

Use `Checks.specSource.count(roots)` to find specifications that read Luau
source text. Pass files or directories. Compare the returned counts with
your per-file allowances using `Checks.specSource.compare(counts, allowances)`.
