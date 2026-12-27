# How HotPl8 works: architecture and source map

How HotPl8 reads Claude Code and Codex usage limits, chooses and switches accounts, warms idle accounts, and where each part lives in the source. For commands see the [command reference](usage.md); for day-to-day controls see [account operations](operations.md).

HotPl8 collects quota readings, chooses accounts according to policy, and renders a cached terminal dashboard. Displaying the dashboard never launches a provider process. The optional local MCP subprocess uses stdio; there is no HotPl8 network listener.

`status.json` is the authoritative published snapshot and includes the collector's completion record. `collector.json` can supply a newer in-progress marker; an older marker cannot override an already completed snapshot. The legacy `status.js` and `status.txt` mirrors, usage history and activity log are best-effort outputs: their write failures are logged without invalidating the JSON observation. Required action receipts and safety state still fail closed.

Local file failures and provider failures have separate retry behavior. Safe Windows replacement contention gets a bounded retry in the shared writer. If a required state write still fails, the provider remains unavailable and retries on the next one-minute scheduler wake, preserving observation timestamps. Native request failures retain their longer backoff. No read failure authorizes a credential change or marks old quota as fresh.

```mermaid
flowchart LR
    A[Native provider tools] --> B[Collector: collect and apply policy]
    B --> C[Atomic local status.json]
    C --> D[Dashboard and status commands]
    P[policy.json] --> B
```

## Who decides, and whose login is used?

HotPl8 owns the decision policy. For Claude, it reads `cswap list --json` and uses numeric account slots. When a switch is allowed, it calls `cswap switch SLOT`; cswap owns the switch mechanism and the corresponding account credentials. HotPl8 changes its reported active account only when that command succeeds. Native-client adoption is separate evidence; a global switch receipt does not prove a particular chat has rebound.

Codex has separate native homes. Each slot points to an explicitly enrolled, independently signed-in home. HotPl8 launches a child Codex process with that home's `CODEX_HOME`; it does not rewrite the parent environment or move credentials between homes. **NEXT LAUNCH** is a recommendation, not a claim that an existing session switched. An explicit slot launch validates native authentication but does not guarantee quota. Resume requires the slot that owns the conversation.

There is no separate Warden component in this repository: collection and decisions live in the compiled collector under `native/`, which `tick.ps1` starts, and in the provider adapters.

## Account selection

1. Exclude unavailable, stale, malformed, or insufficient quota readings from automatic selection. Missing quota is unknown, not unlimited.
2. Keep reserve accounts behind work accounts. Healthy accounts outrank accounts near their weekly floor; among degraded accounts, favor more weekly headroom.
3. Among healthy peers, use configured preference order or the soonest reset. Unmeasurable reset times sort behind known expiry times.
4. Avoid needless changes. Claude uses a headroom band in preference mode or a reset lead in soonest-reset mode, where the account in use is also kept while its five-hour window has nothing used and so no reset time yet, unless the best other account resets before a fresh window there would; a hold blocks the switch. Both adapters invoke the same normalized decision function; different quota facts or native activation boundaries remain explicit inputs.
5. Never undo a switch for minor reasons. A Claude switch silently drops the running session's earlier thinking and makes the new account rebuild the prompt cache; nothing errors, so the cost is invisible. The account in use is therefore kept while its reading is only late (including cswap's routine `token_expired` while the access token renews), and the collector does not move back to the account it last left within 30 minutes unless the account in use stops being eligible; a reading that is only late does not make it so. As with rule 2 and the ordinary churn protection, a move back to a better tier (work over reserve, healthy over a low week) is not held. The hold is part of the shared Claude selection, read from the `left`, `selected` and `selectedAt` the collector records, so the overview and the agent interface name the same account during it. Judging an account in use whose reading is only late stays with the collector, because `status.json` does not carry the last good reading: while it is late, the overview and the agent interface can propose another account that the collector does not move to.

Shared decisions: [decision.rs](../native/src/decision.rs) in the compiled program, fed by [native observation adapters](../native/src/observation.rs). The collector, the display commands, the choice of an account for T3 and the Codex launch all call it, and PowerShell holds no copy. These choose according to configured policy; “best” is not a universal optimization guarantee.

## Warming is a separate decision

Warming aims to start a cold Claude usage window earlier with a small request. It consumes quota; it cannot increase a subscription's limits or promise a useful window. No Codex warming exists.

