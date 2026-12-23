# Consumer API

`Consumer` diagnoses specifications of repositories using Verify ([lint policy](../lint.md)). Callers choose rulesets and exit behavior.

## Consumer diagnostics

### `Consumer.generic`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).
`generic: Ruleset` — frozen portable specification ruleset.

### `Consumer.roblox`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).
`roblox: Ruleset` — frozen ruleset adding Roblox host-global and external-mutation rules.

### `Consumer.scan`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).
`scan(contents, path, ruleset) -> { Finding }` — returns ordered `{ code, offset, reason, fix }` findings; malformed rulesets raise.

### `Consumer.scanProductionPaths`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).
`scanProductionPaths(paths) -> { ProductionFinding }` — flags verification code paths inside a caller-supplied production graph.

### `Consumer.scanTree`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).
`scanTree(root, options) -> TreeReport` — returns specification and production-path findings using supplied file operations; empty root or malformed rulesets raise.
