# Account operations

Day-to-day control of enrolled accounts: rename, reserve, disable, park, pause, automatic continue, work hours, warming receipts, weekly pace, the Windows tray and Claude sign-in expiry.

![Fictional accounts showing collector health, weekly pace, an unconfirmed warm receipt and work-hour blocking](assets/operations.png)

These commands are in the 0.2 source candidate. The older downloadable preview does not contain them. Start with `hotpl8 setup`, optionally `hotpl8 setup -Interactive`. Setup preserves an existing policy and uses native sign-in. The one setting it can change is warming, and only when you answer `y` to its question. Claude enrollment uses an existing cswap account number:

```powershell
hotpl8 enroll -Provider claude -Slot 1 -Label Everyday
hotpl8 enroll -Slot main -AccountHome C:\Accounts\main -Label Work
hotpl8 refresh
hotpl8 explain
```

Native account directories must already be independently signed in. Codex enrollment checks existing homes for duplicate subscriptions before saving. Failed verification or cancellation preserves existing policy. `hotpl8 capabilities -AsJson` distinguishes installed tools, enrolled accounts, fresh quota evidence and experimental capabilities. It is an offline report; an installed CLI is not proof of authentication.

## Fable preview

`hotpl8 status` shows remaining Fable allowance next to weekly usage.
`hotpl8 explain` lists the hypothetical choice and each account's
eligibility. The JSON forms expose `scopePreviews.<provider>.Fable`
when applicable. The slot is null if no candidate qualifies and
`actionPermitted` is always false. A reset shown for an unavailable
choice is the earliest expected recheck, subject to a new observation.

Among eligible accounts in the same tier, the preview prefers the higher
Fable percentage and breaks ties with the ordinary policy. Percentages
compare fractions of each plan and cannot predict a number of requests.
Explicit `claudeModels` constraints still apply to every model. A Fable
reading by itself never enables that setting. Claude continues using the
machine login. Codex keeps its existing default meter.

## Account controls and pause

```powershell
hotpl8 accounts
hotpl8 accounts -Provider claude -Slot 1 -Operation rename -Label Everyday
hotpl8 accounts -Slot main -Operation reserve
hotpl8 accounts -Slot main -Operation work
hotpl8 accounts -Slot main -Operation disable
hotpl8 accounts -Slot main -Operation enable
hotpl8 park
hotpl8 unpark
hotpl8 pause -Minutes 120
hotpl8 resume
```

Disabled accounts cannot be selected; explicit Codex launch also rejects them. Disabled Codex homes are not polled. Claude inventory is one upstream call, but disabled slots cannot authorize switches, warming or probes. Reserve status changes priority and weekly floors; it does not disable the account. Changes validate the complete policy, reject concurrent edits, save `policy.previous.json`, and atomically replace policy. Cached decisions update on the next collection; native launch rechecks policy immediately.

Pause persists across restarts and suppresses automatic switching, warming and recovery probes. Quota collection and deliberate Codex launches continue. Dashboard Space only freezes the view. Existing hold leases suppress switches separately; they do not mean warming is paused.

## Automatic continue

```powershell
hotpl8 continue
hotpl8 continue -Operation disable
hotpl8 continue -Operation enable
```

When a hosted conversation stops on a usage limit, HotPl8 sends it one `Automated message: continue.` as soon as a usable account is in place. This is on whenever the policy is not in monitor mode and `automation.continue` is not `false`. For Claude the collector keeps one `StopFailure` entry in Claude's user settings in step with that setting; `disable` removes it at once. While automation is paused a waiting conversation keeps waiting and continues when the pause ends. `hotpl8 doctor` reports the setting, the hook and the last continue in one line. The events are `continue_sent`, `continue_skipped` and `continue_hook_failed`. [Behavior and limits](plans/automatic-continue.md).

## Canceled and unreadable accounts

A subscription you stopped paying for keeps failing collection, leaves the provider total incomplete and keeps a share of the warming schedule. Park it:

```text
> hotpl8 park
  Old plan    no reading for 36 days (last: Aug 26)
  Claude refuses sign-in without a Pro, Max or Ultra plan, so an account you cannot sign back into is canceled.
Park 1 account? It disappears from HotPl8 until you unpark it. [Y/n]

Parked Old plan. Still enrolled: Everyday, Spare.
Undo: hotpl8 unpark -Provider claude -Slot 2
```

`hotpl8 park` reads only the cached snapshot and asks once for everything it found. It offers two kinds of account:

| Reason | Evidence |
|---|---|
| no reading for N days | The native sign-in has failed for at least a week. Claude refuses sign-in to an account without a paid plan, so for Claude this is how a cancellation looks. A Codex account in this state may only be signed out. |
| plan ended | A current Codex reading reports the `free` plan. |

The Claude login in use and accounts you disabled are never offered. With redirected input and no `-Yes`, the command lists what it found and changes nothing. `-AsJson` returns the candidates without acting. `hotpl8 park -Provider ID -Slot SLOT` parks one account directly. `hotpl8 doctor` names the same candidates, and the dashboard names the account when the only unavailable accounts are week-long failures; other account problems appear on the account's own row.

A parked account is removed from policy, so collection, the overview, selection and the warming schedule continue as if it were never enrolled; the remaining accounts share the schedule. Its label, order, reserve and disabled flags, weight, capacity estimate, warming exclusion and Codex home are kept in `parked.json` beside the policy. Native homes, credentials and history are untouched. `hotpl8 accounts` still lists parked accounts.

`hotpl8 unpark` lists parked accounts and restores the one you choose. A Claude account that still needs sign-in asks before returning unreadable; a Codex home must read successfully. Signing a parked account in again through `hotpl8 add` or `hotpl8 enroll` restores its saved settings too, even under a new slot name. When the Claude inventory reads a parked account again, the dashboard says so.

| Operation | Collection and errors | Shown | Schedule | Comes back with its settings |
|---|---|---|---|---|
| `disable` | stopped | yes, as DISABLED | keeps its share | yes, `enable` |
| `park` | stopped | no | shared by the rest | yes, `unpark` or a new sign-in |
| `remove` | stopped | no | shared by the rest | no |

Codex records each plan change per account in `codex-state.json` (`previousPlanType`, `planChangedAt`). Plan names are shown as reported; a value HotPl8 cannot recognise as a plan name is shown as unknown.

## Work hours and bounded attempts

Policy version 2 adds:

```json
{
  "automation": {
    "schedule": { "days": [1, 2, 3, 4, 5], "start": "09:00", "end": "18:00" },
    "dailyAttemptLimit": 12,
    "warmExcluded": ["claude:2", "codex:personal"]
  },
  "historyEnabled": false,
  "notificationsEnabled": false,
  "claudeModels": []
}
```

This is a fragment to merge into a complete policy with `schemaVersion: 2` and an explicit mode. Existing version-1 policies remain supported. New installations start in automate mode with switching and automatic continue on; warming, recovery probes, history and notifications stay off. Account commands preserve the policy version unless a requested setting requires migration, without enabling actions. Older releases reject version 2; rollback checks reader compatibility before replacing files.

Days use Sunday=0 through Saturday=6. Start is inclusive, end exclusive. Overnight intervals belong to their starting day; equal start/end allows no prompts. Omit the schedule for all hours. The default time zone is local; optional `timeZone` uses an ID supported by the host PowerShell runtime. Check that ID again when moving policy between Windows and Mac. Local daylight-saving transitions follow the runtime time-zone database.

The daily limit counts actual dispatch attempts per provider and slot on the UTC date, including failures and recovery probes. The default is 12; allowed range is 1–100. It complements existing cooldowns and phase rules. Work hours and exclusions limit prompts, while switching has its own policy and pause controls. Monitoring never spends an attempt budget.

## Warming and collection evidence

The warm receipt records `requested` before dispatch, `sent` after process success, or `failed`. A later fresh observation of the same account and a plausible five-hour reset can promote it to `observed-active`. That describes the observed window, not proof that the warm request caused it. No observed transition after 15 minutes becomes `unconfirmed`; there is no timer-based assumed success. Pending receipts suppress duplicate requests through their bounded five-hour expiry, including across crashes. A changed account invalidates the receipt. Verification uses normal collection; it sends no extra prompt.