```mermaid
flowchart TD
    A{Claude warming enabled by policy?} -- No --> S[Skip warming]
    A -- Yes --> B{Fresh, cold account passes warming checks?}
    B -- No --> S
    B -- Yes --> C{Repeat cooldown elapsed?}
    C -- No --> S
    C -- Yes --> D{Scheduled phase due, or no account can serve?}
    D -- No --> S
    D -- Yes --> E[cswap run SLOT: small Claude request]
    E --> F[Record sent or failed; back off]
    F --> G[Later fresh quota observation]
    G --> H[Observed active, or still unconfirmed]
```

At most one cold account is attempted per tick. The `maintain` pattern has no phase delay. A switch hold does not disable warming or recovery probes; monitor mode disables all automatic actions. Explicit `refresh` also disables actions regardless of policy. See [Get-Hotpl8Actions](../src/config.ps1), the Claude collection in `native/src/claude_tick.rs`, the request that opens a window in `native/src/cswap.rs`, and [configuration](configuration.md).

The experimental Claude adapter includes legacy credential cleanup around `cswap run`. That boundary is unresolved; see [compatibility](compatibility.md#provider-boundaries) and [privacy](../PRIVACY.md) before enabling automation. The diagram describes implemented control flow, not provider approval.

## Three decisions worth understanding

| Decision | Why | Evidence |
|---|---|---|
| Display only cached snapshots | Opening or resizing the UI must not spend quota or change accounts | The dashboard (`native/src/watch.rs`, which reads files and starts no program); [the open dashboard and its frames](../tests/test-dashboard.ps1) |
| Lock collection and replace status atomically | Readers should not see a partially written snapshot; failed collection must not look fresh | The collector (`native/src/wake.rs`, with its atomic writes in `native/src/files.rs`), started by [tick.ps1](../tick.ps1); [collection/lock regressions](../tests/test-codex.ps1) |
| Keep native account homes separate | A launch or resume must not accidentally use another account's authentication or conversation | The launch (`native/src/launch.rs`, with its rules' tests); [home binding and resume tests](../tests/test-codex.ps1) |

For example, an elapsed reset is read against the observation that reported it. A window we read before its own reset, whose reset has since passed, refilled: the dashboard draws it full and labels it `reset · awaiting read` until the next collector read confirms it. An anchor that was already expired in the payload that delivered it proves nothing, so it stays `reset due`, and stale accounts still lose their NEXT LAUNCH badge. A window whose percentage never arrived is not refilled by its reset either: no reading stays `no reading`. Eligibility, Codex slot ranking and the agent API resolve the same rule, so none of them can call a window empty that the dashboard draws full. The unit tests of `native/src/dashboard.rs` exercise every case with a controlled clock.

## Source map

```text
hotpl8.cmd / hotpl8.ps1       User commands
hotpl8-launch2.cmd          Windows launcher: asks the compiled reader, then PowerShell
hotpl8-launch.cmd           The launcher before it, unchanged for sessions started from it
native/                     Compiled program: version, status, explain, the tray's
                            view, the dashboard, the collector, the choice of an
                            account for T3, the Codex launch, and every rule the
                            PowerShell commands ask for
tick.ps1                    Starts one wake of the compiled collector
continue.ps1                One waiter for automatic continue, both providers
setup-codex.ps1             Native account enrollment and optional hooks
install/uninstall/rollback.ps1
                            Stable installation entrypoints
src/
  rules.ps1                 The one place PowerShell asks the program for a rule:
                            policy and provider checks, pauses, the snapshot,
                            park candidates, Codex and cswap lookups, doctor
  provider-actions.ps1      Writing a control file under the control lock
  native.ps1                Hand-over of version, status, explain, the tray's view
                            and the dashboard to the reader
  common.ps1                Atomic files, quoting, bounded processes
  config.ps1                State resolution; the policy check is asked of the program
  diagnostics.ps1           Offline doctor and bounded event logs
  lifecycle.ps1             Install ownership, manifests, scheduler
  collection.ps1            The category a failure is recorded under
  lane.ps1                  What a wake still asks PowerShell for: the continue
                            hook, a finished account addition
  management.ps1            Validated account operations and setup
  parking.ps1               Park/unpark records kept outside policy
  updates.ps1               Release identity and provenance verification
  tray.ps1                  The tray's window and menu; what it shows is the reader's
  codex-route.ps1           Passes a T3 request to the program and its answer back
  providers/                Codex account setup and enrollment; Claude plan discovery
tests/                      Offline regression suites
  fixtures/                 Fictional documentation data
scripts/                    Checks, tests, packaging, screenshots
docs/                       Guides and generated screenshots
examples/                   Provider policy examples
```

