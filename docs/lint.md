# Lint policy

Run `lute lint -c lint.config.luau` on maintained Luau code. The gate also runs strict `luau-lsp analyze` on source, tests, tools, examples and lint configuration. The analyzer uses installed SDK types. It ignores diagnostics inside external SDK and generated build directories.

Give exported records and callbacks specific types. Use `unknown` for values that cross a dynamic boundary. Validate those values before use. A strict directive alone does not prove safety. Do not hide weak types behind aliases or casts that bypass validation.

`tools/check-no-any.luau` parses maintained Luau files. Each file must start with `--!strict`. Explicit `any`, type assertions (`::`), `--!nonstrict` and `--!nocheck` fail the gate. Use specific types and generics that preserve the relationship between inputs and outputs.

The lint configuration enables Lute defect rules. It disables only `global_function_in_scope` and `unused_variable`. In the pinned runtime, these rules incorrectly report forward recursion and locals used as assignment bases. `luau-lsp` still reports unused locals.

## Consumer specifications

Select a ruleset:

```console
lute run tools/verify-check.luau --ruleset generic path/to/specifications
lute run tools/verify-check.luau --ruleset roblox path/to/specifications
```

Both rulesets treat `*.verify.luau` as portable specifications. `*.lute.verify.luau` is an explicit host variant. The generic ruleset rejects ambient scheduling and clocks in portable specifications. It rejects unmeasured `--!native` annotations in all specifications. The Roblox ruleset also recognizes `*.roblox.verify.luau` as a host variant. It rejects `game` and `workspace` in portable specifications. It rejects these calls in all specifications: `PublishAsync`, `PostAsync`, `RequestAsync`, `CreateAssetAsync` and `SavePlaceAsync`. A general linter cannot determine these architectural requirements.

The tool calls `Consumer.scanTree(root, { ruleset, listDir, readFile })` from the [consumer root](../src/consumer/init.luau). A `Ruleset` contains `{ name, hostVariantSuffixes, hostGlobals, externalMutationMembers }`. A call without a ruleset raises an error. `scanTree` traverses files, finds specifications and tracks exemptions. It also calls `scanProductionPaths` for all discovered paths, including files that are not specifications. This detects `.verify.luau` files and Verify imports in production source graphs. A consumer lint runner can call `Consumer.scan` and `scanProductionPaths` directly.

The following Verify paths support existing configurations. For new adopters, see [source rule migration](#source-rule-migration).

Load `src/checks/lint-rules/type_boundaries.luau` in the Lute configuration's
`rulepaths` to reject explicit `any` type references and expression type assertions.
The rule reports each syntax node, including nested assertions and casts to concrete types.
Names, string literals and comments containing the same text are permitted by this rule.
Keep the strict-directive check enabled separately.

For file-based lint, add `src/checks/lint-rules/source_directives.luau` to the
same list. It checks the first line, rejects directives that weaken strict
checking, and flags explanatory comments including trailing and comment-only
files. It permits tool directives and MIT notices. Keep repository checks for
additional directive restrictions, configuration files and provenance.

Call the function exported by `src/checks/lint-repository.luau` from a
repository-root gate step to lint all maintained Lua and Luau files selected
by Git. It includes untracked source, checks coverage in bounded batches and
fails on a skipped file, a diagnostic or a Lute error.

For host and dependency restrictions, put a repository-owned module in
`rulepaths` that returns `create({ config.boundary })`, where `create` is
`src/checks/boundary-lint.luau`. It accepts the same root, excluded paths and
denylist rules as the repository boundary check and reports matching lines.
The standalone boundary check also verifies that required roots exist.

A repository can return `create(Consumer.generic, true)` from a local rule
module, with `create` imported from `src/checks/specification-lint.luau`.
Select `Consumer.roblox` for engine-specific host and external mutation rules.
It evaluates Verify's consumer policy on specification files and preserves host
variant suffixes. The second argument enables compact harness calls. Use
`false` where the raw harness itself is the subject. Production manifest and
source graph checks still belong in the gate.

Verify scopes the consumer specification rule out of three self-tests. The
environment suite exercises the simulated scheduler directly. The consumer
and checks suites quote forbidden directives as diagnostic fixtures. The
other lint rules still run across these files.

## Source rule migration

For new configurations, load `adapters/lute/lint-rules/type_boundaries.luau`
and `adapters/lute/lint-rules/source_directives.luau` from
[Execute](https://github.com/voidmeld/execute). Replace the two Verify paths in
`rulepaths` together. The rule names, diagnostics and options stay the same.
The Verify paths are deprecated and remain available to dependency-free adopters.

Keep specification portability, prohibited host operations, source reads and
compact harness calls in Verify. Execute's call scanner, register-limit check
and silent-fallback check do not implement these policies. The repository lint
runner and configurable module-boundary rule also have no independent Execute
implementation. They are candidates for Execute's Luau tools. Keep using the
Verify paths until equivalent replacements are available.
