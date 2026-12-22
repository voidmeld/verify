# Consumer API

`Consumer` diagnoses the specifications of a repository that uses Verify.

## Consumer diagnostics

These functions report findings. The caller selects a ruleset and decides whether to fail.
The [lint policy](../lint.md) describes adoption.

### `Consumer.generic`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).

`generic: Ruleset`

Returns: The frozen portable specification ruleset.

Failures: The value grants no host authority.

```luau
local findings = Consumer.scan("return {}", "case.verify.luau", Consumer.generic)
```

### `Consumer.roblox`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).

`roblox: Ruleset`

Returns: The frozen ruleset with Roblox host-global and external-mutation rules.

Failures: The value grants no permission for an external operation.

```luau
local findings = Consumer.scan('game:GetService("Players")', "case.verify.luau", Consumer.roblox)
assert(#findings > 0)
```

### `Consumer.scan`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).

`scan(contents: string, path: string, ruleset: Ruleset) -> { Finding }`

Returns: Ordered findings with code, source offset, reason and fix.

Failures: A malformed ruleset raises. Findings do not stop the process.

```luau
local findings = Consumer.scan("task.wait()", "case.verify.luau", Consumer.generic)
assert(#findings == 1)
```

### `Consumer.scanProductionPaths`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).

`scanProductionPaths(paths: { string }) -> { ProductionFinding }`

Returns: Findings for verification code in a production graph.

Failures: It expects a path array. It does not discover the graph itself.

```luau
local findings = Consumer.scanProductionPaths({ "src/check.verify.luau" })
assert(#findings == 1)
```

### `Consumer.scanTree`

Source: [src/consumer/init.luau](../../src/consumer/init.luau).

`scanTree(root: string, options: TreeOptions) -> TreeReport`

Returns: Specification findings and production-path findings from supplied file operations.

Failures: An empty root, missing file operations or malformed ruleset raises. File errors propagate.

```luau
local findings = Consumer.scanTree(specRoot, treeOptions)
```
