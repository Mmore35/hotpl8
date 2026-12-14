//! A reported model allowance has its own denominator and reset. Never infer
//! that it refilled from the clock or from the ordinary weekly window.

use crate::capacity::{capacity_accounts, fresh_timestamp};
use crate::contract::{age_seconds, setting};
use crate::decision::{blocks, scope_preview};
use crate::observation::{add_observation_capacity, claude_observation};
use crate::obj;
use crate::ps::*;
use crate::registry::{configured_providers, provider_view};
use crate::time::Dto;

pub const FABLE: &str = "Fable";

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Allowance {
    Absent,
    Unknown,
    Known { used: f64, reset: Dto },
}

impl Allowance {
    pub fn left(self) -> Option<f64> {
        match self {
            Self::Known { used, .. } => Some(100.0 - used),
            _ => None,
        }
    }

    pub fn label(self) -> String {
        self.left().map_or_else(|| "?".to_string(), percent)
    }
}

pub fn percent(left: f64) -> String {
    if left > 0.0 && left < 1.0 { "<1%".to_string() } else { format!("{}%", crate::num::double_whole(left)) }
}

pub fn named(row: &V, name: &str) -> R<bool> {
    Ok(row.is_obj() && row.g("name")?.as_str().is_some_and(|s| s.eq_ignore_ascii_case(name)))
}

pub fn explicit(policy: &V, name: &str) -> R<bool> {
    Ok(policy.g("claudeModels")?.arr().iter().any(|v| v.as_str().is_some_and(|s| s.eq_ignore_ascii_case(name))))
}

pub fn allowance(slot: &V, policy: &V, name: &str, now: Dto) -> R<Allowance> {
    let rows = slot.g("scoped")?;
    let matched = filter(&rows.arr(), |row| named(row, name))?;
    if matched.is_empty() && !explicit(policy, name)? && !slot.g("expectedScopes")?.each().iter().any(|s| s.as_str() == Some(name)) {
        return Ok(Allowance::Absent);
    }
    if !rows.is_arr() || matched.len() != 1 || !matches!(slot.g("fresh")?, V::Bool(true)) || slot.g("status")?.ne_s("ok")? {
        return Ok(Allowance::Unknown);
    }
    let max_age = setting(policy, "maxUsageAgeS", V::I32(900))?.dbl()?.min(900.0);
    let used = matched[0].g("pct")?;
    if !used.is_number() || !(0.0..=100.0).contains(&used.dbl()?)
        || age_seconds(&slot.g("observedAt")?, now).ok().flatten().is_none_or(|age| age < -5.0 || age > max_age)
    {
        return Ok(Allowance::Unknown);
    }
    let at = matched[0].g("resetsAt")?;
    if let Some(reset) = at.as_str().and_then(|s| Dto::parse(s).ok()).filter(|t| t.ticks > now.ticks) {
        return Ok(Allowance::Known { used: used.dbl()?, reset });
    }
    Ok(Allowance::Unknown)
}

/// Only a known family or a numeric version of it is evidence. A similarly
/// named model cannot silently inherit another model's constraints.
fn model_scope(model: &str) -> Option<&'static str> {
    let model = model.to_ascii_lowercase();
    let mut parts = model.strip_prefix("claude-").unwrap_or(&model).split('-');
    (parts.next() == Some("fable") && parts.all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))).then_some(FABLE)
}

