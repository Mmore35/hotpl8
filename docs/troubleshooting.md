# Troubleshooting

What to check when readings become unavailable, a Claude reading drops, or Codex quota disappears. Start with `hotpl8 doctor -AsJson`, which is offline and redacted.

## Readings become unavailable while the dashboard is open

Run `hotpl8 explain` and inspect the sanitized local `events.jsonl`. `state_io_failed` with a known state filename means local persistence failed; it does not mean the provider rejected your login. Windows replacement error 1175 can occur during replacement's delete phase. The shared writer retries safe contention for up to one second, retaining complete old data on failure. Persistent required-state failures retry on the next scheduler minute; network/provider failures keep their own backoff.

A `claude_observation_unavailable` or `codex_observation_unavailable` event names each account the wake could not read, and why, in its `detail`: `slot 2: authRequired` for a Claude slot, the account ID for a Codex one. `stale` means the account answered nothing new, `unregistered` that cswap does not know the slot, and `unknown` that the reason was not one of HotPl8's own codes.

The dashboard distinguishes local write failure from native observation failure and retains old account details without treating them as current launch permission. A failure for one provider does not mark the other provider unhealthy. A locked legacy `status.js` or `status.txt` mirror cannot invalidate a successfully published `status.json`.

Update the installed collector as well as the preview code, then reopen the dashboard to load reader changes. A passive preview alone cannot repair the collector. Do not delete account homes or sign in again merely because a local state write failed. If failures continue after updating, retain the sanitized error code, state filename and timestamp for diagnosis. Avoid attaching credentials or unredacted provider output.

Start with `hotpl8 doctor -AsJson`. It is offline and redacted. Run `hotpl8 refresh` when you explicitly want fresh provider reads.

| Symptom | Next step |
|---|---|
| No policy | Run init in the intended state directory; enroll accounts. |
| Missing cswap/Codex | Install the relevant native dependency; verify PATH in a new terminal. |
| No accounts | Complete native login and explicit enrollment. |
| An account stopped being paid for, or has been unreadable for a week | Run `hotpl8 park`; see [canceled and unreadable accounts](operations.md#canceled-and-unreadable-accounts). |
| Stale reading | Check the collector task in Task Scheduler and local events.jsonl. Offline/sleep periods do not imply refreshed quota. The Windows task runs only while its user is signed in, so after an unattended restart (a Windows update, for one) collection stops until someone signs in. |
| A Claude plan reads `unavailable`, or an account `INCOMPLETE` | One ask for the plan can fail. `claude-plans.json` keeps that answer until its `nextAttemptAt`, 15 minutes later, and a plan detected before is carried as `lastDetected` for a week. Wait for the next ask, or run `python src/providers/claude_plan.py SLOT` (a real ask) before suspecting the account. |
| Collector busy | Another collector/setup holds the state lock. Wait; do not delete live lock files. |
| Authentication required | Use the native provider login/recovery flow. Do not copy another home's token. |
| Unknown quota meter/constraint | Inspect native quota and the configured account basis; unknown evidence is not unlimited. |
| `routing_model_unknown` | An older loaded T3 bridge still requires model registration. Check component delivery/running revisions and reopen the provider after active work finishes. |
| Native model unavailable | Inspect native model availability for that account; HotPl8 forwards the native error without substituting or replaying work. |
| Failed refresh | Nonzero exit means incomplete collection. Review fixed event codes; the previous cache is not fresh evidence. |
| Hook absent | Review/trust the exact SessionStart handler in native Codex /hooks. |
| Installation refuses directory | Choose an empty per-user directory; the installer refuses unrelated files and junctions. |
| First installation failed | Fix the reported problem and rerun the same installer command. Its ownership marker permits retry while preserving state; do not delete your policy or native accounts. |

Events rotate at 256 KiB to one backup. State, labels, native homes, quota observations, and credential-generation logs are private. Share redacted doctor output rather than a ZIP of the installation. See [SECURITY.md](../SECURITY.md) for sensitive reports.

## Claude intermittently drops a reading

Claude's adapter schedules idle usage reads about ten minutes apart, with jitter. HotPl8 observes that adapter each minute; the adapter still owns API polling, locks and rate-limit backoff. Older HotPl8 builds added another five-minute cache delay, which could push a healthy reading past the fifteen-minute freshness cutoff. Update both the source preview and the installed collector to obtain this fix. Older manually configured five-minute tasks must also use a one-minute interval; keep one collector for each state directory. The supported installer already uses that interval.

If a reading still expires, account details show its age and the overview identifies incomplete coverage. Enrollment is retained. The adapter is still observed each minute, so the next reading it has is shown within a minute. Older HotPl8 builds waited five to thirty minutes instead and showed every account as `RETRYING LATER` meanwhile; with one account that happened each time its only reading passed fifteen minutes. `RETRYING LATER` now means the adapter itself gave no answer: it was missing, ran out of time, failed, or printed what could not be read. Check `hotpl8 explain` for provider failures and `hotpl8 doctor` for a missing or stalled scheduler. Provider throttling, offline machines and expired authorization can still prevent fresh readings; HotPl8 must not turn those into a full balance or select stale accounts. Re-login is needed only when native account status indicates an authentication problem.

On Windows, older dashboard readers can temporarily prevent the collector from replacing its state files. Update the collector **and restart open dashboards** to load the reader fix. Readers now allow atomic replacement; the writer briefly retries sharing violations while preserving the previous complete file. Persistent locks still fail visibly. Collector failure events include a safe category, source filename/line and, for recognized state files, `stateFile` and numeric `ioCode`; they never include native error messages or account paths. A state-file lock is not an authentication failure.

## Codex quota disappeared after a collection error

Update to a build containing the sparse-cache recovery fix. Failed collection retains old account evidence as unavailable and clears recommendations. During backoff, skipped wakes do not extend the deadline. `failureStage` and `failureCode` in provider status distinguish safe error categories; native error messages are not exported. A successful quota read and unsupported warming are separate conditions. A secondary unknown meter does not invalidate the selected meter.
