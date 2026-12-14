# Command reference

The `hotpl8` commands and what each does, from the cached dashboard to account enrollment and Codex launches. The controls are explained in [account operations](operations.md).

| Command | Behavior |
|---|---|
| `hotpl8` / `watch` | Show cached dashboard; no quota calls or prompts. |
| `status` | Print cached readings; warn when the snapshot is stale. |
| `status -AsJson` | Local structured snapshot; may contain private labels. |
| `auto ["prompt"]` | Start a new Claude Code or Codex session in this directory using the selected provider's defaults. |
| `auto -DryRun [-AsJson] [-ExcludeProvider ID]` | Read a cached recommendation without launching either CLI. |
| `resets [-AsJson]` | Show [banked resets](#banked-resets) by account, including known expiration dates. Reads the cache. |
| `refresh` | Collect quotas without switching, warming, or recovery prompts. Fail if collection is incomplete. |
| `tick` | Collect and apply actions explicitly allowed by policy; monitoring mode still prevents actions. |
| `doctor -AsJson` | Redacted offline diagnostics. Missing/invalid policy returns nonzero. |
| `version` / `help` | Print installed version / command summary. |
| `renew` | [Sign in again](onboarding.md#sign-in-again-when-a-claude-sign-in-ends) to Claude accounts due within a week or needing sign-in. Use `-Slot 2` for one or `-All` for all enrolled accounts. If the active account's status conflicts with Claude Code, check `/usage` there before using `/login`. |
| `enroll -Slot main -AccountHome PATH` | Enroll a signed-in native Codex home; optional `-Label`. Available in current source; rc.1 uses setup-codex.ps1. |
| `init` | Create the default policy (automatic switching and continue on, warming off) without overwriting existing configuration. |
| `continue` | Show whether [automatic continue](plans/automatic-continue.md) is on and whether Claude's hook is present; changes nothing. |
| `continue -Operation disable` / `enable` | Turn automatic continue off or on; the policy setting and Claude's hook change together. |
| `codex -Slot main` | Validate native login and launch in that home. Does not guarantee quota. |
| `codex -Model NATIVE_MODEL` | Select an eligible account and pass the model unchanged to native Codex. |
| `codex -Slot main resume` | Resume within the home that owns the conversation. |

All commands accept `-StateDirectory PATH`. Codex native arguments follow its command; use native Codex directly for authentication/configuration/remote/admin commands HotPl8 cannot validate. HotPl8's JSON-output option is `-AsJson`, intentionally distinct from native Codex `--json`.

Omitting `-Model` leaves model selection to native Codex. Account selection uses
the configured `codex.defaultMeter`; no model registration is needed. Native
model availability remains an account/provider decision.

Q, Escape, and Ctrl+C exit the dashboard. Space **freezes the view**, not the collector or automation. Arrow/Page/Home/End keys scroll. Set `NO_COLOR=1` for uncolored output. Piped dashboard output prints once and exits.

## Banked resets

The **Resets** count beside an account tells you how many one-time resets you can save for later. The countdown alongside each usage bar still shows its scheduled refill. A missing balance means unknown. Neither a low percentage nor a switch can spend a reset, and the balance never changes account ranking.

Beside the count, `exp 2h` means the earliest known saved reset expires in about two hours. The dashboard rounds down to whole days, hours or minutes and shows `<1m` in the last minute. The reset count turns amber with less than a day left. On narrow screens, `2R exp 2h` means two resets with the first known expiry in about two hours. If no expiry is known, only the balance appears. Use `hotpl8 resets` for individual dates. The countdown uses cached data and makes no extra requests.

### Codex

**Experimental.** Balance detection and redemption have been tested with a simulated provider. Live behavior may vary by CLI version and subscription.

Run `hotpl8 refresh` to collect current usage, then `hotpl8 resets` to see all accounts or `hotpl8 resets -Slot work` to inspect one Codex slot. The count comes from Codex. The provider can return fewer individual offers than the count, or just a count. Check `/usage` in Codex or [Usage settings](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex) for any offers without a reference.

To spend **one** banked reset, substitute the slot and reference you just checked. This is a manual action, including in monitor mode.

```powershell
hotpl8 resets -Slot work -Redeem REFERENCE -Yes
hotpl8 refresh
```

HotPl8 checks the signed-in account and the selected offer again before sending one request to Codex. It never buys a reset. Codex determines eligibility and the windows covered. Check the updated reset times after redemption. The dashboard keeps its previous observation until collection runs.

For scripts, add `-AsJson`. Check `outcome` for `reset`, `alreadyRedeemed`, `nothingToReset` or `noCredit`. Only `reset` indicates a newly spent reset. If a request fails with an unknown outcome, check Codex Usage and refresh before taking further action. Never choose a different reference as a retry.

### Claude and Fable

Run `hotpl8 resets -Provider claude -OpenUsage` to open [Claude Usage](https://claude.ai/settings/usage). Check the account in your browser. The browser may be signed in to a different subscription. Claude requires confirmation in its own interface. [Anthropic explains which limits each offer restores](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset).

Record what you see, using the slot number from the dashboard. For example, to record two Fable resets with the same expiration, then update the count after using one, run the corresponding command below.

```powershell
hotpl8 resets -Provider claude -Slot 1 -Kind fable -SetCount 2 -ExpiresAt 2027-03-01T18:00:00Z
hotpl8 resets -Provider claude -Slot 1 -Kind fable -SetCount 1 -ExpiresAt 2027-03-01T18:00:00Z
```

Each command replaces the local count and optional expiry for one kind (`fable`, `5h`, `weekly` or `full`). Use `-SetCount 0` to clear a count. Use a timestamp with a time zone. Omit `-ExpiresAt` if the expiration is unknown. Each kind supports one shared expiry, after which its count falls to zero. These notes follow the subscription and stay labeled **manual**. Update them whenever the balance changes on Claude.

An optional external browser check can supply all four counts together. HotPl8 labels those notes **browser**. The time of the balance check is `credits[].recordedAt` in `hotpl8 resets -AsJson`. A fresh quota reading alone does not update the saved balance. HotPl8 does not launch a browser or schedule these checks by default.

## Automation and diagnostics

To suspend all automatic actions, set policy mode to monitor. The legacy hold.json lease suppresses switching only, expires automatically, and does not stop warming or probing. Never interpret a hold as a general automation pause.

Doctor prints setup and dependency guidance in human mode. With an enrolled account it also prints one line for automatic continue: on or off, whether Claude's hook is present, and when a continue was last sent. Its `-AsJson` fields and exit status retain the existing contract: exit zero means the policy is valid, not that native login or every quota reading is healthy. The dashboard is a cached view; its timestamp describes the last collection. Use refresh for a new reading or opt into scheduled collection.

## Auto routing

```powershell
hotpl8 auto
hotpl8 auto "Find the failing test"
hotpl8 auto -DryRun -AsJson
hotpl8 auto -DryRun -AsJson -ExcludeProvider claude
```

Each configured provider nominates an account under existing policy, including freshness, holds and margins. Claude participates only when the selected account is already active. A new Codex session has no previous account, so an active selection hold rules out Codex. Auto compares work accounts before reserves, normal before critical, then higher estimated available percentage. Ties go to the first provider ID in alphabetical order.

The percentage applies the dashboard's **Available now** calculation to the selected account alone. Weekly and model limits can cap the current window. Equal percentages across providers can represent different amounts of work. A recommendation reserves no quota.

JSON includes `provider`, `family`, `slot`, `availablePercent`, `reason`, `automationPaused` and `monitorOnly`. With no eligible account, a JSON dry run succeeds with a null provider and reason `no_eligible_account`. An invalid policy or missing snapshot exits nonzero. Automated callers should honor the pause and monitor flags. A dry run can exclude a provider that just failed while its cached usage still looks healthy.

An explicit launch validates the selected Codex account through the ordinary automatic launcher or checks the native Claude subscription login against the active account. A changed account stops the launch. Auto never switches the global Claude login, resumes a thread or resends a prompt. It accepts one optional prompt and passes through the CLI's exit code. Use the provider-specific command for native options or resume.

## Account operations

The 0.2 source candidate adds `setup [-Interactive]`, `accounts`, `park`/`unpark`, `explain`, `capabilities`, `pause`/`resume`, `history`, `tray`, `update-check` and `update`. See [commands and operational semantics](operations.md) and [verified updates](upgrading.md). These are not present in the older downloadable preview.

## Provider overview

The title bar states whether HotPl8 will switch accounts on its own (`auto-switch on`, `off`, `paused` or `held`, as the collector last applied it) and shows `warming on` only when warming runs. The dashboard opens with one **Available now** bar per provider; account problems appear on each account's own row. Solid fill estimates usable allowance across current limits; the patterned extension shows the first positive refill within 24 hours, with its countdown on the right. A refill further out appears as text without a pattern. Weekly remaining is supporting text; Spark is excluded. Arrow/Page keys scroll account details below the fixed overview; Home/End select the first/last detail page. Space freezes the view only. Resize to at least 48 columns and 15 rows. [Meaning, estimates, unknown readings and reserves](provider-overview.md).

### Fable allowance

When Claude reports a Fable limit, the thin purple line along the bottom
of the 7d bar shows how much of **that allowance** remains. The solid fill
still shows the week. For example, 46% of the week and 77% of Fable can
remain at the same time. Both constrain Fable work. Neither adds to the
other. A different reset appears in the expanded account details.

The number stays visible in narrow and plain displays. `Fable ?` means
HotPl8 needs a fresh, unambiguous reading. `Fable 0%` means confirmed
exhaustion. Open `hotpl8 explain` for a read-only account comparison.
The proposed Fable account can differ from the active login. This preview
cannot move a conversation, change a model or send a prompt.

## Capacity and mascot commands

`hotpl8 nyan` runs the same passive dashboard with Laffy flying across the top on a rainbow trail. `-ReducedMotion` and `-NoColor` also work with the standard dashboard. `hotpl8 accounts -Operation capacity` configures a subscription profile and relative window capacities; see [capacity and critical mode](capacity.md).

## Agents and MCP

`hotpl8 agent` accepts one v1 JSON request from stdin or `-RequestJson`. `hotpl8 mcp` serves local cached read tools; `-AllowAgentPause` enables independent pause leases. See [agent API](agent-api.md). These commands do not collect quota or launch work.