/// Project one request on copies. No machine login is treated as a conversation
/// binding. The latter, when known, is identified by subscription, never slot.
fn preview(snapshot: &V, policy: &V, model: &str, previous: Option<&str>, now: Dto) -> R<V> {
    let Some(scope) = model_scope(model) else { return Ok(V::Null) };
    let implicit = !explicit(policy, scope)?;
    let part = policy.shallow()?;
    let mut scopes = filter(&policy.g("claudeModels")?.each(), |v| Ok(!v.eq_s(scope)?))?;
    scopes.push(V::s_of(scope));
    part.add_member("claudeModels", scopes.clone().into(), true)?;
    let mut observations = Vec::new();
    let mut slots = Vec::new();
    let mut previous_id = V::Null;
    let mut expected = !implicit || previous.is_some();
    for slot in snapshot.g("slots")?.each() {
        let id = slot.g("slot")?;
        if !id.is_in(&part.g("prefer")?)? || id.is_in(&part.g("disabled")?)? {
            continue;
        }
        let reading = allowance(&slot, policy, scope, now)?;
        expected |= reading != Allowance::Absent;
        let key = slot.g("streamKey")?;
        let bound = previous.is_some() && key.as_str() == previous;
        let copy = slot.shallow()?;
        // Rebuild only the matching window. An expired reset must never
        // reach the general rollover rule as a new, full allowance.
        let mut rows = Vec::new();
        for required in &scopes {
            let name = required.s()?;
            let limit = if name == scope { reading } else { allowance(&slot, policy, &name, now)? };
            if let Allowance::Known { used, reset } = limit {
                rows.push(obj! {"name" => name, "pct" => V::Dbl(used), "resetsAt" => reset.utc().o()});
            }
        }
        copy.add_member("scoped", rows.into(), true)?;
        let account = claude_observation(&copy, &part)?;
        if !matches!(slot.g("registered")?, V::Bool(true)) || key.as_str().is_none_or(str::is_empty) {
            account.add_member("bindingValid", false.into(), true)?;
        } else if slot.g("limit5h")?.eq_s("unreported")? {
            account.set("blockedReason", "five_hour_not_reported".into())?;
        } else if account.g("windows")?.each().iter().any(|window| {
            window.g("resetAt").ok().and_then(|at| Dto::of(&at).ok()).is_some_and(|at| at.ticks <= now.ticks)
        }) {
            account.set("blockedReason", "reset_unconfirmed".into())?;
        } else if slot.g("modelBlock")?.t()? {
            account.set("blockedReason", slot.g("modelBlock")?)?;
        }
        if bound {
            previous_id = id.sv()?;
        }
        observations.push(account);
        slots.push(copy);
    }
    if !expected || slots.is_empty() {
        return Ok(V::Null);
    }
    let capacity = capacity_accounts(&obj! {"slots" => slots.clone()}, &part, "claude", now, "", false)?;
    let accounts = add_observation_capacity(&observations, &capacity)?;
    let context = obj! {
        "intent" => "observe", "scopes" => scopes, "bindingKnown" => previous_id.t()?,
        "previousId" => &previous_id, "criticalState" => snapshot.g("critical")?,
    };
    let decision = scope_preview(&accounts.into(), &part, &context, now, scope, implicit)?;
    let emergency = decision.path(&["critical", "active"])?.t()?;
    let mut target = decision.g("proposedSlot")?;
    let mut reason = "eligible";
    let mut details = Vec::new();
    let mut exhausted = true;
    let mut unknown = false;
    let mut earliest: Option<Dto> = None;
    let mut selected = V::Null;
    for (slot, row) in slots.iter().zip(decision.g("accounts")?.each()) {
        let id = row.g("id")?;
        let mut why = row.g("reason")?.s()?;
        let mut spent = false;
        let mut latest: Option<Dto> = None;
        if row.g("valid")?.t()? {
            for window in row.g("windows")?.each() {
                if !window.g("state")?.eq_s("observed")? {
                    continue;
                }
                let left = window.g("remainingPercent")?;
                let matching = window.g("scope")?.ceq_s(scope)?;
                if matching && left.le_i(0)? {
                    spent = true;
                    why = "scope_exhausted".to_string();
                }
                if blocks(&part, &row, &window, emergency, matching && implicit)? {
                    if let Some(at) = window.g("resetAt")?.as_str().and_then(|s| Dto::parse(s).ok()) {
                        if latest.is_none_or(|prior| prior.ticks < at.ticks) {
                            latest = Some(at);
                        }
                    }
                }
            }
        } else {
            unknown = true;
        }
        exhausted &= spent;
        if let Some(at) = latest.filter(|at| earliest.is_none_or(|prior| prior.ticks > at.ticks)) {
            earliest = Some(at);
        }
        if id.ceq(&target)? {
            selected = slot.clone();
        }
        if id.ceq(&previous_id)? && !row.g("valid")?.t()? {
            reason = "binding_unconfirmed";
        }
        details.push(obj! {"slot" => slot.g("slot")?, "reason" => why});
    }
    if !fresh_timestamp(&snapshot.g("generatedAt")?, now)? {
        reason = "stale";
    } else if previous.is_some() && !previous_id.t()? {
        reason = "binding_unconfirmed";
    } else if snapshot.g("hold")?.t()? && !target.ceq(&previous_id)? {
        reason = "selection_held";
    } else if !target.t()? && reason == "eligible" {
        reason = if exhausted { "scope_exhausted" } else if unknown { "unconfirmed" } else { "below_margin" };
    }
    if reason != "eligible" {
        target = V::Null;
        selected = V::Null;
    }
    let balance = allowance(&selected, policy, scope, now)?;
    let reset = match balance {
        Allowance::Known { reset, .. } => Some(reset),
        _ if matches!(reason, "scope_exhausted" | "below_margin") => earliest,
        _ => None,
    };
    Ok(obj! {
        "slot" => target, "reason" => reason, "actionPermitted" => false,
        "remainingPercent" => balance.left().map(V::Dbl), "observedAt" => selected.g("observedAt")?,
        "resetAt" => reset.map(|at| V::from(at.utc().o())), "accounts" => details,
    })
}

