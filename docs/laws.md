# Verification laws

A claim consists of a named case, the observations it judges, and a report from its host. A recorded verdict provides evidence of that execution. It grants no publication authority and proves nothing about another artifact.

Read each law as a refusal. A row names one way that a result could look stronger than the run behind it, and the specifications that catch it.
When a result in your repository breaks a law, treat the claim as not established. Repair the run, not the report.

## Contracts

| Contract | Tests that can detect a violation |
| --- | --- |
| Each harness and each source owns its registry. A reset or a reentry cannot erase queued work. | [tests/core.verify.luau](../tests/core.verify.luau), [tests/foundation.verify.luau](../tests/foundation.verify.luau) |
| Setup, case, teardown and cleanup failures stay visible independently. Cleanup runs once, newest first. | [tests/core.verify.luau](../tests/core.verify.luau), [tests/worker.lute.verify.luau](../tests/worker.lute.verify.luau) |
| A missing capability is `unsupported`. A deliberate omission is `skipped`. Neither passes. An empty, partial or focused run cannot establish complete acceptance. | [tests/core.verify.luau](../tests/core.verify.luau), [tests/execution.verify.luau](../tests/execution.verify.luau), [tests/foundation.verify.luau](../tests/foundation.verify.luau) |
| A plan accounts for every unit and every attempt. A host failure, a missing result, a duplicate result or a disagreeing retry never passes. | [tests/execution.verify.luau](../tests/execution.verify.luau), [tests/worker.lute.verify.luau](../tests/worker.lute.verify.luau) |
| A gate accounts every declared producer and, with a declared census, every case. A selected run is never complete, even when it deselected cases, and it states its scope. An exit-zero producer needs a report from the current run. An unsupported host or an unpermitted deferral never passes. A benchmark keeps raw samples and reports an invalid run as such. | [tests/gate.verify.luau](../tests/gate.verify.luau), [tests/lute-gate.lute.verify.luau](../tests/lute-gate.lute.verify.luau), [tests/benchmark.verify.luau](../tests/benchmark.verify.luau) |
| A report keeps its source, executor, environment, failures and limitations. Malformed counts, schema drift, duplicate cases and truncated, mixed or conflicting transport fail. | [tests/core.verify.luau](../tests/core.verify.luau), [tests/foundation.verify.luau](../tests/foundation.verify.luau), [tests/adapters.lute.verify.luau](../tests/adapters.lute.verify.luau) |
| Evidence is current, comes from the declared build and is intact when Verify hashes it again from the sink of the caller. It covers every required case, actor, checkpoint and device class. A required review names the exact artifacts that it judged. Metadata never proves quality or physical-device use. A sink outage never passes. | [tests/evidence-provenance.lute.verify.luau](../tests/evidence-provenance.lute.verify.luau) |
| An await names the actor and the query when it times out. It retries only queries, so polling repeats no mutation. Only a host that can kill the work enforces a bound. | [tests/operation-deadline.verify.luau](../tests/operation-deadline.verify.luau), [tests/bounded.lute.verify.luau](../tests/bounded.lute.verify.luau) |
| Every host uses the ordinary case context and failure classifier. Typed host observations survive report transport. Capture metadata claims no judgment. | [tests/semantic-execution.lute.verify.luau](../tests/semantic-execution.lute.verify.luau), [tests/instance-host.lute.verify.luau](../tests/instance-host.lute.verify.luau) |
| A saved agent run records whether the agent completed, required hidden checks passed and budgets were exceeded. Consumers execute those checks after the agent exits. A judgment with one valid presentation is not position controlled. A threshold passes only on its declared confidence bound and task minimum. | [tests/agent-eval-judge.lute.verify.luau](../tests/agent-eval-judge.lute.verify.luau), [tests/agent-eval-report.lute.verify.luau](../tests/agent-eval-report.lute.verify.luau) |
| A simulated engine member that is declared but not implemented raises `unsupported_method`, unless a function or an explicit fake provides the answer. A schema is never a behavior. Destroyed instances lock, disconnect and are counted. Time is virtual. | [tests/environment.verify.luau](../tests/environment.verify.luau) |
| Hierarchy events keep the old state during removal and show the final ancestry afterward. Reflection validation rejects a write before mutation. Explicit fakes own UI behavior. | [tests/environment.verify.luau](../tests/environment.verify.luau) |

## What each host establishes

A host limits what its reports can claim. Choose the weakest host that can observe the behavior, and name the host in the claim.

| Host | A passing case establishes | It never establishes |
| --- | --- | --- |
| Simulator on Lute | The logic of the case against the declared instance, datatype, layout and input models, in virtual time. | Native rendering, physics, replication, input delivery, timing or asset access. |
| Roblox Studio | The case in the engine on the machine that ran it, with the captures that the session saved. | Behavior on a physical device, production performance, or visual quality without a bound review. |
| Roblox Player | The case in a published client that the consumer launched and authorized. | That the published source matches a revision. The consumer binds that. |
| Open Cloud | The case in a server-side engine task for one published place version. | Rendering, input or any other observation that only a client makes. |

A report from one host is not evidence for another. [Observation parity](api.md#coreobservationparity) compares two reports. It does not turn a simulated observation into a native one.

## Boundaries

Core has no I/O, engine, ambient scheduler or credential dependency. Inject time when you test it. Portable module graphs must resolve in the engine tree. [tests/requires.lute.verify.luau](../tests/requires.lute.verify.luau) checks the actual closure. Fake place hosts and fake instance hosts test declared behavior and refusal paths. They do not test engine behavior.

## What the repository gate establishes

The gate runs format, lint, types, behavioral tests and source-boundary checks on current bytes. The portable gate does not run the reference Studio conformance cases. Add `--native` to run them. Neither gate authenticates an image, proves audio or input quality or measures production performance. Neither gate proves that the expected claims of the consumer are complete. The consumer must bind its real run, source tree, destination and artifact bytes. The consumer must keep the current result in its own records. These laws do not replace those observations.
