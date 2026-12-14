//! The cached, normalized weekly inventory printed above a status. It is
//! not a token or work-hour budget.

use crate::capacity::{fresh_timestamp, provider_capacity, quiet};
use crate::claude::{claude_selection, margin_7d_for, model_block, test_ok, Accounts};
use crate::codex::{codex_eligibility, select_codex_slot};
use crate::contract::resolve_window;
use crate::insights::health;
use crate::observation::claude_observation;
use crate::policy::switching;
use crate::ps::*;
use crate::registry::{configured_providers, provider_driver, provider_in_use, provider_view};
use crate::time::Dto;
use crate::{cat, hash, obj};

/// Test-Hotpl8FutureReset
pub fn future_reset(reset: &V, now: Dto, unix: bool) -> R<bool> {
    let future = catch(|| {
        if reset.is_null() || text_eq(&reset.s()?, "")? {
            return Ok(false);
        }
        let at = if unix { Dto::from_unix_seconds(reset.to_long()?)? } else { Dto::parse(&reset.s()?)? };
        Ok(at.ticks > now.ticks)
    })?;
    Ok(future.unwrap_or(false))
}
/// Test-Hotpl8OverviewPercent
pub(crate) fn overview_percent(value: &V) -> R<bool> {
    Ok(value.is_number() && value.ge_i(0)? && value.le_i(100)?)
}
/// `$list.Count` as PowerShell holds it.
fn count(length: usize) -> R<i32> {
    i32::try_from(length).or_else(|_| unreadable())
}