/// A read-time projection, kept separate from the collector's switch
/// decisions, persisted state and provider overview.
pub fn previews(snapshot: &V, policy: &V, now: Dto) -> R<V> {
    let results = obj! {};
    for registration in configured_providers(policy, false)? {
        let id = registration.g("id")?.s()?;
        let view = provider_view(snapshot, policy, &id, &[])?;
        if view.g("provider")?.eq_s("claude")? {
            let result = preview(&view.g("snapshot")?, &view.g("policy")?, FABLE, None, now)?;
            if result.t()? {
                results.add_member(&id, obj! {FABLE => result}, false)?;
            }
        }
    }
    Ok(results)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::parse;

    fn fixture(a: f64, b: f64) -> (V, V, Dto) {
        set_core(false);
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let now = Dto::parse("2026-09-12T12:00:00Z").ok().unwrap();
        let slot = |id: i32, stream: &str, left: f64| {
            let at = now.plus_seconds(i64::from(id) * 86400).ok().unwrap().o();
            obj! {
                "slot" => id, "status" => "ok", "registered" => true, "streamKey" => stream,
                "fresh" => true, "observedAt" => now.o(), "limit5h" => "none",
                "used7d" => 46, "reset7d" => at.clone(),
                "scoped" => vec![obj! {"name" => FABLE, "pct" => V::Dbl(100.0 - left), "resetsAt" => at}],
            }
        };
        let policy = parse(r#"{"schemaVersion":2,"mode":"automate","prefer":[1,2],"order":"soonest-reset","margin7d":20}"#, "").ok().unwrap();
        (obj! {"slots" => vec![slot(1, "work", a), slot(2, "studio", b)], "active" => 1, "generatedAt" => now.o()}, policy, now)
    }

    fn project(data: &(V, V, Dto), previous: Option<&str>) -> V {
        let (s, p, now) = data;
        let result = preview(s, p, "claude-fable-5-2", previous, *now).ok().unwrap();
        assert!(matches!(result.g("actionPermitted").ok(), Some(V::Bool(false))));
        result
    }

    fn field(v: &V, name: &str) -> String {
        v.g(name).ok().unwrap().s().ok().unwrap()
    }

    fn slot(data: &(V, V, Dto), index: usize) -> V {
        data.0.g("slots").ok().unwrap().arr()[index].clone()
    }

    #[test]
    fn new_fable_work_prefers_the_larger_scope_and_existing_work_stays() {
        for (a, target) in [(0.0, "2"), (75.0, "2"), (76.0, "1"), (76.01, "1"), (96.0, "1")] {
            let data = fixture(a, 76.0);
            assert_eq!(field(&project(&data, None), "slot"), target);
            assert_eq!(field(&project(&data, Some("studio")), "slot"), "2");
            assert_eq!(field(&project(&data, Some("work")), "slot"), if a == 0.0 { "2" } else { "1" });
            assert_eq!(field(&data.0, "active"), "1");
            assert!(!data.1.has("claudeModels").ok().unwrap());
            let report = previews(&data.0, &data.1, data.2).ok().unwrap();
            assert_eq!(field(&report.path(&["claude", FABLE]).ok().unwrap(), "slot"), target);
        }
        for other in ["", "opus", "not-fable", "fableish", "claude-fable-bad", "fable-"] {
            assert_eq!(model_scope(other), None);
        }
    }

    #[test]
    fn preference_respects_tiers_shared_limits_and_explicit_constraints() {
        let data = fixture(3.0, 80.0);
        data.1.add_member("reserve", vec![V::I32(2)].into(), false).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "1");
        data.1.add_member("claudeModels", vec![V::s_of(FABLE)].into(), false).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "2");
        data.1.remove_member("claudeModels").ok().unwrap();
        slot(&data, 0).set("used7d", 99.into()).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "2");
        slot(&data, 1).set("limit5h", "unreported".into()).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "");
        let data = fixture(80.0, 90.0);
        data.1.add_member("disabled", vec![V::I32(2)].into(), false).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "1");
        data.0.add_member("hold", obj! {"reason" => "test"}, false).ok().unwrap();
        assert_eq!(field(&project(&data, None), "reason"), "selection_held");
    }

    #[test]
    fn stale_missing_duplicate_or_expired_never_means_empty_or_refilled() {
        let data = fixture(0.0, 0.0);
        assert_eq!(field(&project(&data, None), "reason"), "scope_exhausted");
        assert_eq!(field(&project(&data, None), "resetAt"), data.2.plus_seconds(86400).ok().unwrap().o());
        let b = slot(&data, 1);
        let row = b.g("scoped").ok().unwrap().arr()[0].clone();
        for invalid in [V::Null, vec![row.clone(), row.clone()].into(), vec![obj! {"name" => FABLE, "pct" => -1, "resetsAt" => "bad"}].into()] {
            b.set("scoped", invalid).ok().unwrap();
            assert_eq!(field(&project(&data, None), "reason"), "unconfirmed");
        }
        b.set("scoped", vec![row.clone()].into()).ok().unwrap();
        row.set("resetsAt", data.2.o().into()).ok().unwrap();
        assert_eq!(field(&project(&data, None), "reason"), "unconfirmed");
        let data = fixture(0.25, 80.0);
        assert_eq!(allowance(&slot(&data, 0), &data.1, FABLE, data.2).ok().unwrap().label(), "<1%");
        slot(&data, 1).set("fresh", false.into()).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "1");
        assert_eq!(field(&project(&data, Some("studio")), "reason"), "binding_unconfirmed");
        slot(&data, 1).set("fresh", true.into()).ok().unwrap();
        slot(&data, 1).set("streamKey", "work".into()).ok().unwrap();
        assert_eq!(field(&project(&data, None), "slot"), "");
    }
}