Collector state records start, completion, due times and failures. The dashboard and tray read it separately from the last completed snapshot, so a stalled collector stays visible. Scheduled polls share a single collector lock and persisted due times. Failure backoff grows from five to thirty minutes; manual refresh does not bypass it. It is for a provider that gave no answer. A Claude adapter that answered is observed again at the next wake, whatever it said of its accounts. A healthy manual refresh can collect immediately. One unavailable provider does not prevent the other from publishing. Cached quota keeps its original observation time and never becomes fresh just because a new snapshot was written.

`hotpl8 explain` shows the actual recorded selection reasons and warns when old. `status -AsJson` includes per-account evidence, collector state, bounded recent actions and read-only `shadow` decisions. Snapshots are private local data, not a redacted support export; use `doctor -AsJson` for that.

## Pace, model constraints and alternative ordering

Weekly pace compares usage with elapsed time in an observed seven-day window. The cycle-average time-to-limit is an estimate, not a promised amount of remaining work. Zero usage, an expired/unconfirmed reset, stale readings, or less than a day of weekly evidence produce no forecast. With `historyEnabled: true`, separated samples from the same window can also provide a recent-rate estimate. History stays local, with at most 4,096 samples per provider store over 14 days and one sample per stream per 30 minutes. Canonical providers share the original store; registered aliases use their own namespaces. `hotpl8 history` reports aggregate and per-store counts without counting the shared store twice; `hotpl8 history -Operation clear` deletes samples in configured provider stores. Residual history belonging only to unregistered providers is retained. Disable history to stop future recording. The pre-existing bounded Codex observation audit log is separate.

Set `claudeModels` to exact scoped quota names reported by your installed cswap contract. Every requested scope must be present, have a future reset, and meet the slot's weekly floor. Missing or exhausted scoped quotas block eligibility; unrelated headroom cannot substitute for them. Scopes remain visible without configuration but do not silently choose your intended model. Codex selects accounts using its configured `defaultMeter` independently of the requested model. Legacy `modelMeters` objects are ignored; native Codex owns model availability.

The default remains `soonest-reset`. Two opt-in `order` values work within the existing work/reserve and degraded-quota tiers:

| Order | Objective |
|---|---|
| `weekly-expiry` | Prefer the earliest trusted weekly reset. Unknown anchors sort last. |
| `balanced` | Prefer weekly allowance per remaining five-hour interval, capped by current short-window headroom. |