/// Get-Hotpl8NativeOverview for its one family: the value it files under that name.
/// `in_use` says the policy has an account of the provider (`provider_in_use`).
fn native_overview(snapshot: &V, policy: &V, now: Dto, family: &str, in_use: bool) -> R<V> {
    let claude = family == "claude";
    let part = if claude { policy.clone() } else { policy.g("codex")? };
    let configured = held(if claude {
        filter(&policy.g("prefer")?.arr(), |id| Ok(!id.is_null()))?
    } else {
        pluck(&filter(&part.g("slots")?.arr(), |slot| slot.t())?, "id")?
    })?;
    let disabled = part.g("disabled")?;
    let ids = unique(&filter(&configured, |id| Ok(!id.is_in(&disabled)?))?)?;
    let observations = held(if claude { snapshot.g("slots")?.arr() } else { snapshot.path(&["providers", "codex", "slots"])?.arr() })?;
    // The unified Codex graph is always the main allowance, never Spark.
    let meter = if claude { "overall weekly" } else { "codex" };
    let mut members: Vec<V> = Vec::new();
    // Members that would be eligible on the reading cswap is pacing: said as ready, never selected.
    let mut ready_when_read = false;
    let mut identities = Keys::new();
    let mut claude_accounts = Accounts::default();
    let mut codex_accounts: Vec<V> = Vec::new();
    let mut duplicates = 0i32;
    for id in &ids {
        let matches = filter(&observations, |observation| observation.g(if claude { "slot" } else { "id" })?.eq(id))?;
        let s = if matches.len() == 1 { matches[0].clone() } else { V::Null };
        // Only deduplicate when the snapshot actually supplies identity evidence.
        // Failed legacy reads can share an empty-identity hash; never collapse those.
        let identity = if s.g("streamKey")?.t()? && s.g("status")?.in_s(&["ok", "duplicate_subscription"])? { s.g("streamKey")?.s()? } else { String::new() };
        if !identity.is_empty() {
            if identities.contains(&identity)? {
                duplicates += 1;
                continue;
            }
            identities.insert(&identity)?;
        }
        let mut fresh = s.t()? && s.g("status")?.eq_s("ok")? && fresh_timestamp(&s.g("observedAt")?, now)?;
        let mut remaining = V::Null;
        let mut reason: V = "no_observation".into();
        let mut eligible = false;
        let mut weekly_reset = V::Null;
        if s.t()? {
            reason = if fresh {
                "weekly_unmeasured".into()
            } else if s.g("status")?.ne_s("ok")? {
                s.g("status")?.sv()?
            } else {
                "stale".into()
            };
        }
        // Shown as read while cswap paces it; eligible only when fresh.
        let paced = claude && s.t()? && s.g("status")?.eq_s("ok")? && !s.g("fresh")?.t()? && quiet(&s, now)?;
        if claude {
            fresh = fresh && s.g("fresh")?.t()?;
            let shown = fresh || paced;
            // An elapsed reset we were told about before it happened is a
            // refill, not a broken reading. A cold window reaches the same
            // state by the other route and keeps its own exemption.
            let w7 = resolve_window(&s.g("used7d")?, &s.g("reset7d")?, &s.g("observedAt")?, now, false)?;
            let w5 = resolve_window(&s.g("used5h")?, &s.g("reset5h")?, &s.g("observedAt")?, now, false)?;
            let weekly = shown && overview_percent(&w7.g("used")?)? && (w7.g("rolledOver")?.t()? || future_reset(&w7.g("resetAt")?, now, false)?);
            if weekly {
                remaining = V::Dbl(100.0 - w7.g("used")?.dbl()?);
                weekly_reset = if w7.g("resetAt")?.t()? { Dto::of(&w7.g("resetAt")?)?.o().into() } else { V::Null };
            }
            let no_limit = s.g("limit5h")?.eq_s("none")?;
            let short = shown
                && !no_limit
                && overview_percent(&w5.g("used")?)?
                && (w5.g("rolledOver")?.t()?
                    || future_reset(&w5.g("resetAt")?, now, false)?
                    || (s.g("cold")?.t()? && s.g("used5h")?.eq_i(0)? && !s.g("reset5h")?.t()?));
            let model = model_block(&s.g("scoped")?, policy, id.to_int()?, now, &s.g("observedAt")?)?;
            let e = hash! {
                "h5" => if short { V::Dbl(100.0 - w5.g("used")?.dbl()?) } else { V::Null },
                "h7" => &remaining,
                "fresh" => fresh && (short || no_limit) && weekly,
                "limit5h" => s.g("limit5h")?,
                "modelBlocked" => model.t()?,
                "obj" => hash! {"usage" => hash! {
                    "fiveHour" => hash! {"resetsAt" => w5.g("resetAt")?},
                    "sevenDay" => hash! {"resetsAt" => w7.g("resetAt")?},
                }},
            };
            e.set("observation", claude_observation(&s, policy)?)?;
            claude_accounts.put(id.to_int()?, e.clone());
            if paced {
                // Judged as if read, then put back: the member itself stays ineligible.
                e.set("fresh", ((short || no_limit) && weekly).into())?;
                ready_when_read |= test_ok(&e, V::Dbl(policy.g("margin5h")?.dbl()?), margin_7d_for(policy, id)?, now)?.t()? && (no_limit || e.g("h5")?.gt_i(0)?) && remaining.gt_i(0)?;
                e.set("fresh", false.into())?;
            }
            eligible = test_ok(&e, V::Dbl(policy.g("margin5h")?.dbl()?), margin_7d_for(policy, id)?, now)?.t()? && (no_limit || e.g("h5")?.gt_i(0)?) && remaining.gt_i(0)?;
            if fresh {
                reason = if model.t()? {
                    model
                } else if eligible {
                    "eligible".into()
                } else if !weekly || !(short || no_limit) {
                    "window_unmeasured".into()
                } else {
                    "below_margin".into()
                };
            } else if s.g("limit5h")?.eq_s("unreported")? {
                reason = "window_unmeasured".into();
            } else if paced {
                reason = "paced".into();
            } else if s.t()? && s.g("status")?.eq_s("ok")? {
                reason = "stale".into();
            }
        } else {
            let b = s.path(&["buckets", "codex"])?;
            let w = b.path(&["windows", "10080"])?;
            let rolled = resolve_window(&w.g("usedPercent")?, &w.g("resetsAt")?, &w.g("observedAt")?, now, true)?;
            if fresh
                && (b.g("status")?.eq_s("observed")? || (b.g("status")?.eq_s("blocked")? && w.g("usedPercent")?.eq_i(100)?))
                && overview_percent(&rolled.g("used")?)?
                && (rolled.g("rolledOver")?.t()? || future_reset(&rolled.g("resetAt")?, now, true)?)
            {
                remaining = V::Dbl(100.0 - rolled.g("used")?.dbl()?);
                if w.g("anchorState")?.eq_s("observed-active")? && !rolled.g("resetAt")?.is_null() {
                    weekly_reset = Dto::from_unix_seconds(rolled.g("resetAt")?.to_long()?)?.o().into();
                }
            }
            if s.t()? {
                reason = codex_eligibility(&s, &part, meter, now, false)?;
                eligible = reason.eq_s("eligible")?;
                codex_accounts.push(s.clone());
            }
        }
        let member = obj! {
            "slot" => id.sv()?,
            "remainingPercent" => remaining,
            "weeklyResetAt" => weekly_reset,
            "eligible" => eligible,
            "reason" => reason,
            "reserve" => id.is_in(&part.g("reserve")?)?,
        };
        if s.g("limit5h")?.eq_s("unreported")? {
            member.add_member("fiveHourUnreported", true.into(), true)?;
        }
        members.push(member);
    }
    let measured = count(filter(&members, |member| Ok(!member.g("remainingPercent")?.is_null()))?.len())?;
    // Each account's week counts by its plan's size, as it does in the bar.
    let capacity = provider_capacity(snapshot, &part, family, now, meter, false)?;
    let sized = capacity.g("accounts")?.arr();
    let (mut sum, mut whole, mut unread) = (0.0, 0.0, 0.0);
    for member in &members {
        let account = filter(&sized, |account| account.g("slot")?.eq(&member.g("slot")?))?;
        let weekly = account.first().map_or(Ok(V::Null), |account| account.g("weekly"))?;
        let weight = if weekly.is_number() && weekly.gt_i(0)? { weekly.dbl()? } else { 1.0 };
        let percent = member.g("remainingPercent")?;
        whole += weight;
        if percent.is_null() {
            unread += weight;
        } else {
            sum += weight * percent.dbl()?;
        }
    }
    let total = count(members.len())?;
    let known = if total > 0 { dbl(sum / whole)? } else { V::Dbl(0.0) };
    let unknown = if total > 0 { dbl(100.0 * unread / whole)? } else { V::Dbl(100.0) };
    let ready = !where_truthy(&members, "eligible")?.is_empty();
    // What the bar shows as usable now: quota headroom, counted below the switch margins too.
    let immediate = provider_capacity(snapshot, &part, family, now, meter, true)?;
    let left = immediate.g("usableNowPercent")?;
    let mut availability = if total == 0 {
        "No accounts enabled"
    } else if !ready
        && !ready_when_read
        && left.is_number()
        && left.gt_i(0)?
        && filter(&members, |member| member.g("reason")?.eq_s("below_margin"))?.len() == members.len()
    {
        // The bar beside this counts what those accounts have left, so "unavailable" read as a
        // contradiction of it (the owner, 2026-12-13): what is left is held back, not gone.
        // A used-up window counts as below its margin too (decision.rs), so only the bar
        // tells held back from gone: with nothing left at all, the provider stays unavailable.
        "Held back - every account is below its switch margin"
    } else if !ready && !ready_when_read {
        "Unavailable now - see details"
    } else if claude {
        "Ready"
    } else {
        "Ready for next launch"
    }
    .to_string();
    let automation;
    let mut selected = V::Null;
    if claude {
        let switching = switching(policy)?;
        let pause = snapshot.g("automationPause")?;
        let paused = pause.t()? && (pause.g("invalid")?.t()? || future_reset(&pause.g("until")?, now, false)?);
        let hold = snapshot.g("hold")?;
        let held = hold.t()? && future_reset(&hold.g("until")?, now, false)?;
        automation = if policy.g("mode")?.eq_s("monitor")? && !paused {
            "monitor only"
        } else if paused {
            "automation paused"
        } else if held {
            "rotation held"
        } else if switching {
            "automatic selection on"
        } else {
            "manual selection"
        };
        if total > 0 {
            let mut prefer = Vec::new();
            for member in &members {
                prefer.push(member.g("slot")?.to_int()?);
            }
            let active = snapshot.g("active")?;
            let found = claude_selection(policy, &prefer, &claude_accounts, active.to_int()?, now, &snapshot.g("critical")?)?;
            let (target, active_ok) = (found.target, found.active_ok);
            selected = if held || paused || !switching {
                if active_ok { active } else { V::Null }
            } else if !target.is_null() {
                target
            } else if active_ok {
                active
            } else {
                V::Null
            };
            if ready && !selected.t()? {
                availability = "Account available - manual selection needed".to_string();
            }
        }
    } else {
        let codex = snapshot.path(&["providers", "codex"])?;
        let mut hold = codex.g("hold")?;
        if hold.t()? && !future_reset(&hold.g("until")?, now, false)? {
            hold = V::Null;
        }
        if total > 0 {
            selected = select_codex_slot(&codex_accounts, &part, meter, &codex.g("recommendedSlot")?.s()?, &hold, now, &codex.path(&["critical", "codex"])?)?;
        }
        if ready && !selected.t()? {
            availability = "Account available - selection held".to_string();
        }
        automation = "native launches; managed sessions need adoption evidence";
    }
    let health = health(&snapshot.g("collector")?, now, family)?;
    if total > 0 && count(filter(&members, |member| member.g("reason")?.eq_s("stale"))?.len())? == total {
        availability = "Readings stale - refresh".to_string();
    }
    let sign_in = filter(&members, |member| member.g("reason")?.in_s(&["authentication_required", "relogin_required", "no_credentials"]))?.len();
    if sign_in > 0 {
        availability += "; sign-in needed";
    }
    // A provider not in use here is not collected, so how its collection went says nothing:
    // a reading kept from before its last account was parked would only age into "stale".
    if in_use && !["manual / no collector evidence", "recent collection completed", "collecting"].contains(&health.as_str()) {
        availability = cat!(availability, "; ", health);
    }
    let critical = capacity.path(&["critical", "active"])?.t()?;
    if critical {
        let ranked = capacity.path(&["critical", "ranked"])?;
        for member in &members {
            if member.g("slot")?.is_in(&ranked)? {
                member.set("eligible", true.into())?;
                member.set("reason", "critical_allowance".into())?;
            }
        }
    }
    if critical && selected.t()? {
        availability = if claude { "Ready / critical" } else { "Ready for next launch / critical" }.to_string();
    }
    Ok(obj! {
        "schemaVersion" => 2,
        "capacity" => capacity,
        "immediate" => immediate,
        "computedAt" => now.o(),
        "metric" => "normalized-weekly-headroom",
        "scope" => meter,
        "accounts" => total,
        "measured" => measured,
        "disabled" => count(held_count(&configured)?)? - count(ids.len())?,
        "duplicates" => duplicates,
        "knownRemainingPercent" => &known,
        "unknownPercent" => unknown,
        "remainingPercent" => if total > 0 && measured == total { known.clone() } else { V::Null },
        "includesReserve" => !where_truthy(&members, "reserve")?.is_empty(),
        "availability" => availability,
        "automation" => automation,
        "collectionHealth" => health,
        "selected" => selected,
        "members" => members,
    })
}

