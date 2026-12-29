# Checks API

`Checks` holds reusable Lute-only repository checks (returns diagnostic string arrays without exiting; empty passes; CWD-relative paths). See [repository checks](../checks.md) for config fields and falsifiers.

## Repository checks

### `Checks.walk`

Source: [src/checks/walk.luau](../../src/checks/walk.luau).
`paths(root, suffixes, into?)`; `pathsSkipping(root, suffixes, skip)`; `files(root, suffixes)`; `filesSkipping(root, suffixes, skip)`; `lineOf(source, offset)` — sorted DFS traversal and 1-based line lookup (missing roots yield empty; read errors propagate).

### `Checks.countBaseline`

Source: [src/checks/count-baseline.luau](../../src/checks/count-baseline.luau).
`decode(source)`; `read(path)`; `write(path, counts)`; `compare(counts, limits) -> failures, reducedKeys, total`; `check(counts, limits, report) -> number` — ratchet per-key violation counts (`write` raises on increases; `check` returns `1` on increase, `0` otherwise).

### `Checks.exemptions`

Source: [src/checks/exemptions.luau](../../src/checks/exemptions.luau).
`exemptions(entries, minimum) -> { [string]: number }` — builds per-path or `path:category` allowances ([per-file counts](../checks.md#per-file-counts)); duplicate keys, short reasons, or invalid limits raise.

### `Checks.sourceHost`

Source: [src/checks/source-host.luau](../../src/checks/source-host.luau).
Lute filesystem host (`exists`, `kind`, `children`) for `src/checks/source-scan`.

### `Checks.temporaryDirectory`

Source: [src/checks/temporary-directory.luau](../../src/checks/temporary-directory.luau).
`root() -> string`; `run<T>(parent, prefix, body) -> T` — runs `body` in a unique temp directory and always removes it (invalid prefixes or cleanup failures raise).

### `Checks.denylist`

Source: [src/checks/denylist.luau](../../src/checks/denylist.luau).
`scan(path, source, rules, allowedLiterals?) -> { string }` — scans `source` against caller rules with exact-path literal allowances preserving line positions.

### `Checks.boundary`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).
`boundary(config) -> { string }` — source-boundary findings; invalid/missing roots raise unless allowed.

### `Checks.harnessBoundary`

Source: [src/checks/harness-boundary.luau](../../src/checks/harness-boundary.luau).
`check(config) -> { string }`; `scan(source, resolve, isHarness) -> { edges, gated }`

Finds modules that a shipped build carries only for a test harness, unused modules, and eager requires that the build leaves out.
- `config` is `{ modules, entries, read, resolve, isHarness, external? }`. `isHarness(name)` recognizes the globals, fields, attribute names and strings that mark a harness run.
- `scan` follows conditions, early exits, `assert`, locals and short circuits. An unknown condition counts as live, so the check never hides a live module. Dynamic requires are not seen.

### `Checks.leakage`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).
`leakage(config) -> { string }` — denylist findings over Git-selected files; Git/read errors raise.

### `Checks.noAny`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).
`noAny(config) -> { string }` — strict-type policy findings (malformed source fails closed).

### `Checks.specStyle`

Source: [src/checks/repository.luau](../../src/checks/repository.luau).
`specStyle(config) -> { string }` — specification-style findings over Git-selected files.

### `Checks.testManifest`

Source: [src/checks/manifest.luau](../../src/checks/manifest.luau).
`testManifest(config) -> { string }` — checks or writes the frozen test manifest.

### `Checks.publicSurface`

Source: [src/checks/surface.luau](../../src/checks/surface.luau).
`publicSurface(config) -> { string }` — reports undocumented exports, stale docs, failed package loads, and duplicate headings.

### `Checks.comments`

Source: [src/checks/comments.luau](../../src/checks/comments.luau).
`comments(config) -> { string }` — reports or strips prohibited Luau and config comments.

### `Checks.provenance`

Source: [src/checks/provenance.luau](../../src/checks/provenance.luau).
`provenance(config) -> { string }` — checks license fragments, forbidden paths, required text, locks, and nested notices.

### `Checks.agentic`

Source: [src/checks/agentic.luau](../../src/checks/agentic.luau).
`agentic(config: { policy: string }) -> ({ string }, { bytes, budget, skills }?)`.
Audits instruction files against the policy and returns cold-context bytes (every `root` and `cold` file plus the largest skills folder's descriptions; equal sums charge first alphabetically). `library <dir>` requires listed skills to reference each `<dir>/<package>/skills/<name>/SKILL.md` (`library-skill not exposed` otherwise).

### `Checks.agenticCli`

Source: [src/checks/agentic-cli.luau](../../src/checks/agentic-cli.luau).
`agenticCli(args, write?) -> number` — prints cold-context summary (`cold-context <used>/<budget> bytes with <folder> descriptions <n>`), findings, and rerun command; returns exit code.

### `Checks.bloat`

Source: [src/checks/bloat.luau](../../src/checks/bloat.luau).
`check(config: { policy: string }) -> ({ string }, Report?)`; `policy(value) -> Policy`; `audit(policy, paths, read) -> Report`; `auditCached(policy, paths, read, keyOf?, cache?) -> (Report, Cache)`; `fingerprint(policy) -> string`; `matches(path, glob) -> boolean`; `literalShare(text) -> number`

- `check` loads the [bloat policy](../checks.md#bloat-policy) and audits tracked and new files. It skips ignored and binary files. A missing or invalid policy gives one finding and no report. Git and read errors raise.
- `audit` does the same work on the paths and the reader that you supply. `Report` is `{ findings, trees, files, lines }`.
- `auditCached` gives the same report and a `Cache` for the next call. It reads a file again only when `keyOf(path)` differs from the cached key. A `nil` key always reads and stores nothing. A cache from a different policy is ignored. Use a key that changes with the file bytes, such as a digest.
- `fingerprint` returns the text that identifies a policy in `Cache.policy`. Equal policies give equal text.
- `matches` and `literalShare` help you select policy values.

### `Checks.bloatCli`

Source: [src/checks/bloat-cli.luau](../../src/checks/bloat-cli.luau).
`bloatCli(args, write?) -> number` — prints each tree total, the findings and the rerun command; returns the exit code. The policy path defaults to `tools/bloat.policy`.

### `Checks.cleanClone`

Source: [src/checks/clean-clone.luau](../../src/checks/clean-clone.luau).
`cleanClone(config) -> { string }` — verifies clean HEAD, clones `--no-local`, runs `command`, and cleans up.

### `Checks.lintRules`

Source: [src/checks/init.luau](../../src/checks/init.luau).
Exports Lute `{ name, lint }` rules: `globalTableUsage`, `typeCheckInsideCall`, `badStringEscape`, `typeBoundaries`, `sourceDirectives`.

### `Checks.specSource`

`Checks.specSource.count(roots)` finds specifications reading Luau source text; `Checks.specSource.compare(counts, allowances)` checks counts against per-file allowances.