They are experimental strategies, with no claim of measured savings. Each collection records shadow choices using production selectors. For multi-snapshot comparison, save an array of status snapshots outside the repo and run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\replay.ps1 -Trace C:\Private\trace.json -PolicyPath C:\Private\policy.json
```

Use the policy that produced the trace, apart from the ordering being compared. Replay preserves freshness, scoped blocks, reserves, holds and hysteresis. It reports selections, switch counts, unavailable decisions and reserve selections. It cannot infer counterfactual quota savings: changing accounts changes subsequent usage. Keep the baseline until prospective native testing supports another choice.

## Optional Windows tray

Run `hotpl8 tray` in a Windows desktop session. It shows account details from the same cache, opens the terminal dashboard, and exposes deliberate pause/resume commands. What it shows and what it may announce is worked out by the compiled program, asked once every five seconds; the window holds none of those rules, and shows `view unavailable` when the program refuses the state. It owns no provider process or collector. Quit removes the icon; scheduled collection continues. A per-state mutex prevents two tray consumers from duplicating notifications. `hotpl8 tray -Once` prints that view as JSON without opening a window.

Notifications require `notificationsEnabled: true` and follow work hours. They cover sustained collector failure, no eligible account, native sign-in needs, a Claude sign-in within a week of its end, a fresh depletion estimate and, when asked for, [a week about to go unused](#a-week-about-to-go-unused). The same alerts can [reach you away from the PC](#alerts-away-from-the-pc). Transition state persists across restarts and ignores harmless reset drift. Routine polls and warm successes do not notify. Windows may suppress balloons under system notification settings. This companion is optional, is not installed at startup, and has not yet completed an interactive desktop/idle-resource qualification pass. Native Mac delivery belongs to the [Mac handoff](plans/macos-handoff.md).

A Claude sign-in has a fixed end, about a month after a person signed in. Renewal replaces the token and leaves that date alone, so daily use does not extend it, and only signing in again sets a new one. In every mode, HotPl8 reads `refreshTokenExpiresAt` from the live credentials in Claude Code's folder (`CLAUDE_CONFIG_DIR` when set, else `.claude` in the home) for the active account and from cswap's stored copy for the others, and publishes it as `signInEndsAt`. Within a week of that date the status line, dashboard and tray name the account and `hotpl8 renew` ([sign in again](onboarding.md#sign-in-again-when-a-claude-sign-in-ends)); nothing is held back on account of it, so an account stays usable to its end. Past the date, the account is called for at once and no warm or recovery request is sent through it. HotPl8 cannot move the date. On a Mac the active account has no date: Claude Code renews it in the Keychain, which does not show the date, and a file beside it can be out of date, so `signInEndsAt` is `null` and no warning appears for it. Other accounts there have a date only when cswap keeps their copy in a file.

The dashboard, status command and tray share the [provider overview](provider-overview.md). `status -AsJson` adds `providerOverview` while retaining all per-account fields; `explain -AsJson` also includes it. `remainingPercent` is null with partial coverage; `knownRemainingPercent` and `unknownPercent` use the full enabled membership as their denominator. `computedAt` is the calculation clock, not a quota observation timestamp.

## A week about to go unused

What is left of a weekly allowance is lost when its window resets. `unusedQuotaAlert` says so in time to use it:

```json
{
  "notificationsEnabled": true,
  "unusedQuotaAlert": { "enabled": true, "hours": 6, "percent": 40 }
}
```

An account is named when its week resets within `hours` (1 to 72, 6 unless set) and at least `percent` of it is unused (1 to 100, 40 unless set), once for each account and week. It reads `Slot 1: 62% of this week's quota is unused and is lost at the reset in 5h.` For Claude it is the account's own week, not a model's; for Codex the week of `defaultMeter`, once its start is confirmed. A stale reading and a disabled account say nothing. The alert asks no provider for anything, sends no prompt and changes no choice of account.

## Alerts away from the PC

Set `notifyCommand` to a command line of your own, and the background collector runs it once for each new alert. It needs no tray, so it is also how alerts work on a Mac. HotPl8 contacts nobody itself: where an alert goes is up to your command. Off unless set, and it needs `notificationsEnabled: true` and follows work hours, like the tray.