/// Get-Hotpl8ProviderOverview
pub fn provider_overview(snapshot: &V, policy: &V, now: Dto) -> R<V> {
    let policy = if policy.t()? { policy.clone() } else { obj! {} };
    let result = obj! {};
    for r in configured_providers(&policy, true)? {
        let id = r.g("id")?.s()?;
        let view = provider_view(snapshot, &policy, &id, &[])?;
        let value = native_overview(&view.g("snapshot")?, &view.g("policy")?, now, &view.g("provider")?.s()?, provider_in_use(&policy, &id)?)?;
        value.add_member("name", r.g("name")?, true)?;
        value.add_member("driver", r.g("driver")?, true)?;
        result.add_member(&id, value, true)?;
    }
    Ok(result)
}

/// What a provider can use at once, in the words shown for it.
struct Display {
    state: String,
    gain: V,
    next_reset_at: V,
}
fn capacity_display(p: &V) -> R<Display> {
    let c = if p.g("immediate")?.t()? { p.g("immediate")? } else { p.g("capacity")? };
    let complete = c.g("complete")?.t()?;
    let mut state = if complete {
        cat!(c.g("usableNowPercent")?.tenths()?, "% available now")
    } else if c.g("coverage")?.t()? && c.path(&["coverage", "measured"])?.eq_i(0)? {
        "No account readable now".to_string()
    } else if c.g("totalUnits")?.is_null() {
        "Plan allowance unknown; total unavailable".to_string()
    } else {
        cat!("Partial: ", c.g("measured")?, "/", p.g("accounts")?, " measured; total unavailable")
    };
    if c.g("metric")?.eq_s("plan-weighted-quota-headroom")? && complete {
        state += " (estimate)";
    }
    if !p.g("remainingPercent")?.is_null() {
        state = cat!(state, " / ", p.g("remainingPercent")?.tenths()?, "% weekly left");
    }
    if p.g("accounts")?.eq_i(0)? {
        state = "No accounts enabled".to_string();
    }
    let stale = filter(&p.g("members")?.arr(), |member| member.g("reason")?.eq_s("stale"))?.len();
    if stale > 0 {
        state = cat!(state, " / ", stale.to_string(), " expired; awaiting update");
    }
    let unreported = filter(&p.g("members")?.arr(), |member| member.g("fiveHourUnreported")?.t())?.len();
    if unreported > 0 {
        state = cat!(state, " / ", unreported.to_string(), " reported no 5-hour window");
    }
    Ok(Display { state, gain: c.g("projectedGainPercent")?, next_reset_at: c.g("nextResetAt")? })
}

