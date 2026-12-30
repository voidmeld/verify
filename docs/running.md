# Run cases

Start with `lute run tools/run.luau --entry examples/platform-entry.luau`. Every host runs the same named cases and returns the same report format.

## Hosts

Select a host that can observe the required behavior; a pass proves only what that host observes.

| Host | Selection | Requirements and limits |
| --- | --- | --- |
| Simulator | `--host simulator` (default) | Needs Lute; proves declared simulation only (no native rendering/physics/replication/input). |
| Lute worker | `Lute.host` | One process per batch ([workers](execution.md#lute-workers)). |
| Launched Studio | `--host studio` | Installed, authenticated Studio + MCP; place copy; 1–8 clients. |
| Attached Studio | `Lute.platform.run` + `attach` | Open Studio + `authorize`; shared state; CLI cannot attach. |
| Player | `--host player` | Published test place + closed Player; macOS reference launcher (1 client/machine). |
| Open Cloud | `--host open-cloud` | Caller `request`/`authorize`; server code on exact published version; no input/physics/rendering/capture. |

A capability describes a host operation without granting permission; any missing required capability reports `unsupported`. See [host execution](execution.md#native-studio-execution).

## Run a case

Run from a working directory containing Verify and your test modules (paths are relative to CWD).

```sh
lute run tools/run.luau --entry examples/platform-entry.luau
lute run tools/run.luau --entry examples/platform-entry.luau --host studio --capture
lute run tools/run.luau --entry examples/platform-entry.luau --case instance-state
```

The [entry factory](../examples/platform-entry.luau) receives `(hostName, runId?)` (`simulator`, `studio`, or `player`; Open Cloud uses `studio`; Studio/Open Cloud pass `runId`) and returns `{ cases, options, now }`. Studio sets `ReplicatedStorage.VerifyRun` to a short run token (50-char attribute limit). `Core.runCases(cases, options, now, ids?)` validates unique/known IDs and forbids combining `ids` with `options.selection`.

## Commands and evidence

| Option | Meaning |
| --- | --- |
| `--entry module.luau` | Required portable factory module. |
| `--host simulator\|studio\|player\|open-cloud` | Target host (default `simulator`). |
| `--case id` | Exact case ID (repeatable). |
| `--deadline seconds` | Host budget (default 90; excludes prep). |
| `--output dir` / `--framework dir` / `--root dir` | Output root (`.verify`), Verify checkout, extra module roots. |
| `--place file` / `--base-place file.rbxlx` | Existing `.rbxl`/`.rbxlx` fixture, or XML base to merge into (mutually exclusive). |
| `--context Server\|Client` / `--players 1..8` | Studio context (default `Server`) or multiplayer client count. |
| `--client file` / `--server file` | Portable bootstrap modules returning functions. |
| `--capture` / `--require-media type` | Save final Studio view (1 client); require saved artifact MIME type per case. |
| `--place-id n` / `--cloud mod` / `--universe-id id` / `--place-version n` | Published Player or Open Cloud targets and transport module. |

Exit 0 requires a nonempty report with every selected case passed. Each run saves `report.json`, `summary.txt`, and artifacts (`host.log` for simulator, `studio/` diagnostics for Studio; Player omits raw logs by default unless `logPath` is passed to `Lute.player.run`). `Lute.platform.run` supports `requiredEvidence` (`{ caseId, actor?, checkpoint?, mediaType }`); custom hosts use `Lute.evidence.write`/`finish`.

### Engine logs

Studio runs collect `MessageError` and `MessageWarning` from server and clients into `engine.log` (excluding `CorePackages`, `CoreGui`, `ScriptContext`, `Script Context` sources). Unexpected errors fail the case unless matched by `expectedErrors = { [caseId] = { "literal" } }`. Launched fixtures install collectors before Play and replay startup history.

To probe structured logging in an open Studio: run `lute run tools/logservice-spike.luau <studio-id> install` in Edit, Play for 5s, run `... read`, stop Play, then remove `VerifyLogSpike`, `VerifyLogSpikeServer`, and `VerifyLogSpikeClient`.

## Watch a run

Pass `progressFile` or `onProgress` to `Lute.platform.run` (simulator/Studio; defaults to `<output>/progress.jsonl`). Each line is `{ runId, sequence, actor, caseId, step, phase ("started"|"finished"), status? }`. Studio polls `VerifyProgress` Logger events via `Roblox.progressChannel.readPage(token, afterSequence)` (<=32 KiB/page; diagnostics in `<progressFile>.diagnostics`). See [native execution](execution.md#native-studio-execution) and [attach](execution.md#attached-studio). Progress is never proof of a pass.

## Attachments

`context:attach(name, mediaType, text)` writes to `<output>/attachments/<case id>/<name>` with `size` and `sha256` (configurable via `attachmentSink` and `attachments = { maxBytes?, maxCount?, maxTotalBytes? }`). Supported on simulator and Studio; Player and Open Cloud fail `verify:attachments`. See [example](../examples/attachments.luau) and [contract](api/core.md#inline-attachments).

## Gates and benchmarks

Run `lute run examples/gate.luau [producerIds...]` for a declarative gate, or `lute run examples/benchmark.luau [--wall]` for a benchmark. See [gates](execution.md#declarative-gates) and [benchmarks](experience.md#benchmarks).

## Repository gate

`tools/gate.luau` runs static checks, `tests/manifest.luau` specs, isolated memory checks, examples, and boundary checks. Update the manifest after adding/removing specs with `lute run tools/check-test-manifest.luau --write`.
- `lute run tools/gate.luau --tier fast`: runs `static` + `behavior` on uncommitted trees.
- `lute run tools/gate.luau`: full portable gate (requires clean HEAD, checks fresh clone).
- `lute run tools/gate.luau --native`: adds Studio checks comparing [recorded native facts](#record-native-facts), [device profiles](api/roblox-input.md#robloxdeviceprofiles), and a launched scenario with observers.

If the `bloat` check fails, shorten or split the file. Lower a ratchet in the [policy](../tools/bloat.policy) when its file shrinks. Explain each raised number in the pull request.

## Gate command line

`Lute.gate.cli(draft, args, options?)` parses flags (after script-specific flags like `--native`) and returns exit code `0` (pass/narrowed/deferred), `1` (failure/missing prior outcome), or `2` (invalid flags).

| Flag | Action |
| --- | --- |
| `--only producer` / `--tier name` | Select producer(s) or tier(s) (repeatable). |
| `--file spec` | Keep spec file(s) in `tests` producers (unknown exits 2). |
| `--case id` / `--name text` | Exact case ID (`<spec>::<suite> > <case>`) or substring match. |
| `--rerun` / `--explain id` / `--list` | Rerun failed work, explain last outcome, or list producers. |
| `--shard i/n` / `--weights path` / `--record-weights path` | Shard across machines and balance/record measured weights. |

## Multiplayer

Run `lute run examples/multiplayer.luau simulator|studio` ([case](../examples/multiplayer/case.luau)). The `--native` gate also runs `examples/multiplayer-place.luau studio` ([multiplayer place](multiplayer.md#run-one-case-on-both-hosts)), `tools/native-input-driver.luau` ([input drivers](api/roblox-input.md#input-drivers)), and `tools/native-event-order.luau`.

## Published Player

Publish a consumer-authorized test place running `Roblox.playerEntry`, then launch with `lute run tools/run.luau --entry examples/platform-entry.luau --host player --place-id <ID>`. See [Player execution](execution.md#published-player-execution) and [report channel](execution.md#player-report-channel).

## Open Cloud

```sh
lute run tools/run.luau --entry examples/platform-entry.luau --host open-cloud \
  --cloud examples/open-cloud-transport.luau --universe-id U --place-id P --place-version V
```

Caller module owns credentials/policy; published version must contain framework and entry. Reconcile timed-out handles with `session.reconcile(handle)` instead of resubmitting. See [Open Cloud execution](execution.md#open-cloud-execution).

## Launch or attach

`--host studio` launches disposable Studio on a place copy (`Lute.studio.launch` for multi-call sessions). Pass `attach` (`studioId`, `authorize`) to `Lute.platform.run` to target an open Studio without isolation (CLI cannot attach). See [attached Studio](execution.md#attached-studio) and [launched sessions](execution.md#launched-studio-session).

## Mounting and custom hosts

`Lute.place.bundle` creates an XML module tree; `Lute.place.build` writes a fixture (follows literal relative, `@self`, explicit `aliases`, and `.luaurc` aliases; dynamic/external imports fail; see [host APIs](api/lute.md#host-adapters) and [source](../src/lute/place.luau)). `moduleExpression(path, rootName?)` references mounted modules (default `ReplicatedStorage.VerifyModules`).

`basePlace` copies an XML `.rbxlx` base (binary fails), merges `ReplicatedStorage` modules, `VerifyClient` (`StarterPlayerScripts`), and `VerifyServer` (`ServerScriptService`), and fails on name conflicts. Generated places use `TextChatService`; base places keep their own chat config.

## Platform support

Core/gate/evidence/benchmark/simulator are OS-agnostic; Lute supports macOS, Linux, and Windows.

| Platform | Process bound | Capability | Studio / Player |
| --- | --- | --- | --- |
| macOS | `sh` process group (job control/`setsid`/`perl`) | `posix-process-groups`, `process-tree-kill` | Launch + attach; reference Player launcher (`Roblox.app`). |
| Linux | `sh` process group | `posix-process-groups`, `process-tree-kill` | No Studio/Player defaults. |
| Windows | Lute watchdog + `taskkill /T /F` (timed-out returns no output) | `process-tree-kill` | Launch + attach (newest `%LOCALAPPDATA%/Roblox/Versions`); Player unsupported (`backend` override). |

Overrides: `studioExecutable`, `mcpExecutable`, `backend`, `directory` (defaults: `verify-studio`, `verify-studio-attach`, `verify-studio-launch` in system temp).

## Record native facts

The simulator uses Studio-captured facts; re-record when `--native` reports a drift.

| Fact | Recorded in | Native source |
| --- | --- | --- |
| Face advances, kerning, line heights (1–100) ([faces](../tools/lib/text-faces.luau)) | `src/lute/fixtures/text/metrics.json` | `TextService:GetTextBoundsAsync` |
| Sample text bounds (unwrapped + 4 wrap widths) | `tests/fixtures/text-readings.json` | `TextService:GetTextBoundsAsync` |
| [Label cases](../tests/fixtures/text-label-cases.luau) bounds/fit/size | `tests/fixtures/text-label-readings.json` | `TextLabel`, `GetTextSize` |
| Built-in simulator device sizes/insets/input | `src/roblox/device-facts.luau`, `tests/fixtures/device-readings.json` | `StudioDeviceSimulatorService`, `GuiService`, `UserInputService` |

1. Run `lute run tools/capture-native-facts.luau <dir>` on a signed-in Studio at 100% display scale (re-run on `INCOMPLETE`; existing facts are preserved).
2. Run `lute run tools/pack-native-facts.luau <dir>` (refuses scaled displays, mixed scales, or missing faces).
3. Run `lute run tools/gate.luau` and `lute run tools/gate.luau --native`.

Advances/kerning are stored in 1/64 px; ligatures and fallback font loading are detected automatically. The native rich-text check also verifies the [declared missing-family fallback](api/lute.md#lutefixture). Keep font source/outlines out of fixtures.
