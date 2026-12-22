# Execution contract

A plan is a finite set of units, declared capabilities and policy. Verify executes the plan. The consumer defines each locator and provides the authorized host.

`Core.execute` validates the plan draft. It normalizes IDs, locators, groups, tags, requirements, weights and policy. Duplicate IDs, duplicate locators and invalid fields fail. Selection narrows the plan by IDs, tags, capabilities, groups or a predicate. The predicate sees the same source-bearing subject that harness and session selection use. Partitioning assigns every unit once and keeps fixture groups whole. Count batching and weighted batching are deterministic functions of the authored metadata. The plan digest binds the meaning of a plan, not its timing.

All selection and partitioning use the plan. Consumers own discovery and changed-file reachability. Verify has no second scheduler.

## Host boundary

`Core.execute(plan, host, options?)` drives these steps:

- Capability negotiation.
- Fixture setup and cleanup.
- Batching.
- Run deadlines.
- Failure accounting and report composition.

A host provides `runBatch`. Optional parallel dispatch and artifact routing keep the same report semantics. `host.runQueue(parallel, take, deliver)` is an optional rolling dispatch adapter. It runs at most `parallel` batches at once. Each free worker calls `take()` for its next batch, calls `runBatch`, then calls `deliver(batch.index, outcome)`. `take()` returns nil when no work remains or dispatch must stop. The adapter waits for every batch in flight before it returns. The Lute host implements this adapter. Hosts without it keep the `runBatches` dispatch groups. The executor checks cancellation, run deadlines and fail-fast before each new queued dispatch. It keeps attempt records in batch order even when batches finish in another order. Every missing or unexpected outcome stays visible. A batch outcome is `returned`, `faulted`, `timed_out` or `cancelled`. Only a returned valid report carries verdicts. The host must stop timed-out and cancelled work and account for every dispatched batch. A clean exit without the expected report is a fault.

`execute` derives completeness from the original plan. Narrowing, missing results, infrastructure faults and contradictory retries stay explicit facts. A narrowed pass is not the complete gate.

Retries apply only to declared infrastructure outcomes. The report keeps every attempt. Verify never retries an ordinary assertion failure to obtain a pass. Fixture and cleanup failures stay visible independently. Artifact sinks return references. A reference is not proof of durability or authenticity.

`src/core` exports the types `Host`, `BatchOutcome`, `ExecutionOptions`, `PlanPolicy` and `ExecutionReport`. [Behavioral tests](../tests/execution.verify.luau) exercise dropped, reordered, duplicate, forged and disagreeing deliveries with the injected fake host.

## Case lifecycle and waits