/// `.ToUpper()` for a name in plain ASCII; any other spelling depends on the culture.
pub fn upper(text: &str) -> R<String> {
    if !printable(text) {
        return unreadable();
    }
    Ok(text.to_ascii_uppercase())
}

/// The overview of every provider as lines of text.
pub fn format_overview(overview: &V) -> R<Vec<String>> {
    if !overview.is_obj() {
        return unreadable();
    }
    let mut lines = Vec::new();
    for (provider, p) in overview.props()? {
        let display = capacity_display(&p)?;
        let name = p.g("name")?;
        let title = if name.t()? {
            match name.as_str() {
                Some(text) => upper(text)?,
                None => return unreadable(),
            }
        } else {
            upper(&provider)?
        };
        lines.push(cat!(title, ": ", display.state, "; ", p.g("availability")?, "; ", p.g("automation")?));
        let capacity = p.g("capacity")?;
        if capacity.t()? {
            let display = capacity_display(&p)?;
            lines.push(cat!("  Capacity: ", display.state, "; ", capacity.path(&["critical", "reason"])?));
            lines.push(cat!("  Membership: ", p.g("accounts")?, " enabled; ", p.g("disabled")?, " disabled; ", p.g("duplicates")?, " duplicate entries excluded."));
            if !display.gain.is_null() {
                lines.push(cat!("  Next reset: +", display.gain.tenths()?, "% available at ", display.next_reset_at, "; assumes no further consumption."));
            }
        }
        if p.g("includesReserve")?.t()? {
            lines.push("  Includes reserve allowance.".to_string());
        }
        if p.g("driver")?.eq_s("claude-cswap")? && capacity.t()? {
            let mut profiles = Vec::new();
            for account in where_truthy(&capacity.g("accounts")?.arr(), "profile")? {
                // The stored ID is for policies; a person reads the plan's current name.
                let id = account.g("profile")?.s()?;
                profiles.push(cat!(account.g("slot")?.s()?, "=", crate::plans::plan_name(&id).unwrap_or(&id)));
            }
            if !profiles.is_empty() {
                lines.push(cat!("  Profiles: ", profiles.join(", ")));
            }
        }
    }
    lines.push("Weekly headroom is weighted by plan size, not a token budget. Short/model limits determine readiness.".to_string());
    Ok(lines)
}

