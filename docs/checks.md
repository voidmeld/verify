# Repository checks

Require `src/checks` (Lute-only). Callers own policy, roots, entry points, and process exit; checks return an array of diagnostic strings (empty passes) and throw on infrastructure errors (`cleanClone` returns subprocess failures as findings). Paths are CWD-relative and checks never change CWD.

## Configuration

Types are exported beside each implementation; caller tables are never mutated.

| Call | Configuration and behavior | Contract falsifier |
| --- | --- | --- |
| `Checks.walk` | `paths`, `pathsSkipping`, `files`, `filesSkipping`, `lineOf`. Sorted DFS; `skip(relPath, kind)` prunes before descending; missing roots yield empty. | Unsorted output, pruned subtree visited, wrong line count. |
| `Checks.temporaryDirectory` | `root()`, `run(parent, prefix, body)` allocates unique temp dir (`[A-Za-z0-9-]`), cleans up on return/error (retries read-only on Windows), throws on cleanup failure. | Leaked dir, reused dir, traversal prefix escape. |
| `Checks.denylist.scan` | `(path, source, rules, allowedLiterals?)`. Rules: `{ pattern, why, plain?, allMatches?, exempt? }`. Masks exact-path literal allowances preserving line numbers. | Forbidden token passes, regex run when `plain`, cross-path leak. |
| `Checks.boundary` | `{ root, rules, exclude?, allowMissing?, allowEmpty? }` over `.luau` files. | Matching rule passes or excluded file scanned. |
| `Checks.harnessBoundary.check` | `{ modules, entries, read, resolve, isHarness, external? }`. Walks requires from the entries and reports modules that only harness code reaches, unused modules and missing eager requires. | Harness-only module passes, or a module that live code uses is reported (`tests/harness-boundary.lute.verify.luau`). |
| `Checks.leakage` | `{ root?, untracked?, suffixes?, exclude?, include?, exempt?, rules, allowedLiterals? }` over Git-selected files (segment-prefix `include`/`exempt`, exact `exclude`). | Forbidden file passes, ignored file scanned, Git error passes. |
| `Checks.noAny` | Same Git selection on `.luau`/`.lua`; requires `--!strict`, rejects opt-outs, explicit `any`, and type assertions via syntax policy. | Assertion/opt-out passes or quoted text fails. |
| `Checks.testManifest` | `{ path, rules ({ root, pattern, exclude? }), entries?, write?, format? }`. Checks exact order/duplicates/omissions; `write` emits frozen manifest. | Missing/extra/duplicate/reordered entry passes. |
| `Checks.publicSurface` | `{ docs, packages ({ prefix, entry, load }), undocumented?, recursive?, codeReferences?, includeTypes? }`. Checks `###` headings (or code refs) vs live exports and flags duplicates/stale docs. | Undocumented export, stale doc, or load error passes. |
| `Checks.comments` | `{ roots?, files?, configFiles?, selection?, allowed?, lineDirectives?, licenseFragments?, write? }`. Uses Luau parser trivia (including interpolated strings) and rejects unquoted `#` in configs (except shebang). | Interpolated comment passes or rewrite alters code. |
| `Checks.provenance` | `{ forbiddenPaths, license, licenseFragments, licensePrefix?, requiredText?, lock?, dependencyCommand?, root?, skip?, suffixes?, descriptors?, noticeNames?, expectedNotices?, scriptExceptions?, forbiddenSuffixes?, justifiedSuffixes? }`. Notices >=40 bytes; script exceptions >=20 chars. | Altered grant, missing lock, failed dep cmd, or unmanaged notice passes. |
| `Checks.cleanClone` | `{ root?, prefix?, command, env?, requiredPaths? }`. Requires clean HEAD, clones `--no-local`, runs `command`, cleans up. | Dirty tree, clone failure, or missing required path passes. |
| `Checks.lintRules` | Lute `{ name, lint }` rules (`globalTableUsage` with `options.allow`, `typeCheckInsideCall`, `badStringEscape`) under `src/checks/lint-rules/`. | Violation missed or valid code/escape flagged. |
| `Checks.agentic` | `{ policy }`. Audits [agentic standard](https://github.com/voidmeld/execute/blob/main/docs/AGENTIC-STANDARD.md), charging only the largest skills folder; `agenticCli(args, write?)` prints and returns exit code. | Unlisted doc, long sentence, broken route, or over-budget passes (`tests/agentic.lute.verify.luau`). |
| `Checks.bloat` | `{ policy }`. Applies one [bloat policy](#bloat-policy) to tracked and new files; `bloatCli(args, write?)` prints and returns exit code. | Oversized or growing file, stale ratchet, full tree, dumped table, or dated entry passes (`tests/bloat.lute.verify.luau`). |

Rules support `allMatches = true` and `exempt[path .. ":" .. matched]`. `tests/checks.lute.verify.luau` exercises these contracts. Portable source checks live at `src/checks/silent-fallbacks`, `register-limit`, `call-scanner`, `source-scan`, and `src/roblox/attribute-access`.

## Bloat policy

Add this file as `tools/check-bloat.luau`, with the path of your Verify copy, and run it from the repository root:

```luau
--!strict
local process = require "@std/process"
process.exit(require("../src/checks").bloatCli(process.args))
```

The policy file returns one table and cannot use globals. Supply at least one section other than `exclude`. An unknown field is refused. The [policy of this repository](../tools/bloat.policy) is a complete example.

| Field | Value | Findings |
| --- | --- | --- |
| `exclude` | List of globs that no rule reads. | None |
| `files` | List of `{ match, lines }`. The first match sets the ceiling of a file. | `file-ceiling` |
| `ratchets` | Map from an exact path to its recorded line count. It replaces the ceiling for a legacy file. | `ratchet-growth`, or `ratchet-stale` when the count falls or the file goes away |
| `trees` | Map from a directory to its total line ceiling. Use `"."` for the repository. | `tree-ceiling`, `tree-empty` |
| `literals` | `{ match, minLines, share, exempt? }`. `share` is the largest permitted fraction of lines that only spell out table literals. | `literal-share` |
| `dates` | `{ match, exempt? }`. Refuses calendar dates outside code. | `dated-entry` |

In a glob, `*` stays in one directory, `**` crosses directories, and a final `/` selects a whole directory.
When a legacy file shrinks, lower its ratchet. Delete the ratchet when the file fits its ceiling.

## A worked boundary policy

Combine `Checks.walk.files`, `Checks.denylist.scan` (`allMatches = true`), `Checks.exemptions` (permanent justified exceptions), and `Checks.countBaseline` (shrinking debt) to enforce boundary rules incrementally. Key counts by `file.path .. ":" .. category` so reductions in one file/rule cannot hide increases in another. Use `Checks.boundary` alone on clean trees.

## Per-file counts

Count violations by exact `path` or `path .. ":" .. category` (no colons in categories, omit zeros).

```luau
local allowed = Checks.exemptions({
    { path = "src/reader.luau", category = "open", limit = 1, reason = "Opens the input stream once." },
}, 20)
local limits = Checks.countBaseline.read("counts.json")
assert(Checks.countBaseline.check(counts, limits, print) == 0, "fix the reported increases")
```

- `Checks.exemptions(entries, minChars)` requires nonblank `path`, trimmed UTF-8 `reason` >= `minChars`, and optional positive integer `limit` (omitted = unlimited). Missing keys grant 0.
- Baselines are JSON maps of nonblank keys to positive integers (missing file = empty). `write(path, counts)` sorts keys and refuses increases/new keys; pass `Checks.countBaseline` directly as the store for `Checks.specSource.check`.
- To ratchet reductions, fail on nonempty `reducedKeys` from `compare(counts, limits)` and compare against `decode(previousSource)` from a trusted revision before writing.