This sends each alert to a phone through a push service such as [ntfy](https://ntfy.sh), on Windows:

```json
{
  "notificationsEnabled": true,
  "notifyCommand": "curl.exe -fsS -H \"Title: %HOTPL8_TITLE%\" -d \"%HOTPL8_MESSAGE%\" https://ntfy.sh/YOUR-PRIVATE-TOPIC"
}
```

and on a Mac:

```json
{
  "notificationsEnabled": true,
  "notifyCommand": "/usr/bin/curl -fsS -H \"Title: $HOTPL8_TITLE\" -d \"$HOTPL8_MESSAGE\" https://ntfy.sh/YOUR-PRIVATE-TOPIC"
}
```

Anyone who knows an ntfy topic can read it, so choose a name nobody would guess. For more than one line, name a script: `"powershell -NoProfile -ExecutionPolicy Bypass -File C:\\Private\\alert.ps1"`.

The line goes to `cmd.exe` on Windows and `/bin/sh` on a Mac, in your home folder and as you. A scheduled job on a Mac has a short `PATH`, so write programs there by their full path. The command gets the alert twice:

| Variable | In the JSON | Holds |
|---|---|---|
| `HOTPL8_EVENT` | `event` | `weekly-unused`, `weekly-may-run-out`, `sign-in-needed`, `sign-in-ending`, `no-eligible-account` or `collector` |
| `HOTPL8_PROVIDER` | `provider` | The provider's ID, such as `claude`; `none` (JSON `null`) when it is about none |
| `HOTPL8_SLOT` | `slot` | The account's slot, never its label or address; `none` (JSON `null`) when it is about none |
| `HOTPL8_TITLE` | `title` | The heading the tray shows |
| `HOTPL8_MESSAGE` | `message` | The text the tray shows |

The JSON is one line on the command's input, with `schemaVersion` 1 and the time as `at`. On Windows the variables hold a space in place of each of `& | < > ^ "`, which `cmd.exe` would act on; the JSON has them as they are.

An alert is told once while it lasts. One that clears and returns is told again, at most once an hour. The command has 30 seconds; then it is ended with whatever it started. The collection is not over until then, and `hotpl8 pause` or a policy change made meanwhile fails and has to be repeated, so keep the command quick. A command that fails or runs over is recorded in `events.jsonl` as `notify_failed` with its exit status and is not tried again for that alert. It never fails a collection and never stops a switch. The collector cannot report that it has stopped itself: only the tray does that.

To try a command, set the variables in a terminal and run the line there (`cmd.exe` on Windows). Changing `notifyCommand` makes HotPl8 tell the new one whatever is wrong at the next collection. `hotpl8 refresh` never runs it.

The command runs as you, so only an edit of `policy.json` sets it: no HotPl8 command, agent operation or MCP tool sets or shows it. An older release refuses a policy with `unusedQuotaAlert` or `notifyCommand`; take both out before going back to one.

## Critical-budget operation

[Critical mode](capacity.md) is opt-in, uses per-window floors and hysteresis, and persists decisions across collector restarts. Successful collection uses a shorter due time while critical; failed observations retain their retry deadline through skipped wakes. No automatic replay of a failed prompt or migration of an existing Codex session is performed.

## Cooperative agent pauses

Agent jobs may acquire independent expiring pauses through the [agent API](agent-api.md). Effective automation pause combines manual pause state with all active leases. Manual `resume` affects only the manual pause, and reports when other pause state remains. Invalid lease state blocks automation and requires local inspection. Collection continues.

## Registered account operations

Provider arguments are registered IDs from the shipped catalog, not a fixed
Claude/Codex enum. `hotpl8 setup` lists detected native integrations; interactive
setup offers those registrations and existing native homes. Enrollment validates
native account identity and rejects duplicate ownership. Use
`hotpl8 accounts -Provider ID -Slot SLOT -Operation remove` to remove an enrollment
without deleting its native home, credentials, history or conversation data.

The same registry drives collection scheduling, cached views, agent readiness,
MCP discovery and diagnostics. Each provider uses shared decision rules; native
transport and window decoding stay with its reviewed driver. Quota cache state is
namespaced for additional registrations; installation pause/hold controls remain
shared. Read-only operations never create those namespaces or run a provider.

Status distinguishes native launch recommendations from host-session adoption.
A managed T3 bridge can adopt an eligible account at a qualified native request
boundary; that does not make a CLI recommendation proof that every open session
switched. New T3 enrollment uses the ordinary provider entry; a legacy alias may
remain for [gradual manual transition](t3-integration.md).

## Terminal colors

`watch` and `nyan` use the fixed 256-color palette when `TERM_PROGRAM` is
`Apple_Terminal`, including animated frames and the initial screen clear. Other
terminals retain RGB output. This prevents unsupported RGB escape sequences from
corrupting the background and text in Apple Terminal. The artwork and layout are
unchanged; the indexed palette approximates their colors.

Apple Terminal Nyan uses background-colored cells so font leading cannot create
holes in the sprite. It selects 10- or 18-row art when the viewport has room;
smaller windows retain the dashboard without a cropped cat. Windows and other
RGB terminals retain the existing 5- and 9-row half-block art. See the
[live PR preview](delivery.md#live-candidate-dashboard) for interactive review.
