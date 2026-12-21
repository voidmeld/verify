# Documentation

Start with the [quickstart](quickstart.md). The [Verify README](../README.md) describes the library and its public roots.

## Guides

| Guide | Read it to |
| --- | --- |
| [Quickstart](quickstart.md) | Install Verify and run one case. |
| [Run guide](running.md) | Run cases on each host, read the outputs and check this repository. |
| [Execution](execution.md) | Use plans, workers, gates, Studio sessions, Open Cloud and the Player. |
| [Experience verification](experience.md) | Bind one case to the simulator and to native hosts, and measure benchmarks. |
| [Studio scenarios](scenarios.md) | Drive a play session through checkpoints and record frames, clips and a receipt. |
| [Repository checks](checks.md) | Configure the reusable source, surface and provenance checks. |
| [Lint policy](lint.md) | Check consumer specifications. |
| [Agent evaluation](agent-eval.md) | Plan, load and judge saved coding-agent runs. |
| [Verification laws](laws.md) | Learn what a report and its evidence can and cannot prove. |
| [API reference](api.md) | Look up a public function, type or report field. |

## Examples

Each program under [examples](../examples) runs from the repository root with `lute run`.

| Example | Shows |
| --- | --- |
| [quickstart.luau](../examples/quickstart.luau) | One case and its report. |
| [bdd.verify.luau](../examples/bdd.verify.luau) | `describe` and `it` registration. |
| [steps.luau](../examples/steps.luau) | Dependent steps that keep every failure. |
| [experience.luau](../examples/experience.luau) | One case bound to a simulated host. |
| [attachments.luau](../examples/attachments.luau) | Text attachments saved beside a report. |
| [evidence-provenance.luau](../examples/evidence-provenance.luau) | Sealed evidence and its validation. |
| [gate.luau](../examples/gate.luau) | A declarative gate with several producers. |
| [benchmark.luau](../examples/benchmark.luau) | A benchmark case with limits. |
| [multiplayer.luau](../examples/multiplayer.luau) | One case across coordinated clients, simulated or in Studio. |
| [simulated-players.luau](../examples/simulated-players.luau) | Three simulated clients over one server authority. |
| [place-boot.luau](../examples/place-boot.luau) | A Rojo project booted headless, with a server and a client script. |
| [scenario.luau](../examples/scenario.luau) | A portable scenario that walks, faces a target and taps a control. |
| [studio-scenario.luau](../examples/studio-scenario.luau) | Both halves of a recorded Studio scenario: checkpoints, a route, a viewport sweep, clips and a judge. |

## Terms

| Term | Meaning |
| --- | --- |
| consumer | A repository or program that uses Verify. It owns discovery, authorization, destinations and acceptance. |
| caller | The code that calls a Verify function. The caller is the consumer or a host adapter of the consumer. |
| case | One named check with an isolated lifecycle. |
| report | The structured record of a run. It states what passed, failed, was skipped or could not run. |
| host | A system that runs cases: the simulator, Lute, Studio, Player or Open Cloud. |
| capability | A statement of what a host can observe or do. It grants no permission. |
| actor | A named participant in a case, such as a client or the server. |
| checkpoint | A named point in a case where a host records an observation for an actor. |
| observation | A value that a host returns for an action, a query or a checkpoint. |
| capture | An image or other output that a host saves at a checkpoint. |
| artifact | A reference to a saved capture, with optional content hash and provenance. |
| evidence | The observations, artifacts and reviews that a report carries for a case. |
| plan | A finite set of units, declared capabilities and policy that Verify executes. |
| gate | A declared set of producers with an acceptance verdict. |
| producer | One unit of work in a gate: tests, a command, a build, a benchmark or a native check. |
| receipt | The run-bound envelope that a native host returns with its report. |
