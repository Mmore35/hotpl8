# Configuration reference (policy.json)

The fields of `policy.json`, which controls account order, reserves, switching, warming, automatic continue and critical mode.

Copy the tracked example only for a new installation. The [schema](../policy.schema.json) documents versions 1, 2 and 3. Runtime validation also applies to legacy policy fields before Claude actions.

| Fields | Meaning/default |
|---|---|
| `schemaVersion`, `mode` | 2 for new installations; version 1 remains supported. A new policy uses automate, which permits only the separately enabled actions; monitor turns every action off. |
| `prefer`, `labels` | Selected Claude numeric slots in preference order; empty until explicitly enrolled. |
| `reserve` | Subset of preferred slots kept behind ordinary work slots. |
| `switchEnabled`, `warm`, `probeEnabled` | Independently control switching and inference-based warming/recovery. A new policy has switching on and the other two off. |
| `automation.continue` | [Automatic continue](plans/automatic-continue.md) after a usage limit. On unless set to `false`; needs a mode other than monitor, not `switchEnabled`. |
| `order`, `resetLeadMin` | prefer, soonest-reset, or version-2 weekly-expiry/balanced; 10-minute lead avoids unnecessary switches. |
| `margin5h`, `margin7d`, `margin7dWork`, `hysteresis` | Remaining-percentage floors: 25, 20, 5, and 10. |
| `maxUsageAgeS`, `staleQuarantineS` | Freshness ceiling 900 seconds; stale recovery threshold 21600 seconds. A reading cswap is pacing on purpose, or holding back after a 429 until its next planned read, is not called stale or unavailable until 120 seconds past that read. |
| `warmMin7d`, `warmMin7dWork` | Remaining weekly floors for warming: 20/5. |
| `warmFloorMin`, `warmPhaseWindowMin` | Minimum repeat interval 20 minutes; phase tolerance 15 minutes. |
| `pattern`, `weights`, `warmGroup` | maintain (default), even, synced, or clustered; optional positive weights/group size. |
| `codex.slots` | Explicit id, absolute native home, optional label. Never token contents. |
| `codex.prefer`, `codex.reserve`, `codex.order` | Provider-specific values consumed by the shared decision core. |
| `codex.defaultMeter` | Account quota bucket used for selection, independent of model; normally `codex`. |
| `codex.modelMeters` | Deprecated, ignored compatibility data. No model registration is needed. |
| `codex.margin5h`, `codex.margin7d`, `codex.margin7dWork` | Codex remaining-percentage eligibility floors. `hotpl8 setup` offers to [use the last of an allowance](capacity.md#the-last-of-an-allowance). |

Examples in [examples/](../examples/README.md) show provider combinations using fictional slots. Replace all account homes locally. Empty provider sections are disabled. Invalid/unknown quotas cannot authorize automatic use. Explicit version-2 `claudeModels` constrain selection using reported scoped windows; automatic actions remain experimental.

Existing policies without schemaVersion preserve their legacy switching and probing defaults. Migrate deliberately by adding schemaVersion 2, mode automate, and explicit action booleans matching your intended behavior, or choose monitor to disable all actions. New installers never replace an existing policy. Automatic continue is on for every policy that is not in monitor mode; `hotpl8 continue -Operation disable` turns it off, and for a policy without schemaVersion first writes its current behavior down as version 2.

See [account operations](operations.md) for version-2 schedules, persistent pause, attempt budgets, disabled accounts, scoped eligibility, history, notifications, [the unused-week alert](operations.md#a-week-about-to-go-unused), [your own notify command](operations.md#alerts-away-from-the-pc) and selection replay. Account commands preserve action choices during migration and save a policy backup.

Capacity profiles, critical-mode thresholds and display motion/color preferences are additive version-2 settings. See [capacity configuration](capacity.md) for units, examples and fallback behavior. Existing selection `weights` continue to control warming distribution; they are not capacity estimates.

## Registered providers (policy version 3)

Version 3 moves native provider policy parts into a `providers` map. The keys must
match definitions shipped in `data/providers/`. Mode, action flags, automation
schedule, pause/leases, history, notifications (with `unusedQuotaAlert` and
`notifyCommand`) and display remain shared controls.
Do not mix the map with legacy root Claude fields or `codex`. For example:

```json
{
  "schemaVersion": 3,
  "mode": "monitor",
  "switchEnabled": false,
  "warm": false,
  "probeEnabled": false,
  "providers": {
    "claude": {"prefer": [], "reserve": []},
    "codex": {"slots": [], "prefer": [], "reserve": [], "defaultMeter": "codex"}
  }
}
```

V1/v2 and unversioned policies remain readable without a rewrite. Enrolling a new
registered ID into a legacy installation first prints a migration preview; repeat
with `-MigratePolicy` to accept it. Existing action defaults and missing-value
selection semantics are frozen during migration. Account edits preserve v3 and
unrelated providers. Old readers reject v3 rather than silently dropping accounts.

Registered defaults use preference ordering and a 20% weekly floor unless changed.
Omitting `margin7dWork` inherits `margin7d`; it does not grant a lower work floor.
Warming exclusions use `registered-id:slot` and validate against the driver's slot
format. Unsupported capabilities cannot be enabled through policy. See
[adding a provider](adding-a-provider.md) for native ownership constraints and the
isolated descriptor-only acceptance test.
