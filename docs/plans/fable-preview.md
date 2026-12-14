# Comparing Fable allowances

## Problem

An account with weekly room can have no Fable allowance left. Requiring
Fable on every request would discard useful capacity for other models.
The share of a week that Fable can consume is unknown, so a combined
percentage would also give a misleading answer.

## Behavior

The dashboard gives each balance its own scale within the weekly row.
Text output retains the numbers. A missing reading after an observed
Fable limit stays unknown on the same subscription. A different
subscription assigned to that slot starts with no such expectation.
Time alone never restores a Fable balance.

The comparison in `explain` and JSON status is for a hypothetical new
conversation. It recomputes from cached observations with the reader's
clock. It leaves the machine-wide choice, Codex meter, pooled capacity
and continue logic unchanged. No background task or model request is needed.

## Mechanism

For each Claude provider, use a copy of the policy with Fable added to
the required windows for this question only. Verify fresh readings, unique
subscription identity and reset times. Run the shared selection rule with
observe intent. The additional window needs a positive balance. An explicitly
configured window keeps its existing floor. Within equivalent ordinary
tiers, compare remaining Fable percentages before the usual ordering.
Critical mode keeps its own ranking. A valid prior binding stays eligible
for reuse in simulations. No binding is created or inferred from the login.

For a confirmed exhaustion, the next check takes the latest blocking reset
for each candidate, then the earliest of those times. Stale or missing
evidence cannot establish that everyone has run out. A percentage is a
fraction of that subscription's allowance, with no guarantee of request count.

## Boundaries and verification

The preview has no authority to transfer a conversation. On Windows,
cswap 0.26.0 refuses shared conversation history and refuses an isolated
session on the active default login. Moving a running conversation would
require a supported host boundary with verified identity, renewal, history
and resume behavior. The dashboard shows no live routing arrow.

Rust tests exercise fractional, expired, conflicting and missing readings,
ties, holds, reserves, identity changes, motion and opt-in history. The
[observation scenario](../../tests/fixtures/fable-preview.json) compares
two monitor-only collector wakes on fictional subscriptions, the resulting
choice, and a later stale reading. Existing snapshots need no migration.