Public entrypoints stay at the root so existing commands, scheduled tasks, and hooks keep their paths. Internal code lives under src/; source and tests ship through an explicit release manifest. Writable state remains outside the installed app directory.

## Tradeoffs and limits

PowerShell keeps the Windows installation small, but other platforms are not release-qualified. `version`, `status`, `explain`, what the tray shows and the dashboard are answered by a small compiled program that ships beside the scripts, and by nothing else. The same program is the collector: every wake runs in it and reads the Claude and the Codex accounts itself, and PowerShell is started only to keep Claude's continue hook and to close an account addition. Its last step runs the user's own [notify command](operations.md#alerts-away-from-the-pc), if one is set, for each alert the tray would show; nothing a wake is for depends on it. The other commands change things a person owns (accounts, pauses, the installation, the continue hook) and stay in PowerShell, but they calculate no rule about accounts: each one they need is [a question to the program](plans/rust-read-side.md#contract-what-powershell-asks-the-program), so a copy whose program cannot start refuses those commands too. Native provider contracts can change: fixture tests establish local behavior, while live compatibility needs separate evidence. A new policy switches accounts and continues limited conversations by itself; warming and recovery probes need explicit configuration, and monitor mode turns every action off. See [compatibility](compatibility.md) for the tested scope and remaining qualification work.

The collector adds insights and shadow decisions before one atomic publication. Views consume recorded decisions and overlay the latest collector/pause state; they never run selection actions. [Operations and state contracts](operations.md).

Provider summaries are additive `providerOverview` fields on snapshots and status output. Readers recompute them from current policy, cached observations and the current clock; an old saved summary never makes old data fresh. The pinned dashboard overview, tray and CLI use the same pure calculation. [Metric contract](provider-overview.md).

## Capacity and emergency selection

`native/src/capacity.rs` sizes every account in weeks of the provider's smallest paid plan, from the versioned `data/capacity-profiles.json` catalogue (published multiples and a measured five-hour share, never prices) and explicit user estimates. It computes gross, admitted and next-reset allowance without provider calls. `native/src/critical.rs` supplies the pure emergency selector; provider adapters and replay use it, with persistent state and launch-time eligibility checks. The compiled dashboard (`native/src/dashboard.rs`, `display.rs`, `paint.rs` and `nyan.rs`) lays out sanitized styled cells and the clock-driven animation, and the screenshot harness draws its images from the same frames. Animation ticks never collect providers. [Metric and configuration contract](capacity.md).

## Local agent boundary

`src/agent-api.ps1` owns the v1 request dispatcher and bounded explicit cached projections. The `agent` CLI and `src/mcp.ps1` call it directly; MCP adds protocol framing and a startup pause-write allowlist. `src/leases.ps1` persists cooperative pauses under the existing collector lock. `Get-Hotpl8Pause` combines lease state with the independent manual pause. Read operations never run a provider or write state. Selection uses production functions and requires native validation at launch. See [agent API](agent-api.md).

## Optional T3 adapter

The [T3 integration](t3-integration.md) is a separate opt-in launch boundary. It
uses native external-token login with ephemeral credential storage in the shared
conversation home. Native Codex alone refreshes the canonical enrolled homes.
The collector and public agent API never return authentication material.

## Provider registration

`data/providers/` is a bounded catalog of declarative definitions. Driver IDs bind
to reviewed implementations, never arbitrary module paths. Collection, setup,
account edits, overview/details, CLI, API, MCP and diagnostics discover this
catalog. Policy v3 stores native policy parts by registered ID; compatibility
views let existing native decoders and renderers consume their established shapes
without treating an alias as another provider's account population.

The configured ID owns its cache and public snapshot key. A native home/subscription
cannot supply duplicate registered capacity; the global activation driver has one
configured owner. Common controls belong to the installation, while authenticated
binding and critical dwell belong to their actual native scope. The
[third-provider test](../tests/test-provider-registration.ps1) adds data and synthetic
enrollment to an isolated package, exercising real consumers without adding a
provider-name branch. See [adding a provider](adding-a-provider.md).
