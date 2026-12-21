# Repository checks

Require `src/checks` from the installed package. This Lute-only package owns repository check mechanisms. The caller owns policy, discovery roots, public entry points, license requirements and exceptions. The package does not select a repository policy or terminate the process.

Unless stated otherwise, checks return an array of diagnostic strings, and an empty array passes. Infrastructure errors such as unreadable files, invalid discovery roots and failed Git enumeration throw. Callers must fail the producer when a check throws. `cleanClone` reports subprocess failures as findings. Paths are relative to the working directory unless stated otherwise. No check changes cwd.

```luau
local Checks = require "@verify/src/checks"
local findings = Checks.boundary {
    root = "src/core",
    rules = { { pattern = "@std/", plain = true, why = "core must be portable" } },
}
assert(#findings == 0, table.concat(findings, "\n"))
```

## Configuration

Configuration types live beside each implementation and are exported as Luau types. All arrays and maps below are owned by the caller. The package does not change them.

| Call | Configuration and behavior | Contract falsifier |
| --- | --- | --- |
| `Checks.walk` | `paths(root, suffixes, into?)`, `pathsSkipping(root, suffixes, skip)`, `files(root, suffixes)`, `filesSkipping(root, suffixes, skip)`, `lineOf(source, offset)`. Sorted depth-first traversal; skip receives root-relative path and entry kind before descending. Missing roots yield no files. Files contain `path` and `contents`. | Unsorted output, descent into an excluded subtree, or incorrect newline count. |
| `Checks.temporaryDirectory` | `root()` selects the system temporary root. `run(parent, prefix, body)` allocates a unique directory, returns the body result and removes the directory on success or error. Prefix permits letters, digits and hyphens. Cleanup failure throws. Windows retries cleanup after removing read-only attributes. | A thrown body leaves its directory behind, a second allocation reuses a live directory, or a traversal prefix escapes the parent. |
| `Checks.denylist.scan` | `(path, source, rules, allowedLiterals?)`. Each rule has `pattern`, `why`, optional `plain` for literal matching, and optional `exempt[path]` justification. Literal allowances are keyed by exact path, masked before scanning while keeping line positions. One finding per matching rule. No embedded denylist policy. | A forbidden spelling passes, a pattern is interpreted when `plain` is true, or an allowance for one path masks another path. |
| `Checks.boundary` | `{ root, rules, exclude?, allowMissing?, allowEmpty? }`. Reads `.luau` recursively. `exclude` is a path pattern. Missing or empty roots fail unless explicitly allowed; `allowMissing` permits only missing roots. | A matching host rule passes or an excluded spec is scanned. |
| `Checks.leakage` | `{ root?, untracked?, suffixes?, exclude?, include?, exempt?, rules, allowedLiterals? }`. Git selects cached files and optionally nonignored untracked files. `root` defaults to cwd. `suffixes` defaults to all files; `exclude` is an exact path-to-boolean map. `include` keeps only paths at or under the listed prefixes, and `exempt` drops paths at or under its prefixes; a prefix matches a whole path segment. Deleted files are skipped, duplicates removed. Rule paths and allowances remain relative to the Git root. | An included forbidden file passes, an ignored file is scanned, or Git enumeration failure passes. |
| `Checks.noAny` | `{ root?, untracked?, exclude?, include?, exempt? }`, same Git selection as leakage, restricted to `.luau` and `.lua`. Requires an initial strict directive and rejects nonstrict/nocheck opt-outs, explicit `any` and every type assertion through the syntax policy. | A type assertion or opt-out passes, or ordinary quoted text fails. |
| `Checks.testManifest` | `{ path, rules, entries?, write?, format? }`. Corpus rules are `{ root, pattern, exclude? }` in walk order. Check mode compares loaded `entries` with discovery, including duplicates, omissions and ordering. Write mode emits a strict frozen manifest at `path` and invokes optional `format(path)`. Callers load their own manifest to keep module-relative resolution. | A missing, extra, duplicate or reordered entry passes; write omits a discovered spec. |
| `Checks.publicSurface` | `{ docs, packages, undocumented?, recursive?, codeReferences?, includeTypes? }`. Each package is `{ prefix, entry, load }`; `entry` is its actual `.luau` file, `load()` returns the caller-resolved module. Default docs are exact `###` code headings. Recursive mode descends non-uppercase table fields, guards cycles and can read inline code references with inferred parent headings. `includeTypes` permits declared entry-point type exports in docs. `undocumented` maps exact export names to justification. Missing files, failed loads, non-table modules, missing docs and stale docs fail. | An undocumented export or stale docs pass; a failed module load passes; recursive exports disappear. |
| `Checks.comments` | `{ roots?, files?, configFiles?, selection?, allowed?, lineDirectives?, licenseFragments?, write? }`. Luau parser trivia detects comments, including interpolated expressions. `roots` walks `.luau`; `files` names explicit sources; `selection` uses the Git selector and given suffixes. `allowed` holds comment-text patterns. `lineDirectives` restricts these allowances to line-leading whitespace. Every license fragment must match within the comment to allow a notice. Config files reject unquoted hash comments except a shebang at byte one. Write mode masks prohibited Luau comments preserving newlines and removes config comments, returning no findings after the write. | A comment in an interpolated expression passes, quoted comment text fails, or rewrite changes quoted text/directives. |
| `Checks.provenance` | `{ forbiddenPaths, license, licenseFragments, licensePrefix?, requiredText?, lock?, dependencyCommand?, root?, skip?, suffixes?, descriptors?, noticeNames?, expectedNotices?, scriptExceptions?, forbiddenSuffixes?, justifiedSuffixes? }`. Required text maps file paths to literal fragments. A configured lock must exist before running the dependency command. Optional recursive audit uses root-relative skip prefixes, descriptor basenames, notice basenames and suffix policy. Notices use exact root-relative paths and must exist with at least 40 bytes. Script exceptions must exist and have at least 20 justification characters. License and forbidden/required/lock paths are cwd-relative independently of the optional audit root. | A changed grant, missing lock, failed dependency command, unmanaged nested notice/descriptor or unjustified script passes. |
| `Checks.cleanClone` | `{ root?, prefix?, command, env?, requiredPaths? }`. Requires readable HEAD and clean Git status before cloning with `--no-local`, checks out that exact HEAD, runs `command` in the temporary clone and cleans it. Root defaults to cwd; give an absolute root when using an override. Environment overrides merge into inherited process environment; required paths are checked as given. Dependency cache preparation/verification belongs in the caller's command and environment. No working-tree files are copied into the clone. | Dirty or uncommitted content passes, a clone gate failure passes, required cache absence passes or temporary cleanup fails silently. |
| `Checks.lintRules` | `globalTableUsage`, `typeCheckInsideCall`, `badStringEscape` each expose standard Lute `{ name, lint }`. Configure Lute `rulepaths` to the corresponding files under `src/checks/lint-rules/`. The first rule takes `options.allow` exact paths or path suffixes normalized across Windows separators. The others inspect syntax for misplaced comparisons inside type calls and invalid escapes in quoted/interpolated strings. Configure ignores/severity in the consumer's lint config. | Shared global access, a comparison inside a type call or an invalid escape yields no diagnostic; shadowed locals or valid escapes are flagged. |
| `Checks.agentic` | `{ policy }`. Audits instruction files against the [agentic standard](https://github.com/voidmeld/execute/blob/main/docs/AGENTIC-STANDARD.md) policy and returns its findings plus `{ bytes, budget, skills }` cold context when the policy sets a budget. Skill descriptions are summed per skills folder and only the largest folder is charged; `skills` names it. A policy refusal is the single finding. `Checks.agenticCli(args, write?)` prints the same and returns the exit code, so `tools/check-agentic.luau` is one line. | `tests/agentic.lute.verify.luau` fails an unlisted reachable document, a long sentence, a broken route and a budget exceeded by the largest skills folder. |

Rules also accept `allMatches = true` to report every occurrence and `exempt[path .. ":" .. matched]` to exempt only an exact matched literal in one file. A permitted first occurrence never hides a later forbidden occurrence. Without `allMatches`, scanning stops at the first nonexempt finding.

`tests/checks.lute.verify.luau` runs the shared success/failure contracts with real temporary files, Git selection and disposable committed clone fixtures. Existing type-policy specifications cover additional dynamic-type syntax boundaries. The repository gate's existing check producers call this package through configured thin commands; the package itself has no CLI or policy defaults.

Portable source checks are available at `src/checks/silent-fallbacks`, `src/checks/register-limit`, `src/checks/call-scanner` and `src/checks/source-scan`. Use `src/roblox/attribute-access` for Instance attribute policy. Adopters provide their own roots, policy and host operations.

## A worked boundary policy

This example keeps a portable package free of host imports. It allows one adapter file a single justified exception, and it lets existing violations only shrink.
The policy lives in your repository. Verify supplies the scan, the allowance index and the baseline.

```luau
local Checks = require "@verify/src/checks"

local RULES = {
    { category = "host", pattern = "@std/", plain = true, why = "portable code takes host services as arguments" },
    { category = "engine", pattern = "game:GetService", plain = true, why = "portable code receives its services" },
}
local allowed = Checks.exemptions({
    {
        path = "src/portable/clock.luau",
        category = "host",
        limit = 1,
        reason = "The default clock adapter reads the host time once.",
    },
}, 20)

local counts: { [string]: number } = {}
for _, file in Checks.walk.files("src/portable", { ".luau" }) do
    for _, rule in RULES do
        local scanRule = { pattern = rule.pattern, plain = rule.plain, why = rule.why, allMatches = true }
        for _ in Checks.denylist.scan(file.path, file.contents, { scanRule }) do
            local key = file.path .. ":" .. rule.category
            local allowance = allowed[key] or 0
            if allowance > 0 then
                allowed[key] = allowance - 1
            else
                counts[key] = (counts[key] or 0) + 1
            end
        end
    end
end

local limits = Checks.countBaseline.read "tools/boundary-counts.json"
assert(Checks.countBaseline.check(counts, limits, print) == 0, "remove the new boundary violations")
```

Each part has one job.

| Part | Role | Who owns it |
| --- | --- | --- |
| `category` | Names a rule, so one file can hold separate counts for separate rules. Keep it free of colons. | Your policy |
| Exemption `limit` | The number of occurrences that one justified entry excuses in one file. Omit it to excuse every occurrence there. | Your policy, with a reason of at least the length you pass |
| `countBaseline` | The recorded number of unexcused findings per `path:category` key. A count may fall and may never rise. | A JSON file in your repository |

Create the baseline once with `Checks.countBaseline.write("tools/boundary-counts.json", counts)` after a complete scan. A file without violations needs no entry.
An exemption is a permanent, reviewed exception. A baseline entry is debt that a later change removes. Use `Checks.boundary` alone when the tree is already clean and needs neither.

## Per-file counts

To introduce a rule where violations already exist, count its findings by exact path. For independent rules,
use a separate map per rule or key each count by `path .. ":" .. category`. Keep category names free of
colons. Omit zeros. A reduction in one file or category can never pay for a rise elsewhere.

```luau
local Checks = require "@verify/src/checks"
local baseline = Checks.countBaseline
local allowed = Checks.exemptions({
    { path = "src/reader.luau", category = "open", limit = 1, reason = "Opens the input stream once." },
}, 20)
local counts = {}
for _, hit in findings do
    local key = hit.path .. ":" .. hit.category
    local allowance = allowed[key] or 0
    if allowance > 0 then
        allowed[key] = allowance - 1
    else
        counts[key] = (counts[key] or 0) + 1
    end
end
local limits = baseline.read("counts.json")
assert(baseline.check(counts, limits, print) == 0, "fix the reported increases")
```

Build the exemption index once per scan. Each entry requires a nonblank path and a reason.
The minimum is a positive integer in UTF-8 code points after trimming leading and trailing whitespace.
Each optional `limit` is a positive integer. Omitting it allows all occurrences of that exact key.
Omit `category` for a path-only index. Missing keys grant no allowance.

Store the baseline as a JSON object of nonblank keys and positive integers. A missing file reads as empty,
so any finding fails. Use `baseline.write(path, counts)` on a complete scan to create the first baseline.
Later writes sort the keys and refuse increases or new keys. A check never rewrites a file.
Use `baseline` directly as the store argument to `Checks.specSource.check`.

For a gate that requires every cleanup to lower the recorded limits, call
`baseline.compare(counts, limits)` and fail on nonempty reduced keys too. These include removed files.
To catch hand-edited increases, also compare `limits` with `baseline.decode(previousSource)` from a trusted
revision. The caller selects the revision and supplies its contents. Run both comparisons before writing.