/// Get-Hotpl8ParkCandidates: accounts that look unfunded, from cached evidence only.
/// 'canceled' needs a current reading that reports no paid plan. 'dormant' is a sign-in
/// failure that has outlasted a week; it never claims a cause.
pub fn park_candidates(snapshot: &V, policy: &V, now: Dto) -> R<Vec<V>> {
    let mut out = Vec::new();
    if !snapshot.t()? || !policy.t()? || !fresh_timestamp(&snapshot.g("generatedAt")?, now)? {
        return Ok(out);
    }
    for r in configured_providers(policy, false)? {
        let driver = provider_driver(&r.g("driver")?)?;
        let part = r.g("policy")?;
        let id = r.g("id")?;
        let payload = if id.ceq_s("claude")? && !snapshot.path(&["providers", "claude"])?.t()? {
            snapshot.clone()
        } else {
            snapshot.g("providers")?.gd(&id.s()?)?
        };
        let numeric = driver.g("slotKind")?.eq_s("numeric")?;
        let ids = held(if numeric { part.g("prefer")?.arr() } else { pluck(&filter(&part.g("slots")?.arr(), |slot| slot.t())?, "id")? })?;
        let disabled = part.g("disabled")?;
        for id in filter(&ids, |id| Ok(!id.is_null() && !id.is_in(&disabled)?))? {
            let rows = filter(&payload.g("slots")?.arr(), |row| {
                Ok(row.t()? && if numeric { text_eq(&row.g("slot")?.s()?, &id.s()?)? } else { row.g("id")?.ceq(&id)? })
            })?;
            if rows.len() != 1 {
                continue;
            }
            let row = &rows[0];
            let mut reason = "";
            let mut last = V::Null;
            let label: V;
            if numeric {
                // The login in use is never offered, whatever its last reading says.
                if !row.g("active")?.t()? && row.g("status")?.in_s(&["relogin_required", "no_credentials"])? {
                    reason = "dormant";
                    last = row.g("lastGoodAt")?;
                }
                let named = part.g("labels")?.gd(&id.s()?)?;
                label = if named.t()? { named.sv()? } else { cat!("Slot ", id).into() };
            } else {
                if row.g("status")?.in_s(&["authentication_required", "subscription_login_required"])? {
                    reason = "dormant";
                    last = row.g("observedAt")?;
                } else if row.g("status")?.eq_s("ok")? && row.g("planType")?.ceq_s("free")? && fresh_timestamp(&row.g("observedAt")?, now)? {
                    reason = "canceled";
                    last = row.g("observedAt")?;
                }
                let named = filter(&part.g("slots")?.arr(), |slot| slot.g("id")?.ceq(&id))?.first().cloned().unwrap_or(V::Null).g("label")?.s()?;
                label = if named.is_empty() { id.sv()? } else { named.into() };
            }
            if reason.is_empty() {
                continue;
            }
            let days = catch(|| {
                let days = now.since(Dto::parse(&last.s()?)?).total_days().floor();
                if days < f64::from(i32::MIN) || days > f64::from(i32::MAX) {
                    return throw();
                }
                Ok(days as i32)
            })?;
            // No recorded last reading means no evidence of a long absence.
            if reason == "dormant" && days.is_none_or(|days| days < 7) {
                continue;
            }
            out.push(obj! {
                "provider" => r.g("id")?,
                "providerName" => r.g("name")?,
                "family" => driver.g("provider")?,
                "slot" => id.sv()?,
                "label" => label,
                "reason" => reason,
                "days" => days.map(V::I32),
                "lastReadingAt" => last,
                "planType" => row.g("planType")?,
            });
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::parse;

    fn state(provider: &str) -> String {
        set_core(false);
        capacity_display(&parse(provider, "").ok().unwrap()).ok().unwrap().state
    }

    #[test]
    fn what_is_available_now_is_said_with_how_sure_it_is() {
        assert_eq!(state(r#"{"accounts":2,"capacity":{"complete":true,"usableNowPercent":26.1}}"#), "26.1% available now");
        // What can be used at once is said in place of the week's total when both are known.
        let estimate = |windows: &str| {
            state(&format!(
                r#"{{"accounts":2,"remainingPercent":90,"capacity":{{"complete":true,"usableNowPercent":26.1}},"immediate":{{"complete":true,"usableNowPercent":41.66,"metric":"plan-weighted-quota-headroom","accounts":[{{"unconvertedConstraints":["10080"],"windows":[{windows}]}}]}}}}"#
            ))
        };
        assert_eq!(estimate(""), "41.7% available now (estimate) / 90% weekly left");
        assert_eq!(estimate(r#"{"name":"300","remaining":10},{"name":"10080","remaining":25}"#), "41.7% available now (estimate) / 90% weekly left");
        assert_eq!(estimate(r#"{"name":"10080","remaining":0}"#), "41.7% available now (estimate) / 90% weekly left");
        // A week nearly used is said the same way: every week has a size, so its worth is counted.
        assert_eq!(estimate(r#"{"name":"10080","remaining":20}"#), "41.7% available now (estimate) / 90% weekly left");
        assert_eq!(state(r#"{"accounts":2,"capacity":{"complete":false,"coverage":{"measured":0},"totalUnits":6}}"#), "No account readable now");
        assert_eq!(state(r#"{"accounts":2,"capacity":{"complete":false,"coverage":{"measured":1},"totalUnits":null,"measured":1}}"#), "Plan allowance unknown; total unavailable");
        assert_eq!(state(r#"{"accounts":2,"capacity":{"complete":false,"coverage":{"measured":1},"totalUnits":6,"measured":1}}"#), "Partial: 1/2 measured; total unavailable");
        assert_eq!(state(r#"{"accounts":0,"capacity":{"complete":false,"coverage":{"measured":0}}}"#), "No accounts enabled");
        assert_eq!(
            state(r#"{"accounts":2,"capacity":{"complete":true,"usableNowPercent":50},"members":[{"slot":"1","reason":"stale"},{"slot":"2","reason":"eligible"}]}"#),
            "50% available now / 1 expired; awaiting update"
        );
    }

    /// An account cswap is pacing makes Claude ready, and is never the one selected:
    /// selection still reads fresh alone.
    #[test]
    fn a_paced_account_is_ready_but_never_selected() {
        set_core(false);
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let slot = |paced: &str| {
            parse(
                &format!(r#"{{"generatedAt":"2026-10-06T12:00:00.0000000+00:00","active":1,"slots":[{{"slot":1,"label":"One","status":"ok","fresh":false,"pacedUntil":"{paced}","observedAt":"2026-10-06T11:40:00.0000000+00:00","used5h":30,"reset5h":"2026-10-06T14:00:00.0000000+00:00","used7d":50,"reset7d":"2026-10-09T12:00:00.0000000+00:00","active":true}}]}}"#),
                "",
            )
            .ok()
            .unwrap()
        };
        let policy = parse(r#"{"prefer":[1],"reserve":[],"mode":"monitor","margin5h":25,"margin7d":20,"hysteresis":10,"labels":{"1":"One"}}"#, "").ok().unwrap();
        let now = Dto::parse("2026-10-06T12:00:00.0000000+00:00").ok().unwrap();
        let claude = |paced: &str| provider_overview(&slot(paced), &policy, now).ok().unwrap().g("claude").ok().unwrap();
        let said = |value: &V, name: &str| crate::json::write(&value.g(name).ok().unwrap(), 0).ok().unwrap();
        let quiet = claude("2026-10-06T12:12:00.0000000+00:00");
        assert_eq!(said(&quiet, "availability"), r#""Ready""#);
        assert_eq!(said(&quiet, "selected"), "null");
        assert_eq!(said(&quiet.g("members").ok().unwrap().each()[0], "reason"), r#""paced""#);
        // Once its planned read and the grace after it are gone, it is stale and nothing is ready.
        let gone = claude("2026-10-06T11:58:00.0000000+00:00");
        assert_eq!(said(&gone, "availability"), r#""Readings stale - refresh""#);
        assert_eq!(said(&gone.g("members").ok().unwrap().each()[0], "reason"), r#""stale""#);
    }

    /// Accounts all below their switch margin still have something left, and the bar counts
    /// it: they are said to be held back, not unavailable.
    #[test]
    fn accounts_all_below_their_margin_are_held_back_not_unavailable() {
        set_core(false);
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let slot = |id: u8, fresh: bool, used5h: u8| {
            format!(r#"{{"slot":{id},"label":"S{id}","status":"ok","fresh":{fresh},"observedAt":"2026-10-06T11:59:00.0000000+00:00","used5h":{used5h},"reset5h":"2026-10-06T14:00:00.0000000+00:00","used7d":50,"reset7d":"2026-10-09T12:00:00.0000000+00:00","active":{}}}"#, id == 1)
        };
        let policy = parse(r#"{"prefer":[1,2],"reserve":[],"mode":"monitor","margin5h":25,"margin7d":20,"hysteresis":10,"labels":{"1":"S1","2":"S2"}}"#, "").ok().unwrap();
        let now = Dto::parse("2026-10-06T12:00:00.0000000+00:00").ok().unwrap();
        let availability = |slots: &[String]| {
            let snapshot = parse(&format!(r#"{{"generatedAt":"2026-10-06T12:00:00.0000000+00:00","active":1,"slots":[{}]}}"#, slots.join(",")), "").ok().unwrap();
            let claude = provider_overview(&snapshot, &policy, now).ok().unwrap().g("claude").ok().unwrap();
            claude.g("availability").ok().unwrap().s().ok().unwrap()
        };
        // 5h at 21% and 10% left: both under the 25% margin, neither at zero.
        assert_eq!(availability(&[slot(1, true, 79), slot(2, true, 90)]), "Held back - every account is below its switch margin");
        // One account below its margin and one whose reading is old: not every account is held back.
        assert_eq!(availability(&[slot(1, true, 79), slot(2, false, 90)]), "Unavailable now - see details");
        assert_eq!(availability(&[slot(1, true, 50), slot(2, true, 90)]), "Ready");
        // A used-up account beside one below its margin: what the other has left is still held back.
        assert_eq!(availability(&[slot(1, true, 100), slot(2, true, 90)]), "Held back - every account is below its switch margin");
        // Nothing left anywhere: nothing is held back.
        assert_eq!(availability(&[slot(1, true, 100), slot(2, true, 100)]), "Unavailable now - see details");
    }

    /// The collector stops reading a provider whose last account was parked; how its last
    /// collection went is said only of a provider that is still in use.
    #[test]
    fn a_provider_with_no_account_has_no_collection_to_report() {
        set_core(false);
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let now = Dto::parse("2026-10-06T12:00:00.0000000+00:00").ok().unwrap();
        // A collection that completed a minute ago, and a Codex reading left from October 1.
        let snapshot = parse(
            r#"{"generatedAt":"2026-10-06T11:59:00.0000000+00:00","active":1,"slots":[],"collector":{"startedAt":"2026-10-06T11:58:50.0000000+00:00","completedAt":"2026-10-06T11:59:00.0000000+00:00","status":"ok","providers":{"codex":{"status":"ok","lastSuccessAt":"2026-10-01T12:00:00.0000000+00:00"}}},"providers":{"codex":{"observedAt":"2026-10-01T12:00:00.0000000+00:00","slots":[]}}}"#,
            "",
        )
        .ok()
        .unwrap();
        let availability = |codex: &str| {
            let policy = parse(&format!(r#"{{"prefer":[1],"reserve":[],"mode":"monitor","margin5h":25,"margin7d":20,"hysteresis":10,"labels":{{"1":"One"}}{codex}}}"#), "").ok().unwrap();
            let overview = provider_overview(&snapshot, &policy, now).ok().unwrap();
            overview.g("codex").ok().unwrap().g("availability").ok().unwrap().s().ok().unwrap()
        };
        let part = |slots: &str, disabled: &str| format!(r#","codex":{{"slots":[{slots}],"prefer":[],"reserve":[],"order":"soonest-reset","defaultMeter":"codex","disabled":[{disabled}]}}"#);
        // Every account parked, or no Codex part at all.
        assert_eq!(availability(&part("", "")), "No accounts enabled");
        assert_eq!(availability(""), "No accounts enabled");
        // A disabled account is still in use, and its provider's stale collection is said.
        assert_eq!(availability(&part(r#"{"id":"a","home":"h","label":"a"}"#, r#""a""#)), "No accounts enabled; provider readings stale");
    }

    #[test]
    fn each_provider_is_one_line_and_what_is_known_of_its_capacity() {
        set_core(false);
        let overview = parse(
            r#"{"claude":{"name":"Claude","driver":"claude-cswap","accounts":2,"disabled":1,"duplicates":0,"availability":"Ready","automation":"monitor only","includesReserve":true,"capacity":{"complete":true,"usableNowPercent":50,"projectedGainPercent":12.5,"nextResetAt":"2026-09-13T13:00:00.0000000+00:00","critical":{"reason":"normal policy"},"accounts":[{"slot":"1","profile":"claude-pro"},{"slot":"2"}]}},"fictional":{"accounts":0,"availability":"No accounts enabled","automation":"none"}}"#,
            "",
        )
        .ok()
        .unwrap();
        assert_eq!(
            format_overview(&overview).ok().unwrap(),
            [
                "CLAUDE: 50% available now; Ready; monitor only",
                "  Capacity: 50% available now; normal policy",
                "  Membership: 2 enabled; 1 disabled; 0 duplicate entries excluded.",
                "  Next reset: +12.5% available at 2026-09-13T13:00:00.0000000+00:00; assumes no further consumption.",
                "  Includes reserve allowance.",
                "  Profiles: 1=Pro",
                "FICTIONAL: No accounts enabled; No accounts enabled; none",
                "Weekly headroom is weighted by plan size, not a token budget. Short/model limits determine readiness.",
            ]
        );
        assert!(format_overview(&V::Null).is_err());
    }
}
