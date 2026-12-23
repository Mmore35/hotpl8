# T3 Code and Codex account routing

An optional bridge that makes T3 Code's ordinary Codex provider use HotPl8's account choice, so new turns run on an enrolled ChatGPT/Codex account with allowance left.

The optional bridge makes T3's normal **Codex** provider consume HotPl8's account policy.
It supports T3's stdio app-server sessions, account/model probes and stateless
`codex exec` helpers. Windows, Node 22+, independently enrolled file-backed native
Codex homes and a running HotPl8 collector are required. It is experimental;
the external-token API is an experimental Codex interface.

For the native Mac managed bridge, use [Mac enrollment and recovery](macos-delivery.md#t3-uses-ordinary-codex).
The PowerShell installer below is the Windows path.

## Install and remove

Close T3 (including a separately started server) before first-time setup. From a
reviewed source checkout or extracted release:

```powershell
.\setup-t3.ps1 -Operation install -StateDirectory C:\HotPl8State -MakeDefault
.\setup-t3.ps1 -Operation doctor -StateDirectory C:\HotPl8State
```

Setup replaces the binary path on the existing `codex` provider, preserving its
ID, label, model choices, conversation home and helper selections. The model
picker shows Codex once; models such as Astra are unchanged. Removal restores the
recorded original provider configuration. First-time setup requires T3 to be
closed because T3 can tear down sessions when provider configuration changes.

`-MakeDefault` supplies T3's existing native default model for helpers when absent;
`-TextGenerationModel` chooses that model. No model registration is required. Existing
helper models are preserved unless explicitly overridden. An explicit distinct
`-TargetProviderId` still supports an opt-in provider for isolated qualification;
in that mode `-MakeDefault` also moves matching default selections. Ordinary
installations need no second provider. Setup does not enable Claude automation
or restart T3.

Optional parameters: `-SettingsPath`, `-IntegrationDirectory`, `-CodexExecutable`,
`-NodeExecutable`, `-ProviderId` (source) and `-TargetProviderId` (defaults to source).
For an existing integration, `-Operation defaults` applies helper routing without
rebuilding the provider. Setup mutations require the host to be closed. Removal restores the recorded
helper defaults only if they remain unchanged, including originally absent fields.
Custom launch arguments and shadow homes require manual reconciliation before
installation. No Developer Mode, symlink or administrator privilege is needed.

Setup records the Codex program it found. An upgrade of Node or npm can delete a
globally installed Codex; the bridge then cannot start it, and doctor and delivery
stop with `T3 integration runtime is missing.` Close T3 and run the same install
again (with its `-TargetProviderId`, if it had one), with `-CodexExecutable` naming Codex where it is now, or without it to find
Codex as a first install does. Only that recorded path changes. While the recorded
program is still there, a different `-CodexExecutable` is refused.

Each integration records its own Codex, and doctor and delivery check every one,
so repair each integration that named the deleted program. A transition keeps an
`-ordinary` sibling beside the integration it moved from: run the setup command
that made each one again. Each run records the new Codex at once, but it still
ends with `T3 integration runtime is missing.` while another integration names the
deleted program, so run the first one once more after the others are repaired.

For a [Local Delivery](delivery.md) installation, keep the integration directly
under `<installation>/integrations/<name>` (the default is `t3-codex`). Existing
owned integrations there are enrolled when the next release activates. New
installations enroll during setup. New provider processes resolve the same
verified `current.json` release as HotPl8; active processes keep their loaded
code until T3 closes them. No update kills a chat, swaps accounts mid-turn or
rewrites T3 settings. The next ordinary title/helper process also adopts the
current release. An idle but long-lived app-server may remain old until restarted.

Standalone integrations outside that inventory retain a pinned snapshot and
report `unmanaged`. They require deliberate installation upgrades. The native
launcher is retained; an incompatible launcher change blocks automatic promotion
until its migration is qualified. State, credentials and retained releases are
never rolled back with code.

`hotpl8 delivery` reports each registered bridge's desired, installed, next-launch
and observed running SHAs. `restart-pending` means older processes are alive;
`running-version-unknown` includes sessions launched before process receipts were
introduced. Neither is evidence that a chat has loaded the fix. Health verifies
the selected bridge module and package hashes without native login or inference.
It continues on timer checks even when main has not advanced. Removed providers
are not reinstalled; a missing registered integration cannot report healthy.

### Existing two-provider installations

Earlier setups created `hotpl8-codex`. Automatic delivery preserves that provider
ID because conversations reference it. The gradual transition manages ordinary
Codex while keeping the old entry operational:

```powershell
.\setup-t3.ps1 -Operation transition -StateDirectory C:\HotPl8State -PlanOnly
# Close the complete T3 host, including a separately started server.
.\setup-t3.ps1 -Operation transition -StateDirectory C:\HotPl8State
```

The dry run is read-only. When the specified integration directory belongs to
the old alias, transition uses a distinct `-ordinary` sibling. Both retain their
own receipt, launcher and delivery membership. Existing model/options, shared
home, defaults and helper selections are preserved unless `-MakeDefault` is
explicitly requested; defaults already using the old alias continue to work.
Doctor reports `ordinary-managed/legacy-retained`, not migrated. New conversations
can use ordinary Codex; the old entry continues serving existing conversations.

There is no thread metadata/database write, automatic prompt or alias removal.
For manual picker changes, verify continuation on a compatible live-idle thread.
Leave stopped/archived threads on the old entry when native resume preservation
is not established. Bulk retirement requires a separately qualified host
operation; see [the pinned host contract evidence](plans/t3-provider-consolidation-contract.md).

Setup checks the desktop and standalone server, including the data directory's
runtime PID record, then rechecks before settings replacement. Keep the host
closed until setup exits. Do not edit settings during setup: process snapshots
and HotPl8's lock cannot stop an external editor or a newly launched T3 host.
Settings operations use a shared lock keyed by the absolute settings path and exact
before/after digests. Interrupted staging and a committed write with a lost
acknowledgement are retryable by rerunning the same operation. Concurrent user
edits cause a conflict instead of overwriting settings; preserve the receipt and
reconcile that conflict. Removing the ordinary integration restores its original
provider while leaving the old alias alone; reinstall can reuse its retained
verified launcher. Uninstall never proves old conversation references are gone.

Close T3 (including any separately started T3 server) before removal:

```powershell
.\setup-t3.ps1 -Operation remove -StateDirectory C:\HotPl8State
```

Removal rejects edits to the installed provider rather than overwriting them. It
restores the original provider for in-place installs. For a separately added
instance, it removes that instance and restores only unchanged installed defaults;
move its thread selections back before removal.

## Account lifecycle

1. T3 starts the native launcher with its original argument boundaries and pipes.
2. The bridge starts Codex against T3's existing shared home, forcing ephemeral
   credential storage. It validates the effective provider/transport configuration.
3. A private broker, the compiled program HotPl8 ships, applies HotPl8's selectors, reserves, critical policy,
   holds, the configured account quota basis, freshness checks and canonical identity bindings.
   Initial metadata connection can reuse a recent verified observation tied to
   unchanged credential bytes, without waiting for another native account reader.
   The serving process still verifies its native identity. Before inference, it
   validates the selected home through native account/quota reads. A newly
   exhausted candidate is excluded and another fresh eligible candidate can win.
   Title helpers, chat sessions, background validations and the collector all
   read under the same native account lock. An admission waits for a busy account
   up to 6.5 seconds at a time, tries an eligible peer in between, and returns to
   the busy one until its 30-second deadline before reporting prolonged contention.
4. Only the access token and account ID travel through private pipes to Codex's
   external-token login. Refresh tokens stay in their native homes. Neither
   tokens nor raw provider errors appear in HotPl8 status, logs or diagnostics.
5. New turns validate and select again. Active follow-ups with unchanged model
   and working directory pass directly to native Codex, retaining its turn ID.
   Collector publications and native quota notifications also trigger validation
   during ongoing work. A state file is published by replacing it, and the
   notification arrives as the replacement begins, so a publication is validated
   once, a quarter of a second after its last notification. Native Codex sends a
   quota notification after every model response; a session validates for them at
   most once a minute. A background validation never waits for a busy account
   lock, and one still running or queued when a new admission arrives in the same
   session is abandoned for it.
   Account changes are deferred while any parent, child or
   pending admission is active. Native external-token login can revoke network
   permission for existing work, so a validated alternative is adopted only
   between turns. The bridge never replays the previous turn. When a turn ends on
   a usage limit and [automatic continue](plans/automatic-continue.md) is on, the
   bridge starts one new turn on the same conversation with the text
   `Automated message: continue.` once the selected account differs from the one
   that failed or has been read again since the failure. If that turn needs a
   different account while the conversation's sub-agents are still running, it
   is held; when they have finished, the same rule is applied again and the
   turn is started if it still holds. Native takes no turn started on a
   sub-agent of its current multi-agent kind, so when such a sub-agent's turn
   ends on a usage limit, the turn is started on the conversation that runs it.
   Account changes serialize independently of follow-ups, steering, interrupts,
   approvals and tool replies. Parent and child model names do not affect selection.
6. An external-token refresh request is answered only for the matching account.
   Native Codex refreshes that canonical home under HotPl8's per-home lock. A
   failed refresh or changed identity fails closed; it never refreshes another
   account into an active turn.
7. Stateless `exec` helpers use the selected canonical home with managed native
   authentication, preserving stdin, output files, model/options and exit status.
   Their account home's configuration applies. These helpers do not resume chats.

Authentication files are never copied, overwritten or symlinked. Native Codex
still owns ordinary session/database writes in the shared home. Billing/API-key,
custom transport and missing quota evidence are rejected.
Keyring-only accounts are not supported by this adapter. Native enrollment remains
the place to sign in/out; account mutations and credit redemption through the
managed T3 provider are intentionally unavailable.

Selecting a provider or sending a new turn is a deliberate launch, like
`hotpl8 codex`. Monitor mode and automation pauses do not block these explicit
launches. A selection hold still constrains which account can be selected.
Background account selection requires `mode: automate`,
`switchEnabled: true`, no active pause and no selection hold. This matches Claude's
shared controls. Same-account authentication refresh remains available while
automation is paused. Before upgrading an existing bridge, review these global
settings; enabling them also affects Claude actions. The upgrade does not silently
change them. Account changes remain deferred until active work drains, regardless
of the automation controls.

## Models and account quota

HotPl8 selects accounts using `codex.defaultMeter` (normally `codex`) and the
existing account policy. Native Codex selects and validates models. Unfamiliar
model names pass through unchanged; omitted/null choices stay omitted/null.
Native model errors are forwarded once, with no substitution or replay.

Legacy `modelMeters` objects remain readable and are preserved, but are ignored.
Per-model meter selection is retired; an explicitly configured `defaultMeter`
is preserved. A quota recommendation is not proof of model entitlement, remote
acceptance, or reserved allowance. See [the design and migration notes](plans/model-independent-routing.md).

## Errors and recovery

Errors have fixed `routing_*` codes. `routing_not_set_up` means HotPl8's policy
has no Codex account, because none was added or every one was parked: T3 is told
"HotPl8 has no Codex account. Add one with `hotpl8 setup`.", the session is not
started on any other sign-in, and nothing is recorded in `events.jsonl` or on the
bridge's error output, since T3 asks at every start and nothing has failed. A
disabled account is still an account. `routing_stale` means refresh the collector;
`routing_unavailable` means no validated eligible account was found. When the
usage margin alone holds every account, and each could be read, the message also
says so: `Held by the usage buffer: 4% weekly left, 5% buffer.`, with what can be
done, and `error.data.hotpl8` carries the same as `version`, `reason`
(`usage_buffer`), `reserve`, `emergency` and `windows` (`window`, `leftPercent`,
`bufferPercent`). It holds percentages only. Any other cause, and an older
HotPl8, leaves the code alone. The turn is not queued or sent again. A client
that shows its own text for a failed turn, as T3 Code currently may, hides this
message; `hotpl8 status` shows the same hold.

`routing_binding_changed` requires rechecking enrollment;
`routing_refresh_failed` requires native authentication inspection;
`routing_monitor_only`, `routing_switching_disabled`, `routing_automation_paused`
and `routing_selection_held` explain suppressed autonomous rollover;
`routing_state_changed` means controls changed during validation and selection must
be prepared again. These codes never authorize replaying an admitted turn.
Older loaded bridges can still report `routing_model_unknown`, `routing_model_changed`
or `routing_busy`. Model-map errors require adopting the updated bridge, not
registering each new model. Check component delivery/running revisions and reopen
the provider after active work finishes. Older bridges can reject active follow-ups.
Check their running revision; this implementation removes that blanket rejection.
`routing_observation_failed` means the collector subscription failed. Native quota
notifications remain an additional wakeup. See the
[rollover design and evidence](plans/t3-active-turn-admission.md).
`routing_account_busy` means other readers held the account lock until the
admission deadline; `routing_validation_timeout` means that deadline expired
for another reason.
`routing_account_change_deferred` means a new admission requires a different
account while other work still uses this process. Complete that work before
retrying the new admission. Active follow-ups still pass through normally.
See the [native network-permission repair](plans/codex-network-revocation.md).
Provider metadata connection uses the bounded observation reuse described in
[the connection contract](plans/t3-provider-connection.md). A missing or changed
receipt falls back to full validation; backend delays and cold starts can still
exceed the host provider-probe deadline.
New chat and helper inference admissions have 30 seconds for validation in all. A native
read may take the 12 seconds the collector allows it, so a machine slow enough
to stretch every read does not make every account look unavailable. A busy
account is waited on for 6.5 seconds at a time and tried again until the
deadline. An account whose read timed out is read once more in the time left when
no other account can serve; any other failed read is final for that request.
The bridge allows the broker 40 seconds including its own startup.
See [admission under load](plans/t3-admission-under-load.md).
A collector's cached `home_busy`
reading can be reconsidered only while its retained quota is fresh, and always
requires successful native validation before admission. Same-account token
refresh retains its shorter wait and pinned identity.
These failures occur before inference. The broker records only the time and
fixed failure code in HotPl8's bounded `events.jsonl`, never credentials or paths.
See the [concurrent admission repair](plans/t3-concurrent-admission.md).

An account can still run out after admission: reserve headroom cannot cover every
in-flight request, observation delay, explicit hold or exhausted-all condition.
Unsuccessful background selection reports a fixed diagnostic and preserves native
work. One skipped because the account lock was held, or abandoned for a new
admission, is neither reported nor recorded: the next wakeup repeats it.
The original native failure, if one occurs, is shown once;
the bridge never replays a partially executed prompt or duplicates tool effects.
The next user turn performs a fresh selection, and so does an automatic continue,
which is a new turn and not a replay. A continue that needs a different account
while other work uses the process is held without a diagnostic. When that work
has ended, the waiter decides again whether it is still to be sent.
`routing_continue_failed` means the turn could not be
started for any other reason; that one is not retried and the next user turn
works as usual.
Unknown/unsupported protocol or command options fail closed, including non-stdio
app-server transports.

T3 Code 0.0.46 and later can resume limited conversations itself
(`autoResumeLimitedThreads`). Turn that off so one continue is sent, not two. T3
closes idle conversations after 30 minutes, so a continue can only arrive inside
that window.

The dashboard's NEXT LAUNCH remains a collector recommendation, not an assertion
that every open T3 session changed accounts. `setup-t3.ps1 -Operation doctor` checks
the installed connection offline; it does not authenticate or send prompts.

## Qualification

Offline suites exercise production routing and protocol code, a compiled fake
Codex process, the actual launcher/broker pipes, argument escaping, settings
installation/removal and token redaction. Run:

```powershell
cargo test --locked --manifest-path native/Cargo.toml route::
node --test tests/test-t3-codex.mjs
powershell -NoProfile -ExecutionPolicy Bypass -File tests/test-t3-routing.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/test-t3-migration.ps1
python tests/test_delivery.py
```

Native qualification on 2026-09-19 used T3 0.0.42's installed launch contract and
Codex CLI 0.155.1. External login, account/quota/model reads, a minimal read-only
turn, a resumed turn, structured-output exec and a forced canonical-account
refresh succeeded. A live test seeded an idle app-server with the exhausted
account, then used the production broker for turn admission: the native account
changed and the turn succeeded. The shared authentication file remained
unchanged. This does not establish a multi-day refresh soak, two healthy accounts
alternating successful inference, all future T3/Codex versions or other platforms.
On 2026-09-20, isolated native HTTP and WebSocket probes on 0.155.1 also passed
same-turn A-to-B model-request adoption through the production dispatcher, with
an active follow-up and one tool execution. WebSocket continuation state was
cleared across accounts. These synthetic-account tests do not establish real
billing or exhaustive child/retry races. The linked rollover design records
reproduction steps and the remaining experimental promotion boundaries.

See the [implementation plan](plans/t3-codex-integration.md),
[compatibility](compatibility.md) and the
[official Codex app-server contract](https://learn.chatgpt.com/docs/app-server).