Every host uses the [ordinary harness context](experience.md#one-case-model).

1. Acquire actors and resources in `bind(context)`.
2. Register cleanup with `context:defer` before each fallible acquisition.
3. Perform readiness queries with `context:await`.
4. Put actions, assertions and checkpoints in the case.

The harness keeps body failures and cleanup failures independently. Verify has no separate lifecycle, actor runner or transcript verdict model.

Use `Lute.host` for an external process-tree deadline. It bounds each worker process.

## Lute workers

`Lute.host({worker, command?, directory?, capabilities?, arguments?, deadlineSeconds?, ...})` starts one process per batch. The host runs `<command> <worker> <batch.json> <result.json>`. It appends `arguments` after a `--`. The worker derives a selection from `--case=`, `--tag=`, `--tier=`, `--name=` (a case-name substring) and `--source=`.

The batch deadline or the host `deadlineSeconds` (default 60) bounds the process tree of the worker. Use a separate directory for each concurrent run. The batch inputs and reports stay available for failure diagnosis. The consumer isolates its own output files.

Two worker styles exist:

- `worker` loads a registration function that each module returns.
- `selfRegisteringWorker` calls `load(locator, harness)`. An existing BDD surface can then register against the private harness of each unit.

Both styles use the same session and failure classifier. Importing them creates no global registry. [The self-registering example](../examples/self-registering-worker.luau) shows the caller seam.

An explicit `classifyLoadFailure` can name a recognized prerequisite as skipped or unsupported. An unrecognized or throwing classifier leaves a hard failure. A successful load followed by a broken registration is a failure. Every missing source stays a named case.

The host returns the report that the worker writes. It does not use the exit status of the worker. A missing or unreadable report is a fault. A timeout is `timed_out`. Load, registration and empty-discovery outcomes are ordinary case results and `Core.execute` facts.

`Lute.corpus` provides these parts:

- Injected discovery rules and require-affinity grouping.
  `discover({ listDir, rules, order?, compare? })` accepts `fs.listDirectory` of the runtime directly.
  `order = "sorted"` (default) sorts the final paths. `order = "walk"` keeps the visit order.
  `compare(left, right)` replaces `<` for entry names and for sorted paths.
- Literal subset matching, worker bounds and stable lock text.

A query that matches nothing selects nothing. The consumer owns filesystem discovery and the committed complete corpus. A static require scan cannot infer dynamic edges. `Lute.decodeBatch` reads the plan-batch file that a worker receives.

### Limits

The batch deadline kills the process tree of the worker, including grandchildren.

- On POSIX, `sh` kills the process group of the worker. Verify creates the group without a terminal. It tries shell job control, then `setsid`, then `perl` `setsid`, and it proves that the group exists before it starts the command.
- On Windows, the Lute watchdog `src/lute/tree-watchdog.luau` starts a reporter process that records its process ID and runs the command. At the limit, the watchdog kills the tree of the reporter with `taskkill /T /F`. The watchdog returns the exit code, stdout and stderr in one length-framed record.

Both watchdogs also end the command within seconds when the process that started it is gone, for example a gate that was killed. The specs of the Windows check use a stand-in for `taskkill` and have not run on Windows.

A command that a signal ended fails with exit code 128 plus the signal, as in a shell. So does a command whose watchdog was killed. The host refuses the report of a killed worker, even a complete one.

If no mechanism works, the run does not start the command. It returns `unsupported = true` and `ok = false`, so the capabilities `posix-process-groups` and `process-tree-kill` are never claimed falsely. `src/lute/runtime.luau` selects `tree` on Windows and the POSIX mechanism elsewhere. Each worker resolves its own `require` paths relative to its script.

## Retained heap estimates on Lute

`Lute.memory.measure({ setup, run, teardown, iterations, warmup?, afterRun?, rehearsals? }, options?)` performs a separate workload pass. It reads the baseline heap. It then runs setup and the declared iterations. It reads the mounted heap, runs teardown and releases local state. Finally, it reads the heap again. Cleanup runs after a workload failure. The result includes the raw readings and three nonnegative deltas in KiB. Call it outside timed measurements.

`rehearsals` (default 0) runs that many complete lifecycles before the baseline is read. Set it to 1 when the first lifecycle fills a one-time cache. Examples include a table created on demand or the first use of a code path. Growth that repeats every lifecycle still appears as teardown retention.

`Lute.memory.settle(options?)` estimates the heap low-water mark after collection progress. Lute does not expose forced collection. Weak-reference witnesses mark collection progress while small temporary allocations drive the collector. The first witness cycle is excluded; later cycles sample the lowest observed heap. The method is `gc-witness-low-water/5`. It estimates retained Luau heap, not exact reachable bytes, process RSS or Roblox engine memory.

Options are `cycles` (default 4, at least 2), `maxAllocations` (default 1000000) and `deadlineSeconds` (default 5). Invalid readings and incomplete collection progress raise an error. They do not produce a passing measurement. Each endpoint has its own allocation and time bounds. Each pressure allocation is one 8 KiB buffer. Version 1 used one 64-entry table per allocation. Compare measurements collected with the same method version. `Lute.memory.create({ now, heap, witness, pressure })` injects the host operations. `witness()` returns a weak table with a `token` field that becomes nil after its object is collected.

`measure` holds a block of strings and then makes and drops a second block of the same size, so the string table grows one step ahead and keeps that headroom through a measurement. The table resizes in large steps, so without headroom a change of a few strings, or of the paths in a checkout, could read as megabytes. `mountedKb` is the mounted reading less the baseline, which is the heap the workload holds while mounted, including memory that outlives teardown. `releasedKb` is the mounted reading less the teardown of the same lifecycle, which is what teardown frees. `teardownRetainedKb` is the teardown less the baseline, which is what survives the lifecycle.

The consumer owns comparison thresholds and unchanged-versus-unchanged noise validation. A small heap difference alone does not establish a regression.

## Declarative gates

`Gate.define({ id, producers, policy? })` declares what a run must produce. `Lute.gate.run(gate, options?)` executes it through `Core.execute`. The result is one plan and one `Core.Report`. No second scheduler and no second record exist. Another host calls `Gate.run(gate, executor, { runId, ... })` with an injected `{ now, wait, start }`.

`Lute.gate.run` accepts `options.processLimit`, a positive integer that limits concurrent command process trees and test worker process trees across the run. Each command and each running test batch uses one slot. Pending commands take the next free slots before test batches. Tests can use a command's slot as soon as the command exits. Producer concurrency and test `workers` limits still apply. Waiting for a slot counts toward the producer deadline. A queued test's source deadline starts when it gets a slot. With no `processLimit`, process concurrency keeps the limits of the gate definition. The limit counts process trees, not the threads or child processes that a command starts.

| Producer | Fields | Runs |
| --- | --- | --- |
| `tests` | `worker`, `locators`, `command?`, `silent?`, `isolate?`, `workers?`, `sourceDeadlineSeconds?`, `args?`, `cases?` | The default runs all files in one [Lute worker](#lute-workers). Setting `workers` divides the files among at most that many processes. Files within a batch share a VM. `command` replaces the worker command of the gate. With `isolate`, one worker process runs per locator, `workers` at a time. The gate accounts them as this one producer. |
| `command`, `build`, `native` | `argv`, `env?`, `cwd?`, `exit?`, `report?` | An argument vector in a bounded process tree. `env` adds to the inherited environment. `cwd` sets the working directory. No shell wrapper runs. `native` must name its host in `requires`. |
| `benchmark` | `benchmark` or `collection` | A [benchmark](experience.md#benchmarks) or a benchmark collection in this process, alone by default. A producer names one of the two. |

Fields of the `tests` producer:

- `sourceDeadlineSeconds` bounds each isolated source. The producer deadline also bounds it. One hung source times out alone.
- Test producers use the ordinary execution plan and Lute host. Isolated sources dispatch in batches of at most `workers`; returned reports keep their case IDs.
- Every locator must report a case unless `silent` names it.
  A silent module can report no case because another module requires it.
  A consumer declares `silent`. Verify never infers it.
- `cases` declares the exact case census. A missing case or an unexpected case fails the producer.
- `args` go to each worker after `--`.
- A load, registration, hang or fault of one isolated source becomes a failed or timed-out case. The case names the locator of that source and counts once.

### Producer and policy fields

Every producer has a unique `id`. It can also set these fields:

- `why`: one line that `Gate.list` and `Gate.explain` show.
- `after`, `tier`, `tags`, `requires` and `exclusive`.
- `deadlineSeconds`. The default is `policy.commandDeadlineSeconds` (300).

Policy sets `concurrency` (default 1), the whole-run `deadlineSeconds`, `failFast`, `deferrals` and `reuse`.

### Run rules

- **Order and concurrency.** Producers start in declaration order after everything that they run `after` has passed.
  No more than `concurrency` producers run at once. An exclusive producer runs alone.
  A producer after one that did not pass is `blocked`.
- **Deadlines.** Verify bounds each command as it bounds a worker. It kills its process tree at the limit, in whole seconds rounded up.
  The run deadline clamps each start. Producers that the deadline prevents from starting are `timed_out`.
- **Exit and reports.**
  - Exit zero passes, unless `exit` maps the code to `passed`, `failed`, `deferred` or `unsupported`.
  - A producer with `report` must also deliver a report from the current run.
    `{report}`, `{run}`, `{tier}` and `{cases}` in `argv` become the report path and the run ID.
  - The command writes `Lute.gate.writeReport(path, run, report)`. It is the `{ runId, report }` envelope that the Roblox report channel uses.
  - Verify deletes any file at the report path before the run.
  - The producer fails for another run ID, an undecodable report, fewer than `report.minimum` cases or a missing `report.cases` entry.
    `report.exact` also rejects a case that `report.cases` does not name.
  - The exit and the report must agree.
  - Adopted cases are named `<producer>:<case>`.
- **Selection.** `{ ids, tiers, tags, cases, nameContains, sources }` narrows the run.
  All given kinds must match. Any listed value of one kind matches.
  - Verify pulls in dependencies and marks them.
  - An unknown or empty selection raises.
  - Anything short of every producer yields the verdict `selected`, never `release`.
  - `outcome.scope` states what ran: `complete`, a `label`, the requested filters, `selected`, `notSelected`, `skippedByTier` (a declared tier other than the selected tier, with the reason on each record) and `deselected` cases. `Gate.format` prints them.
  - `tiers` and `cases` reach every `tests` worker as `--tier=` and `--case=`. They reach a command as the placeholders `{tier}` and `{cases}`.
  - `nameContains` and `sources` reach every `tests` worker as `--name=` and `--source=`. A command does not receive them.
    Without `ids`, tiers or tags, they select the `tests` producers. A filter that matches no case in any selected producer fails the run.
  - A worker that `Lute.worker` starts runs a case tagged `tier:<name>` only in that tier. It runs untagged cases in every tier.
    It records each other case as `skipped` with a `deselected:` reason (`Selection.account`).
    A deselected case is neither a pass nor a failure. Verify never recounts it, and it keeps the run `selected`.
  - Named `cases` that no selected producer reported fail the run.
    `cases` alone select the producers whose `cases` census declares them.
- **Entry points.**
  - `Gate.rerun(outcome)` returns the selection of the producers that did not pass. It narrows to their failing cases when every one of them reported such cases.
  - `Gate.explain(outcome, id)` says why a producer or case was selected, pulled in, not selected (with the reason), deferred, blocked, failed or reused.
  - `Gate.list(gate)` lists the producers.
  - `Lute.gate.run` keeps `outcome.json` in the run directory and `latest.json` in the base directory.
    `last(gate)` returns it only for the same gate digest.
  - The `--file` flag narrows the census of a `tests` producer to the case IDs that start with `<spec file>::` for the kept files. It drops the census when an ID names no declared file.
    `--name`, `--case` and `--source` keep the whole census, because the worker accounts for each deselected case.
  - `Lute.gate.cli(draft, args, options?)` parses the flags, runs the entry points and returns the exit code. See [the gate command line](running.md#gate-command-line).
  - `tools/gate.luau` exposes these entry points as `--tier`, `--case`, `--name`, `--rerun`, `--explain` and `--list`.
- **Acceptance.** `outcome.acceptance.verdict` is `release`, `deferred`, `selected` or `failed`. Only `release` is `releasable`.
  - A missing host capability is `unsupported` and fails.
  - `policy.deferrals[id] = reason` makes an unsupported producer, or an exit code classed `deferred`, `deferred` instead. An unnamed one fails.
  - A deferral is explicit. It is never a release.
- **Reuse.** `options.reuse[id] = { report, reference, validatedBy }` satisfies a producer without running it. It works only for IDs in `policy.reuse`.
  Verify decodes and accounts the report like any other report. It marks the result `reused` and adds a limitation.
  The caller validates that the report matches the current artifact. Verify cannot.
- **Build binding.** `options.build` is an `EvidenceBuild`, the one identity of source, tree and cleanliness. See [evidence provenance](api/evidence.md#evidence-provenance).
  Verify records it in the report environment and in the outcome.
  When you set it, a reused report must carry the same build digest, or the producer fails.
- **Outcome.** `{ runId, digest, build?, scope, execution, producers, acceptance }`.
  Every declared producer has a record: status, exit code, bounded log tails, case IDs, reuse and deferral.
  `execution.report` is the report. `Gate.format` renders it.
  Verify writes the full logs under `<directory>/<runId>/`.

Limits:

- A benchmark runs in the process of the gate. It stops only cooperatively between samples.
- The gate digest binds the definition. It does not bind benchmark closures.
- Output is not streamed. Use `observe` for progress.

## Native Studio execution

`Lute.studio.run({place, code, runner?, worker, context?, deadlineSeconds?, directory?, studioExecutable?, mcpExecutable?, players?, finalCapture?, identity?})` runs code in a disposable Studio.

For a local place that needs native storage, `identity = {placeId, universeId}` sets both IDs in the owned Edit model before Play or multiplayer starts. Both IDs must be positive safe integers. The launcher checks their readback and closes the owned session if setup fails. It refuses this option with `attach`. `Lute.platform.run` exposes the same option as `studioIdentity` for its Studio host only. The caller owns permission to use that universe and must isolate test data. This option does not publish, change API access or give credentials. Roblox owns the PluginSecurity `DataModel:SetPlaceId` and `SetUniverseId` calls.

`device = "hd_1080"` sets the Studio device simulator to that device in the owned Edit model before Play or multiplayer starts, and checks the readback. Studio keeps the last device across launches, so a run that measures layout, input or timing names its device. `Lute.platform.run` exposes the same option as `studioDevice` for its Studio host only. The launcher refuses it with `attach`.

1. It copies a binary or XML Roblox place into an isolated run directory. The copy keeps the format and all file bytes.
2. It starts a disposable Studio and selects its unique document through the official Studio MCP.
3. It starts play and executes `code` in `Server` (default) or `Client`.

Use the provided `tools/studio-worker.luau` as `worker`. macOS is the reference platform. The launcher also runs on Windows. See [platform support](running.md#platform-support). The outer run limit uses the bounded process tree of the platform. `run` never attaches unless you give it `attach`. See [attached Studio](#attached-studio). Studio must already be installed, authenticated and configured for its MCP tools.

The engine code receives `runId`. Run ordinary cases or a source-bound session, and return `HttpService:JSONEncode(Roblox.reportChannel.envelope(runId, report))`. The launcher validates the identity and the ordinary report schema. A missing, invalid or wrong-run report faults. The result uses the `BatchOutcome` states: returned, faulted or timed_out. A returned report can contain failed cases.

Since Studio 0.745.449, MCP `execute_luau` code lacks the `Network` capability. Roblox's [script capabilities](https://create.roblox.com/docs/scripting/capabilities) restrict script movement and module requires across capability boundaries. Dynamically installed log collectors set an explicit capability set and `Sandboxed = true` before parenting. They need logging, remote events, players, instance creation and client/server execution; they need no network capability.

When `Lute.platform.run` builds the place, it writes the engine code into the place as the `VerifyRequest` module under the module root. It also writes a `VerifyRunner` Script into `ServerScriptService` and a `VerifyRunner` LocalScript into `StarterPlayerScripts`, next to the engine log collectors. The worker sets a run-bound `VerifyRequest` StringValue under `ReplicatedStorage` in the Edit model before Play or multiplayer starts. The runner on the server and the runner on each client wait up to 10 seconds for the value and raise an error if it never arrives. In a `players` run the server runner also creates a `VerifyDelivery` RemoteEvent under `ReplicatedStorage`. A client that finds no request fires `request_missing` and its reason through it before raising. The server runner ends the run with the first report as `client delivery failed: <reason>: <detail> (<player>)`, so the Edit side learns the cause before the run deadline. The value names the run ID, context, progress token and result Folder. The runner of the matching context creates the result Folder, calls the module and publishes the report through the same states and segments as below. MCP then only waits for that Folder, polls it and reads progress history. For `players`, the server runner ends the test with its report. Native backend conformance uses mounted runners because sandboxed modules also restrict environment introspection such as `getfenv`. A supplied `place`, `Lute.studio.run` without `runner = true`, and attached runs execute through Assistant. Requiring an unrestricted mounted module from that context fails. Conformance probes that need Assistant's Studio APIs explicitly narrow their own mounted verification modules to the current capabilities minus `Unassigned`, preserving already sandboxed modules. This preparation grants no plugin or network permission and does not modify consumer modules in ordinary driver runs.

Single-client Studio code receives `studioInput()`, an input adapter with `SendKey`, `PressKey`, `SendTextInput`, `SendMousePosition`, `SendMouseButton` and `close`. The mounted request module receives the factory as its third argument, after `runId` and `progressToken`. It sends keyboard actions through [Studio MCP `user_keyboard_input`](https://create.roblox.com/docs/studio/mcp), and pointer actions through `user_mouse_input`. `PressKey(code, seconds)` batches down, wait and up in one tool request; the duration must be between zero and ten seconds. Use it for timed taps so transport latency cannot trigger navigation repeat. Pointer positions use screen coordinates; the adapter subtracts the GUI inset for MCP's viewport coordinates. A keyboard sender resumes when its engine event arrives, so MCP acknowledgement latency does not extend the caller's held-key measurement. Register `close` with case cleanup to release held inputs. Repeated key events, mouse repeat counts and middle buttons are not exposed by those tools and raise errors. Native touch probes still use `CreateVirtualInput` to retain touch IDs and repeat counts. Its [CoreGUI restrictions](https://create.roblox.com/docs/reference/engine/classes/VirtualInput) still apply.

For gamepad input, enable [Controller Emulator](https://create.roblox.com/docs/studio/controller-emulator) and send its configured keyboard mappings through `SendKey`. Those inputs produce real gamepad events, including D-pad navigation. Close Controller Emulator for keyboard cases; choosing a desktop device alone does not disconnect the emulated controller. The native UI producer starts with `hd_1080` and requires that keyboard setup.

Input requests and acknowledgements use the run's replicated result folder and MCP stdio. They make no Assistant HTTP requests to localhost. Every input tool call passes through the attached session's authorization hook and targets its selected Studio. A failed or unanswered input or acknowledgement faults the run without replaying the input. Assistant execution and [plugin capabilities](https://create.roblox.com/docs/reference/engine/enums/SecurityCapability) are distinct; an API working in a plugin does not establish that Assistant may call it. Use a mounted runner or a caller-owned plugin for operations that need another execution context.

`Lute.studio.host({place, worker, codeForBatch, capabilities, ...})` implements the standard `Core.Host` for `Core.execute`. `codeForBatch(batch)` loads and registers the ordinary cases of that batch in the engine. The consumer owns its mounted test modules and operation bindings. No other case format exists.

Every Studio run is detached. Verify wraps the code, starts it in the engine and returns at once. The engine keeps the result in memory and holds the encoded report there. Verify polls the engine until the code finishes or `deadlineSeconds` ends. No single request runs long, so the request time limit of the Studio MCP server never ends a run. Only `deadlineSeconds` bounds the run.

Each run owns its MCP connection. After MCP process loss, a call has at most three attempts within its original deadline. Waits are 0.25 and 0.5 seconds. Each replacement has a new handshake and separate `reconnect-N` diagnostics. Verify can repeat definitely unsent calls. It never automatically repeats an ordinary mutation that might have been sent. Detached start, receipt polling, segment reads and receipt release can repeat. Start checks the run-bound receipt before spawning. Reconnection therefore does not repeat the case. A missing receipt faults with `session_lost`. Recovery does not select another Studio ID or restart Play.

Concurrent native runs and recovery on a shared host need live validation. `tests/programs/studio-parallel-entry.luau` contains a held case that checks its run token and rejects a repeated body. Run separate instances through the Studio host. Inspect reports, owned-process cleanup and reconnection diagnostics. Process and simulated-transport tests do not prove native concurrency. Never terminate another run's MCP or Studio to test recovery.

The engine returns the encoded report in segments of at most 24000 bytes. Each segment carries its index, its count, its own digest, and the length and digest of the whole report. Verify fetches one segment for each call, rebuilds the report and checks each digest and the total length. A report of any size arrives, and a small report is one segment. A missing, repeated, mismatched or corrupted segment fails the run with a `transport:` detail that names the segment. No partial report is accepted. Every result that carries engine data from `execute_luau` takes this path, for launched and attached runs and for runs with `players`.

The poll finds one of these states:

| State | Result |
| --- | --- |
| Running | Verify waits and polls again. |
| Done | Verify fetches the segments. |
| Raised | The run faults with the engine error. |
| Gone | The play session ended or Studio closed. The run faults with `session_lost`. |
| No answer until `deadlineSeconds` | The run is `timed_out`. |

Each poll also reads Logger history for progress when the run has a `progressFile`. An attached run does the same. See [attached Studio](#attached-studio). The code must still be valid code for the engine, and it can yield. The engine keeps each result in one `VerifyRun<digest>_` Folder under `ReplicatedStorage`. Payload segments and errors use StringValue children; bounded state and digest metadata use attributes. Publication failures use the same raised outcome as execution failures. Verify destroys the owned Folder after a fetch.

The default run limit is 90 seconds. A launched run owns each Studio process that it starts. The worker records existing processes before launch. On exit, it calls `StudioTestService:EndTest` for multiplayer. It then sends TERM and KILL to processes identified by the launch PID or unique place marker, including descendants. On Windows it uses `taskkill`, then `taskkill /F`. Generic multiplayer flags do not prove ownership. Verify does not signal existing Studios or unrelated concurrent launches. It cannot safely claim a detached process after both ancestry and marker disappear. Processes that remain after both signals appear as report limitations. An external watchdog kills the owned process tree of the worker, including Studio and the MCP process, on a timeout. Normal success and failure also terminate those owned processes. Case budgets stay cooperative inside the engine. The outer run limit holds even when engine code never yields. Temporary run directories keep the input, the engine and MCP diagnostics and one report for diagnosis. They are disposable.

`lute run tools/native-conformance.luau` builds the reference fixture from the current source. It tests these behaviors:

- Observation parity between the simulator and the server.
- Detection of a native mutation defect.
- The actual jump and landing of a client.
- Termination of a wedged engine.

`lute run tools/gate.luau --native` includes this check. A missing or unavailable engine fails the native command. The default portable gate does not run it and cannot establish native parity. Use the native gate when you change engine behavior or the launcher.

Use `basePlace` to run in your own XML place. Verify copies it, mounts the modules and entry scripts, and leaves the rest untouched. See [mounting](running.md#mounting-and-custom-hosts). Studio runs report progress through the VerifyProgress Logger. Each context holds a run token and the ordinary step event. The worker reads structured GetLogHistory contexts through execute_luau while the run executes and appends each new validated event to `progressFile`. Native conformance checks path-shaped step names on both startup-crash fixtures. Progress is never evidence. See [watch a run](running.md#watch-a-run).

Set `players = 1..8` to run a server with that many actual Studio clients through `StudioTestService:ExecuteMultiplayerTestAsync`. The code runs on the server and ends the test with its report. See the [multiplayer example](../examples/multiplayer.luau). The native gate runs it.

For single-client runs, `finalCapture = true` saves the final active Studio viewport through the supported MCP capture tool before Studio closes. The last case keeps the image path and media type. This artifact shows the final state. It is not an earlier checkpoint and not a visual judgment. Verify does not substitute captures between actors silently. Multiplayer client capture callbacks need their own durable sink, because temporary `CaptureService` image references expire with the client. `finalCapture` does not exist for `players`. A final capture for each actor needs a client callback that saves image bytes to a path that the host can read. It also needs one capture request per client and one report `Artifact` per actor. The screen capture tool saves only the viewport of the active Studio window, so it cannot see the other clients.

## Attached Studio

`Lute.studio.attach(options)` uses a Studio that the developer already has open, through the official Studio MCP. It returns `session, refusal`. `options` is `{ authorize, studioId?, match?, transport?, mcpExecutable?, directory?, mode?, callSeconds?, runSeconds?, cleanupSeconds?, now? }`.

Discovery lists the open Studios (`list_roblox_studios`). It selects the Studio with `studioId`, or the Studio for which `match({ id, name, file })` is true, or both. `name` is the place file name when Studio reports one in `file`, and the name that Studio reports when it does not. Some Studio builds put the DataModel name in `name` and the place file name in `file`. A missing selector, no match (`absent`) or several matches (`ambiguous`) is a refusal that names the candidates. Verify never picks implicitly.

`authorize(request)` is required. It returns `{ ok, reason?}`. It receives each request before any bytes leave: `{ tool, argumentsJson, fields, studioId, bytes, digest }`. `bytes` is `{"name":...,"arguments":...}` exactly as Verify sends it. `digest` is its SHA-256 hex. A refusal, a raise or a request that targets another Studio sends nothing. Verify defines no policy. The caller owns the grants, which place is open and whether the run can change it.

A session offers these members. `report` runs detached and fetches in segments. See [native Studio execution](#native-studio-execution). Each of its start, poll, fetch and clear requests passes through `authorize` as a separate `execute_luau` request.

- `call(tool, argumentsJson)`.
- `execute(datamodel, code)` for `Edit`, `Server` or `Client`.
- `play(start)`.
- `capture({ argumentsJson?, directory?, stem? })` targets `Edit` in edit mode and `Client` during play. An unanswered play transition leaves the mode unknown, so Verify declines a default capture until the mode is confirmed. Explicit `argumentsJson` supplies the entire request unchanged.
- `video(start, save?)` starts or stops a `video_capture` recording of the `Client` view. When it stops with `save = { directory, stem }`, Verify copies the returned `.mp4` to `<directory>/<stem>.mp4` and sets `response.video` to `{ reference, mediaType, recordingId?, status, warnings }`. `status` is `completed` or `partial`. A stop without a readable `.mp4` is not `ok`.
- `console()` for one `get_console_output` read, a request that `authorize` sees.
- `report(datamodel, code, runId, onPoll?)` for the ordinary run-bound report channel. `onPoll` runs on each poll.
- `close()`.

Each response has `ok`, `delivery`, `refused`, `expired`, `detail`, `result` and `text`. `delivery` has three values:

- `unsent`: nothing left. A retry is safe.
- `possibly_sent`: the call can have taken effect. No answer arrived, the connection was lost or a deadline passed.
- `answered`.

Verify never retries a call that may have been sent. A caller must not repeat a possibly sent mutation blindly. Before each write, the default transport checks that the MCP child is alive. The write ends when it is complete, when the child exits or at the call deadline. A write that was cut off might have been sent, and the next call starts a new child. If the child exited before the write, the call was not sent. The transport reopens the session once and retries it. If that fails, or the child exits during a call or its write, the response has `sessionLost = true` and a detail that starts with `session_lost`. It is not an expired deadline.

`callSeconds` (default 60) bounds each call. `runSeconds` (default 300) bounds the whole session. At a call deadline, Verify abandons the call and discards the MCP connection. The response is `possibly_sent`. The next call opens a new connection, so a Studio that stops responding for longer than `callSeconds` does not end a run that is still in progress. A custom transport without `reset` is closed instead. The session refuses later calls in an expired run as unsent.

`close()` has its own `cleanupSeconds` (default 30). If the play mode changed or became unknown, `close()` sends a play toggle. This returns Studio to the declared previous `mode`. The default `mode` is `edit`. It is `play` if the Studio was already playing. `close()` then closes the transport and returns `{ acknowledged, restored, mode, detail?}`. It never closes or kills Studio and sends only that toggle. It reports an unacknowledged cleanup, for example when the consumer refused the stop. It does not hide it. Verify cannot query the mode of the Studio, so it trusts the declared `mode`.

`transport` replaces the MCP process with `{ call(tool, argumentsJson, deadline) -> exchange, close() }`. An exchange is `answered`, `unsent` or `unanswered`. `close` must abort an in-flight call. A later `call` must work again. Tests use a simulated transport. `now` replaces the clock of every session deadline, including the `deadline` that the transport receives. It needs a `transport`, because the default one measures time with `os.clock`. The default starts Studio MCP and replaces it after process loss under the [native execution retry rules](#native-studio-execution). A call deadline does not repeat a mutation that might have been sent.

`Lute.studio.run`, `Lute.studio.host` and `Lute.platform.run({ host = "studio", attach = ... })` accept `attach`. They run the same engine code and report path as a launched run:

1. Play starts.
2. The code runs in `context`.
3. Verify validates the report against the run ID.
4. An optional final capture is saved.
5. Cleanup runs.

Faults, timeouts and unacknowledged cleanup are never a pass. The open place must already contain what the code requires, such as the mounted entry. Verify builds, copies and installs nothing. From Edit, set `players` to 1 through 8 to run server code with local clients. The temporary server script is removed when the test returns. Multiplayer returns the server report and requires final capture and progress polling to be disabled. An attached run executes its code through MCP. On Studio 0.745.449 and later, that code cannot require modules under `ReplicatedStorage`, so an attached run of mounted cases fails there. Use a launched run.

An attached run accepts `progressFile`, and `onProgress` through `Lute.platform.run`. Verify then injects `local progressToken` into the engine code exactly as a launched run does. It reads Logger history during the detached run's poll loop and once more when the run ends, and appends each new event to `progressFile` in order. Invalid contexts, sequence gaps and failed reads are counted in `<progressFile>.diagnostics` and added to the limitations of the first case, as for a launched run. A progress history read never fails the run. A run with no `progressFile` and no `onProgress` reads no progress history and injects no token. Each progress read is an execute_luau request in the run context; authorize receives its source in fields.code before it is sent. session.console() remains available for explicit console reads. Refusing a progress history read leaves the run verdict unchanged and records the refusal in progress diagnostics. A host other than the simulator or Studio refuses `progressFile`, as before. They share the Studio of the developer with no isolation, so the work can see and change the state of the open place. Use a launched run for isolation.

## Scenario frame budgets

An unfocused Studio runtime can throttle to about 15 fps. Its roughly 67 ms wall-clock interval includes time spent waiting between frames. Gate the frame budget on measured render work per frame. Report the wall-clock frame interval separately so readers can see the cadence. If render timing is unavailable, report the budget as unmeasured.

## Checkpoint captures

`Lute.studio.checkpoints(session, options)` drives a scenario that pauses at named checkpoints and saves one Studio capture at each pause. It takes any session with `execute`, `play`, `capture` and `console`, such as an attached or launched session. Use it when a run must show the player view at several moments, not only at the end. `finalCapture` covers only the final view.

`options` is `{ directory, poll, release, arm?, result?, reset?, context?, expected?, deadlineSeconds?, pollSeconds?, pageBytes?, clips?, observers?, viewport?, now?, wait?}`. The scenario owns the pause. Verify defines no checkpoint names and no game protocol.

1. `arm` runs in `Edit`, then Play starts. A failed arm never starts Play.
2. `poll` runs in `context` (default `Client`) every `pollSeconds` (default 0.5) until `deadlineSeconds` (default 600). It returns JSON `{ checkpoint?, held?, done?, holds?, failure?, refused? }`. `holds` lists every checkpoint held so far, oldest first. A `failure` faults the run with that text. A non-empty `refused` ends the run at once with status `refused` and that reason, so a scenario that can never start does not wait for the deadline. A failed or unreadable poll counts as not ready, because the client can appear after Play starts; a timeout names the last such problem. A lost session faults the run.
3. When the poll reports `held = true` for a checkpoint not yet seen, Verify saves a capture as `<directory>/<index>-<checkpoint>.png` and then runs `release(checkpoint)`. A failed capture is recorded on that checkpoint. A failed release faults the run, because the scenario stays paused. A release that answers `late|<checkpoint>` sets `late = true` on that checkpoint: its hold had ended, so the frame may show a scene that moved on. A checkpoint that the poll names, but that Verify never captured, gets an entry without an image. It is `late` when its hold had ended, even if it began and ended between two polls.
4. When the poll reports `done = true`, `result(offset, size)` reads the result text in pages of `pageBytes` (default 60000) until a page is shorter than `size`.
5. Verify reads the console once, stops Play and runs `reset` in `Edit`. These steps also run after a fault, a refusal or a timeout.

The outcome is `{ status, detail?, checkpoints, missing, result?, console?, stopped, reset, clips, observations, warnings }`. `status` is `done`, `faulted`, `refused` or `timed_out`. Each checkpoint is `{ name, at, image?, detail?, late? }`. `missing` lists the names in `expected` that Verify never saw held. A failed stop or reset turns `done` into `faulted`. `done` means only that the scenario finished. The caller judges `result` and the captures.

### Checkpoint viewport

Set `viewport = { name, device, width, height, requestWidth?, requestHeight?, orientation?, scalingMode?, deviceResolution?, create?, callSeconds?, settleSeconds?, hint? }` to configure the device simulator before arming. Supply the simulator device id and the desired camera size in pixels. The requested resolution defaults to that size, and to height before width in Portrait, because Studio takes the long side first there. Override it to account for insets; Verify sends an override unchanged. Use enum member names such as `Portrait` and `ActualResolution`. For a custom device, supply `create = { Name, Width, Height, PixelDensity, ResolutionScale? }` with Name equal to device. Verify uses the returned id on creation. Allow six seconds per call and ten seconds for the camera to settle by default. A mismatch includes the observed size and optional hint.

Set `deviceResolution = true` to keep the size that the device reports. Verify then sends no resolution request and only waits for `width` and `height`. It refuses a requested size or a custom device with this option. `Lute.scenario.viewport.profile(name)` builds a viewport from a [named device profile](api/roblox-fakes.md#robloxdeviceprofiles), so a scenario and a simulated test can share one device name. It uses this option for the phone and tablet profiles.

Only use this option when the host authorizes device changes. Verify checks the active device and camera size in Edit. A failed readback prevents arming and Play. Once Play stops, Verify attempts the scenario reset and then stops simulation, even if the scenario reset failed. A failed stop prevents both Edit operations. The reset flag includes simulator cleanup. Studio keeps the scaling mode of its simulator between simulations. If the viewport sets `scalingMode`, Verify reads the earlier mode first and puts it back before it stops simulation, also after a failed run. A mode that cannot be read prevents arming. Cleanup leaves a default viewport and does not reinstate an earlier simulation or delete custom devices.

A capture has the size of the camera in the mode `ActualResolution`, up to the limit of the Studio capture tool: a still of `tablet_portrait` is 750 by 1080. The other modes shrink the device to the Studio window, so the size of a capture then depends on that window. With no viewport, Verify leaves the simulator alone. For a receipt with sealed files use [recorded scenarios](scenarios.md#record-a-run).

### Checkpoint clips

Set `clips` to record short videos around checkpoints with the session's `video` member. Motion, timing and contact then appear in every run without a manual recording. Without `clips`, Verify records nothing. Each request is `{ from, to?, name?, leadSeconds?, tailSeconds?}`.

1. When `from` pauses, Verify saves its frame, starts a recording and keeps `from` held for `leadSeconds` (default 1).
2. Verify releases the checkpoint. The scenario continues while the recording runs.
3. Verify stops the recording `tailSeconds` (default 2) after it releases `to`. `to` defaults to `from`. Polls between the release and the stop wait no longer than the remaining tail.
4. Verify copies the clip to `<directory>/clips/<name>.mp4`. `name` defaults to `from`, or `<from>-<to>` for a pair.

One recording runs at a time. A clip whose start pauses during another recording is skipped. Two clips cannot share a `from` or a `name`. Invalid requests fault the run before `arm` and Play. If the scenario finishes during a tail, Verify waits out the tail, within the deadline. Verify stops a recording that is still running before it reads the console and stops Play. That clip is `partial`.

Each entry of `clips` in the outcome is `{ name, from, to, leadSeconds, tailSeconds, status, path?, recordingId?, startedAt?, stoppedAt?, seconds?, warnings, detail?}`. `status` is `completed`, `partial`, `failed` or `skipped`. `seconds` is the time on the host clock from the answered start to the answered stop. `warnings` holds the capture warnings that Studio returned. A clip failure never changes the run `status`. It adds a line, prefixed with `clip <name>:`, to the outcome `warnings`. Failures include a start or stop that fails, a missing `.mp4`, a `partial` capture, a session without `video` and a checkpoint that never pauses. A start that may have been sent gets one stop request without a saved clip, unless the session was lost. Verify never repeats a start or stop. `partial` from Studio means only that the capture ended early, for example at its duration limit. It does not mean that play ended. `now` and `wait` replace the clock and the sleep in tests. They default to `os.clock` and `task.wait`.

### Checkpoint observers

Set `observers` to run your own Luau in the running place next to the scenario, for example a monitor, or a fact that only the server knows. Each observer is `{ name, read, context?, install?, at? }`. Names must differ by more than case, because each one names a file.

Hold a checkpoint before anything happens that a monitor must see. A monitor sees nothing before its install, and Verify installs observers when its first poll answers.

1. After the first readable poll, Verify waits until the data model of every observer answers, then runs each `install` once in `context`. `context` is `Client` or `Server` and defaults to the polling context. The first checkpoint stays held until then. An install that needs something that does not exist yet, such as a character, returns `not_ready` or `not_ready|<reason>` before it changes anything. Verify then asks it again at each poll until the drive deadline. An install fails when the first hold has already ended or the scenario has finished. Raise the timeout of that hold when a data model starts slowly.
2. When the checkpoint `at` pauses, Verify saves its frame, runs `read` and then releases it.
3. An observer without `at` is read after the result and before Play stops. This also happens after a refusal, a timeout or a fault, unless the session was lost.

`read` is Luau text whose returned value is the observation. A read that returns nothing fails, so return a word or `[]` when there is nothing to report. For a value of `pageBytes` (default 60000) or more, supply a function of `offset` and `size` that returns the text for one page, as for `result`. The plain text form fails at that size, because the reply may be cut off. Paging stops at the drive deadline. After the scenario has finished, it has at least 30 seconds.

An observer keeps its state in the place, for example in an attribute, because `install` and `read` are separate commands. To read one monitor twice, install it in one observer and read it in two. An attribute that the server writes replicates to the client and can overwrite the value of a client monitor. Give the two sides different attribute names.

Each entry of `observations` is `{ name, context, at?, status, installedAt?, readAt?, text?, detail? }`, in the declared order. `status` is `read`, `failed` when `install` or `read` did not succeed, or `skipped` when it was never read. One failed observer does not stop the others. Verify never repeats an install, because half of it may have run. A failed or skipped observer does not change the run `status`. It adds a line, prefixed with `observer <name>:`, to `warnings`, and it fails a [recorded scenario](scenarios.md#record-a-run). An invalid observer, such as a repeated name, faults the run before Play.

## Launched Studio session

`Lute.studio.launch(options)` starts a disposable Studio on a copy of a binary or XML Roblox place and returns a session that you drive, `launched, problem`. Use it when one run needs several engine calls. Examples include several play sessions, server and client calls, or captures at several checkpoints. `Lute.studio.run` stays the choice for one report from one call.

`options` is `{ place, device?, directory?, studioExecutable?, mcpExecutable?, launchSeconds?, callSeconds?, runSeconds?, cleanupSeconds?, authorize?}`.

1. It copies the place to `Verify-<pid>-<run>.rbxl` or `Verify-<pid>-<run>.rbxlx` in a new run directory. The file header selects the extension. The default parent is `verify-studio-launch` in the system temporary directory.
2. Verify lists open Studios through MCP. It starts Studio on the copy. It waits up to `launchSeconds` for a new Studio with that file name. The default is 180 seconds.
3. It attaches to that Studio, exactly as [attached Studio](#attached-studio) does, in `edit` mode. `authorize` defaults to a hook that accepts every request, because the Studio and the place copy belong to the run.
4. With `device`, it sets the Studio device simulator in Edit and checks the readback, as `Lute.studio.run` does. A device that does not read back stops the launch, and the launcher stops its owned processes.

`launched` is `{ session, directory, place, name, pid, close }`. `session` is the attached session with `execute`, `play`, `capture`, `console`, `report` and `call`. `close()` closes the session and returns Studio to Edit. It then stops Studio processes owned by this launch. It returns `{ session, terminated, survivors }`. Repeated calls return the same result. A Studio that was open before the launch is never selected and never stopped.

If Studio fails to start, appears late or appears twice, `launched` is nil. `problem` names the cause. The launcher stops its owned processes. `transport`, `start` and `processes` replace the MCP transport, the process start and the process listing in tests. A reference run on Windows 11 used Studio MCP. Studio appeared after about 7 seconds. Play, client calls, capture and cleanup passed.

## Studio processes

`Lute.studio.processes(list?)` returns `{ status = "ok", studios }` or `{ status = "error", reason }`. It lists the running Studio executables, sorted by `pid`. A process whose first argument merely mentions Studio is not listed. `list` replaces the process listing in tests: `() -> (procs, reason?)`, where each proc is `{ pid, ppid, command }` and a `reason` marks the listing as failed.

Each Studio is `{ pid, ppid, command, executable, arguments, flags, place }`. `arguments` follow the executable. A double-quoted argument keeps its spaces, and backslashes read as slashes. `flags[name]` is the argument after the first `-name` or `--name`. `place` is the decoded path of a `localPlaceFile:` launch URI argument, or nil.

## Open Cloud execution

`Lute.openCloud.connect({ universeId, placeId, versionId, request, authorize, requestSeconds?, pollSeconds?, pollIntervalSeconds?, logPages?, logBytes?, now?, sleep? })` connects the host. It runs the entry as a Luau execution task on the exact published place version. It needs no local Studio and no Player.

Open Cloud is a first-class host beside the simulator, Studio and Player. `Lute.platform.run({ host = "open-cloud", cloud = ... })` and `tools/run.luau --host open-cloud` use the same entry, case IDs, selection, lifecycle and `Core.Report`. `Lute.openCloud.host({ connection, codeForBatch, runId?, capabilities?, onOutcome? })` is the `Core.Host` for `Core.execute`.

Verify holds no credentials and reads no environment and no files for this host. The caller provides `request(call, deadline) -> exchange` and `authorize(call) -> { ok, reason?}`.

- `call` is `{ purpose = "submit" | "poll" | "logs" | "input" | "upload" | "download", method, url, body?, digest, universeId, placeId, versionId, taskPath?}`.
- The request function adds authentication and performs the HTTP call.
- An exchange is `answered` (`httpStatus`, `body`), `unsent` or `unanswered`.
- `authorize` sees every call before Verify sends it.
- `deadline` is an absolute time on the host clock. Verify also abandons a call that exceeds `requestSeconds` (default 30).
- The caller stops caller code that outlives an abandoned call.

`session.run({ code, runId, requires? })` submits once and polls until a terminal state or until `pollSeconds` (default 330) pass. The code receives `runId`, runs the case lifecycle in the task and returns `HttpService:JSONEncode(Roblox.reportChannel.envelope(runId, report))`. The outcome is `{ status, passed, delivery, state?, handle?, report?, detail?, logs, diagnostics, timing, runId }`.

- `passed` is true only for a `COMPLETE` task whose single run-bound report has every case passed.
  `COMPLETE` alone is not a pass. Assertion failures return `status = "returned"` with failed cases.
  `FAILED`, `CANCELLED` and a missing, invalid, duplicated or other-run report fault.
- `delivery` is `unsent`, `possibly_sent` or `answered`, as in [attached Studio](#attached-studio).
  - These are `unsent`: 401, 403, 429 and other client errors, an unsent exchange and a refusing `authorize`.
  - These are `possibly_sent`: a 5xx, a 408, an unanswered or invalid 2xx reply and a submit deadline.
  - A session never retries a submit. The plan host refuses to submit a batch again when the earlier submit is unknown.
- A local poll deadline gives `timed_out` and cancels nothing. The task can still run or complete.
  The outcome keeps `handle = { path, runId, universeId, placeId, versionId }`.
  `session.reconcile(handle)` polls that task again without a new submit.
  The host does this automatically when you run a batch again that it timed out.
- The task path must match the requested universe, place and version exactly. Another path is a fault.
- After a terminal state, Verify fetches the task logs, bounded by `logPages` and `logBytes`, into `logs`.
  Fetch problems and transient poll failures appear in `diagnostics`.
  `timing` carries the measured `submitSeconds`, `pollSeconds`, `totalSeconds` and `polls`. The output of `tools/run.luau` prints them.

Granular operations sit beside `run`:

- `session.submit(input)` creates the task. It returns `{ status, delivery, handle?, state?, task?, detail?}`. The task path is available before any poll.
- `session.poll(handle)` polls until a terminal state or the deadline. It fetches no logs.
- `session.logs(handle)` fetches the logs separately as `{ ok, text, delivery, diagnostics }`.
- `reconcile` polls and fetches the logs.

All of them use the same authorize hook, deadlines, delivery states and handle ownership checks.

`input.binding = "caller"` submits `code` unchanged, with no run ID prefix. The caller binds the task to its evidence, for example by the digest of the bytes that it sent. Outcomes then report `binding = "caller"`, never carry a report and are never `passed`. A `COMPLETE` task is `returned`. A failed or cancelled task is `faulted`. Every outcome exposes `results` (the raw task output results) and `task` (the raw decoded terminal task JSON). The default is `binding = "run"`.

The host declares `open-cloud-server`. It has no physics simulation, no auto-started place scripts, no joined clients and no input, replication, rendering, audio, capture or judgment. Verify rejects a unit before sending when its requirements include unsupported native capabilities. These are `native-physics`, `native-multiplayer`, `native-input`, `native-replication`, `native-rendering` and `native-audio`. The same restriction applies to `place-scripts`, `joined-clients`, `capture`, `judgment` and `action:input.*`. Declaring one of them in `capabilities` raises. The caller declares the operation capabilities of a server instance host.

A passing run proves that the named published version executed that code in a Roblox server task and reported these results under this run ID. It does not prove any of these:

- Client, input, replication, rendering, audio or physics behavior.
- Player-visible quality.
- That the place version is the version that you intend to release.
- Authenticity. The run ID is correlation.

The ordinary plan host expects a place that contains the framework and entry.

Direct sessions leave scheduling to the caller. The service allows five minutes per task and ten incomplete tasks per place. Verify does not cancel tasks.

### Bundle host

Use a single-root RBXM to test unpublished modules. Create one host per API key owner and reuse it across runs. The connection takes the same fields as `connect` except that the second argument supplies exact place and version strings.

```luau
local run = Lute.openCloud.bundleHost({
    universeId = universeId, request = transport, authorize = authorize,
}, { { placeId = placeId, versionId = "1" } })
local results = run {
    bundle = modelBytes, entry = "Checks",
    batches = {
        { runId = "candidate-a", payload = { suite = "a" } },
        { runId = "candidate-b", payload = { suite = "b" } },
    },
}
for _, batch in results do
    print(batch.outcome.runId, batch.outcome.passed, #batch.attempts)
end
```

Each task deserializes a fresh copy under ServerScriptService. Name the root ModuleScript or a direct child ModuleScript as the entry. It exports a function `(payload, runId, root) -> Core.Report`. Payloads must be JSON values. The host returns one result per input in order, with the final `outcome` and all task `attempts` including the final one. Each outcome carries timing and a validated report when available. Only terminal failures and failed reports fetch logs. Invalid setup, unsupported batch `requires`, duplicate run IDs and upload failures raise.

The host uploads once per run and rotates places. It reserves ten slots per place, retains unresolved slots, requests a 240-second task timeout and stops new submissions when the input expires. Rolling minute limits are five inputs, five task submissions, 200 polls and 45 log reads. Other processes share the service quotas. Coordinate them externally. HTTP 429 and 503 retry the same request after 1, 2, 4, 8 and 16 seconds, subject to quotas and deadlines. Use side-effect-free entries because a 503 on submit can be ambiguous. Only a terminal `INTERNAL_ERROR` starts a replacement task, up to three attempts total. Failed cases, script errors and local timeouts never trigger replacement.

For direct sessions and `runTask`, pass `binaryInput = Lute.openCloud.uploadInput(options, bytes)`. This resource path works across one universe for 15 minutes, up to 100 MiB. With `enableBinaryOutput = true`, return only `{ BinaryOutput = buffer, ReturnValues = { ... } }`. Verify downloads up to 256 MiB into `outcome.binaryOutput` as a byte string. Signed download URLs expire after 15 minutes. See the [service reference](https://create.roblox.com/docs/cloud/reference/features/luau-execution).

Authorize the API origin for `input`, `submit`, `poll` and `logs`. Allow the trusted storage HTTPS origins for `upload` (PUT) and `download` (GET). The built-in transport skips the headers callback for those two signed requests. A custom transport must also omit credentials there. Keep calls and raw task objects private because they can contain signed URLs.

### Cloud checks

Use [Lute.cloudChecks](api/lute.md#lutecloudchecks) when a gate already knows which server-compatible specs or journeys to run.
Keep discovery, clean-candidate checks, model compilation, place selection, authorization and acceptance in the caller.
A journey selects case IDs from one spec in order and uses a fresh harness. Each whole spec uses its own session with source-prefixed IDs.

First measure parity. Run the local fixture and two independent cloud trials on the same clean revision.
Build a trial with `checks.trial("probe", spec, journey, cases, seconds, bytes)`. Use conservative estimates and pass the trial to `checks.pack`.
Build and dispatch as below twice with different run prefixes. Obtain each observation from `checks.observe(batch, report).probe`.
Call `checks.register(registry, spec, journey, localReport, first, second, commit)` and save `checks.serialize(registry)` for review.
Use nil journey and cases for a whole spec. Run a journey separately during registration even when its whole spec is also eligible.
The digest covers the spec and optional journey file. Track transitive inputs and host changes separately and repeat parity when they affect the comparison.
A run ID correlates results. It cannot authenticate an observation.

For an admitted run, supply the selected gate producers, journey records and a fresh absolute directory.
Here `writeModel` builds a caller-owned tree into the given binary output, and `accept` records a validated per-fixture report including any failed cases.

```luau
local checks = Lute.cloudChecks
local groups = checks.select(checks.read(registryText), producers, journeys)
if #groups == 0 then
    return
end
local plan = checks.plan(groups, commit, { seconds = 90, bytes = 500000, fixtures = 20 })
local path = checks.build(plan.paths, directory, {
    src = verifySource,
    aliases = aliases,
    surfaces = { [harnessPath] = "Test" },
    model = writeModel,
})
local host = Lute.openCloud.bundleHost(connection, places)
local results = checks.dispatch(host, places, fs.readFileToString(path), plan.batches, runId)
for index, result in results do
    local report = assert(result.outcome.report, result.outcome.status)
    local reports = checks.reports(plan.batches[index], report, plan.covered)
    for id, part in reports do
        accept(id, part)
    end
end
```

For early delivery, pass a callback as the last argument to `dispatch`. The bundle host supports the same optional `onBatch(index, result)` field on its input.
Callbacks may finish out of order. A callback error raises after in-flight batches settle and never resubmits a task.
For a worker request, decode the batch with `Lute.decodeBatch`, validate the matching whole-spec result with `checks.deliver` and write `Lute.encode(report)` to the worker output.
Reconcile every selected ID against the original gate plan. Keep unregistered groups and missing selectors local. Preserve faults and ambiguous deliveries for the host decision. Never replace an assertion failure with a second attempt.


### Published task

`Lute.openCloud.runTask(options, { code, runId })` runs caller task code once on the exact published universe, place and version in `options`. It needs no Studio and no Player. Use it to check that a published version boots, with a script and verdict rules that the caller keeps.

- It submits `code` unchanged with `binding = "caller"`, polls and fetches the logs, exactly as `session.run`.
- The outcome is `{ status, delivery, runId, state?, handle?, results, values, detail?, logs, diagnostics, timing }`.
- `results` holds the raw task output results. `values` holds the same results with each JSON string decoded. A string that is not JSON stays a string. A task that did not complete has empty `results` and `values`.
- `status` and `delivery` keep the meanings above. `returned` means only that the task completed. The caller judges `values`.
- After `timed_out`, `Lute.openCloud.reconcileTask(options, handle)` polls the same task again without a new submit.

`Lute.openCloud.transport({ headers, fetch? })` builds the `request` function. `headers(call)` returns the authentication headers for one call. Verify adds `Accept` and, for a body, `Content-Type`, and sends the call through `fetch` (default `@std/net` `request`). Verify does not keep the headers after the call and does not put them or a raised request error into `detail`. A raising `headers` gives an `unsent` exchange with its message. The [example transport](../examples/open-cloud-transport.luau) reads a process key in `headers`.

```luau
local outcome = Lute.openCloud.runTask({
	universeId = universeId,
	placeId = placeId,
	versionId = versionId,
	request = Lute.openCloud.transport { headers = authenticationHeaders },
	authorize = authorize,
	pollSeconds = 330,
}, { code = taskSource, runId = "boot-" .. versionId })
```

## Published Player execution

The consumer supplies and publishes a test place that authorizes the actual joined player, runs the selected entry and emits the run-bound report. Verify does not build published Player fixtures. [Run cases](running.md#published-player) describes launching that prepared place.

`Lute.player.run { placeId, runId, entry?, caseIds?, logPath?, deadlineSeconds?, readReport?, reportIntervalSeconds? }` is the lower-level call. It opens the documented Roblox deep link with the signed-in account.

- The macOS reference backend requires Roblox.app and no running Player. Roblox keeps an idle tray Player (`-launchToTray`) that takes deep links itself; when no new process appears within five seconds, the launcher adopts that one idle Player, and closes it afterwards.
- On Windows the reference backend is unsupported. See [platform support](running.md#platform-support).
- It reads every Player log the owned process opened since the launch, validates the ordinary framed report and the run identity, and stops that owned process.
- `logPath` saves the collected raw log before cleanup.
- `readReport` replaces the log with a report channel that the caller supplies. See [report channel](#player-report-channel).
- The default deadline is 90 seconds.
- A missing, stale, invalid or incomplete report, an exit and a cleanup failure cannot pass.
- Ambiguous process ownership faults.
- A delayed OS launch can finish after the startup deadline. Verify does not kill an unidentified process.

The launcher neither publishes places nor installs scripts into existing experiences. After you republish, use a new server that runs the intended place version. Entry and case selection do not identify a deployment revision. A valid report from an old server is not proof of the new build.

`backend` can give the typed `now`, `sleep` and `launch` implementation of another platform. Its session provides `read(remainingSeconds)`, `alive(remainingSeconds)` and `close()`. Respect deadlines and release partial acquisitions on failure. [Launcher tests](../tests/player-launcher.lute.verify.luau) exercise this contract.

Real published Player validation has exercised native character motion, generated fixture execution, selected cases, standard report collection and owned-process cleanup. It does not prove multiple authenticated Players or durable screenshots. The reference launcher drives one authenticated client per machine and has no durable screenshot export. Studio multiplayer is separate evidence.

### Player report channel

Some callers cannot read the Player log. `Lute.player.run { ..., readReport, reportIntervalSeconds? }` then reads the report from a store that the place writes, for example a data store entry that the caller reads back through Open Cloud. With `readReport`, the run never reads the Player log.

- The place runs `Roblox.playerEntry.run` and stores `Roblox.reportChannel.envelope(runId, report)`, encoded as JSON, under a key that names the run ID.
- `readReport(runId, deadline)` returns that stored value, a JSON string or a decoded envelope table, or `nil` while there is none yet. `deadline` is absolute on the backend clock. Return `nil` for a transient miss. A raise faults the run.
- Verify calls it every `reportIntervalSeconds` (default 0.1) until the deadline. Choose an interval that the store's request limits allow.
- The same rules as the log apply. The envelope must carry this run ID. Another run, a malformed value, a report after the deadline, a Player exit before the report and a cleanup failure cannot pass. No report before the deadline gives `timed_out`.
- `logPath` saves log bytes, so it raises with `readReport`.

Access to the store is the caller's authority. A run ID in a store is correlation, not authentication.

## Report transport

`Roblox.reportChannel.envelope(runId, report)` validates a report and binds its run identity. `receive(envelope, runId)` rejects other runs. `publish(runId, report, encode, emit)` writes framed `VERIFY_REPORT` lines. `collect(bytes, runId, decode)` reassembles and validates them. Give the JSON codec and the output sink of the host.

This is the same report for unit and end-to-end cases. It is not a verdict that Verify derives from a log. Tagged transport rejects missing, mixed, conflicting and multiple complete reports. A matching ID is correlation, not authentication. Callers own channel access and evidence custody.
