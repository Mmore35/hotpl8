//! The rules of src/providers/codex.ps1 that the status path reads, and the Codex lines
//! of `hotpl8 status`.

use crate::capacity::{capacity_accounts, fresh_timestamp};
use crate::contract::provider_margin;
use crate::critical::critical_decision;
use crate::decision::{blocks, provider_decision};
use crate::overview::future_reset;
use crate::observation::{add_observation_capacity, codex_observation};
use crate::ps::*;
use crate::time::{local_offset_minutes, Dto};
use crate::{cat, hash, obj};

/// Get-CodexEligibility
pub fn codex_eligibility(slot: &V, policy: &V, meter: &str, now: Dto, emergency: bool) -> R<V> {
    let account = codex_observation(slot, meter)?;
    let context = hash! {"intent" => "observe", "scopes" => vec![V::s_of(meter)], "eligibilityOnly" => true, "emergency" => emergency};
    let decision = provider_decision(&vec![account].into(), policy, &context, now)?;
    let reason = decision.g("accounts")?.first()?.g("reason")?;
    // Public compatibility codes; the shared decision keeps its detailed reason.
    if reason.in_s(&["window_unknown", "model_quota_unknown"])? {
        return Ok("unknown".into());
    }
    if reason.eq_s("window_stale")? {
        return Ok("stale".into());
    }
    Ok(reason)
}

/// Select-CodexSlot
pub fn select_codex_slot(slots: &[V], policy: &V, meter: &str, previous_id: &str, hold: &V, now: Dto, critical_state: &V) -> R<V> {
    codex_decision(slots, policy, meter, previous_id, hold, now, critical_state)?.g("targetSlot")
}

/// The whole decision behind that choice, with each account's reason and windows.
fn codex_decision(slots: &[V], policy: &V, meter: &str, previous_id: &str, hold: &V, now: Dto, critical_state: &V) -> R<V> {
    let mut observations = Vec::new();
    for slot in slots {
        observations.push(codex_observation(slot, meter)?);
    }
    let snapshot = obj! {"providers" => hash! {"codex" => hash! {"slots" => slots.to_vec()}}};
    let capacity = capacity_accounts(&snapshot, policy, "codex", now, meter, false)?;
    let observations = add_observation_capacity(&observations, &capacity)?;
    let context = hash! {
        "intent" => "observe",
        "scopes" => vec![V::s_of(meter)],
        "previousId" => previous_id,
        "bindingKnown" => !previous_id.is_empty(),
        "hold" => hold.t()?,
        "criticalState" => critical_state,
    };
    provider_decision(&observations.into(), policy, &context, now)
}

/// Each enabled Codex account of the policy once, as a decision may look at it.
fn codex_members(codex: &V, part: &V) -> R<Vec<V>> {
    let configured = held(pluck(&filter(&part.g("slots")?.arr(), |slot| slot.t())?, "id")?)?;
    let disabled = part.g("disabled")?;
    let ids = unique(&filter(&configured, |id| Ok(!id.is_in(&disabled)?))?)?;
    let observations = held(codex.g("slots")?.arr())?;
    let mut identities = Keys::new();
    let mut members = Vec::new();
    for id in &ids {
        let matches = filter(&observations, |observation| observation.g("id")?.eq(id))?;
        if matches.len() != 1 {
            continue;
        }
        let slot = matches[0].clone();
        if slot.g("streamKey")?.t()? && slot.g("status")?.in_s(&["ok", "duplicate_subscription"])? {
            let identity = slot.g("streamKey")?.s()?;
            if identities.contains(&identity)? {
                continue;
            }
            identities.insert(&identity)?;
        }
        members.push(slot);
    }
    Ok(members)
}

/// The account the next launch would take, judged now from what was collected. Status, the
/// overview and the account list all ask this, so they name the same one. It reads and
/// writes nothing.
pub fn next_codex_slot(codex: &V, part: &V, meter: &str, now: Dto) -> R<V> {
    Ok(next_codex_choice(codex, part, meter, now)?.0)
}

/// The slot and whether a lapsed choice alone kept us from naming a new one.
/// A hold can already have left the decision without a target.
pub fn next_codex_choice(codex: &V, part: &V, meter: &str, now: Dto) -> R<(V, bool)> {
    let members = codex_members(codex, part)?;
    if members.is_empty() {
        return Ok((V::Null, false));
    }
    let decision = next_codex_decision(codex, &members, part, meter, now)?;
    let target = decision.g("targetSlot")?;
    if choice_lapsed(codex, &members, part, meter, decision.path(&["critical", "active"])?.t()?, now)? {
        return Ok((V::Null, target.t()?));
    }
    Ok((target, false))
}

/// Whether the account the last collection chose no longer holds: a decision no longer
/// looks at it (gone, disabled, listed twice), or it is unread, old or not admitted. No
/// other account is then named in its place until a collection chooses again. Only text
/// counts as a recorded choice: anything else in a state file is not HotPl8's, names none
/// and must not stop the answer.
fn choice_lapsed(codex: &V, members: &[V], part: &V, meter: &str, emergency: bool, now: Dto) -> R<bool> {
    let mut chosen = codex.g("recommendations")?.gd(meter)?;
    if !chosen.t()? && codex.g("defaultMeter")?.as_str().is_some_and(|named| named.eq_ignore_ascii_case(meter)) {
        chosen = codex.g("recommendedSlot")?;
    }
    let Some(chosen) = chosen.as_str().filter(|id| !id.is_empty()) else { return Ok(false) };
    for slot in members {
        if slot.g("id")?.as_str().is_some_and(|id| id.eq_ignore_ascii_case(chosen)) {
            return Ok(slot.g("status")?.ne_s("ok")?
                || !fresh_timestamp(&slot.g("observedAt")?, now)?
                || !codex_eligibility(slot, part, meter, now, emergency)?.eq_s("eligible")?);
        }
    }
    Ok(true)
}

fn next_codex_decision(codex: &V, members: &[V], part: &V, meter: &str, now: Dto) -> R<V> {
    let mut hold = codex.g("hold")?;
    if hold.t()? && !future_reset(&hold.g("until")?, now, false)? {
        hold = V::Null;
    }
    let mut prior = codex.g("recommendations")?.gd(meter)?.s()?;
    if prior.is_empty() {
        prior = codex.g("recommendedSlot")?.s()?;
    }
    let states = codex.g("critical")?;
    let state = if states.is_null() { V::Null } else { states.gd(meter)? };
    codex_decision(members, part, meter, &prior, &hold, now, &state)
}

/// What a person should know about the next launch: what holds it, or that little is left.
pub struct Note {
    pub headline: String,
    pub action: &'static str,
}

/// An account's windows that were read just now and can be quoted.
fn quotable(row: &V) -> R<Vec<V>> {
    filter(&row.g("windows")?.arr(), |w| Ok(w.g("state")?.eq_s("observed")? && !w.g("reason")?.t()? && w.g("remainingPercent")?.is_number()))
}

fn window_name(window: &V) -> R<String> {
    Ok(if window.g("role")?.eq_s("weekly")? {
        "weekly".to_string()
    } else if window.g("role")?.eq_s("short")? {
        "5-hour".to_string()
    } else {
        cat!(window.g("name")?, "-minute")
    })
}

fn least_left(windows: &[V]) -> R<Option<V>> {
    let mut least: Option<V> = None;
    for window in windows {
        if match &least {
            Some(other) => window.g("remainingPercent")?.lt(&other.g("remainingPercent")?)?,
            None => true,
        } {
            least = Some(window.clone());
        }
    }
    Ok(least)
}

/// Whether the buffer is all that holds these accounts: each is below it or has nothing
/// left, and at least one is below it with allowance left. The one nearest to use speaks for
/// them all, with the windows that hold it. A note and a refused turn both ask this.
pub fn buffer_hold(part: &V, rows: &[V], emergency: bool) -> R<Option<(V, Vec<V>)>> {
    let mut best: Option<(V, Vec<V>, V)> = None;
    for row in rows {
        let reason = row.g("reason")?;
        let windows = quotable(row)?;
        if reason.in_s(&["below_margin", "blocked"])? && !filter(&windows, |w| w.g("remainingPercent")?.le_i(0))?.is_empty() {
            continue;
        }
        if !reason.eq_s("below_margin")? {
            return Ok(None);
        }
        let mut binding = Vec::new();
        for window in &windows {
            if blocks(part, row, window, emergency, false)? {
                binding.push(window.clone());
            }
        }
        let Some(least) = least_left(&binding)? else { continue };
        let left = least.g("remainingPercent")?;
        if match &best {
            Some((_, _, other)) => left.gt(other)?,
            None => true,
        } {
            best = Some((row.clone(), binding, left));
        }
    }
    Ok(best.map(|(row, binding, _)| (row, binding)))
}

/// One note per provider and meter, however many chats are refused. It is judged by the
/// decision the launch makes, and quotes a percentage or a reset only from a fresh reading.
pub fn codex_note(codex: &V, part: &V, meter: &str, now: Dto) -> R<Option<Note>> {
    let members = codex_members(codex, part)?;
    if members.is_empty() {
        return Ok(None);
    }
    let decision = next_codex_decision(codex, &members, part, meter, now)?;
    let emergency = decision.path(&["critical", "active"])?.t()?;
    let rows = decision.g("accounts")?.arr();
    let note = |headline: String, action: &'static str| Ok(Some(Note { headline, action }));

    let target = decision.g("targetSlot")?;
    if target.t()? {
        // Status asks for a refresh then, so no other account is described here.
        if choice_lapsed(codex, &members, part, meter, emergency, now)? {
            return Ok(None);
        }
        let Some(row) = filter(&rows, |row| row.g("id")?.ceq(&target))?.first().cloned() else { return Ok(None) };
        let windows = quotable(&row)?;
        let Some(least) = least_left(&windows)? else { return Ok(None) };
        let mut low = least.g("remainingPercent")?.lt_i(10)?;
        for window in &windows {
            low |= window.g("remainingPercent")?.lt(&provider_margin(part, &row, window, false)?)?;
        }
        if !low {
            return Ok(None);
        }
        return note(cat!("Ready · ", least.g("remainingPercent")?, "% ", window_name(&least)?, " left."), "A long turn may hit the limit.");
    }

    let (mut used, mut ready, mut sign_in, mut unread) = (Vec::new(), 0, 0, 0);
    for row in &rows {
        let reason = row.g("reason")?;
        let windows = quotable(row)?;
        let spent = filter(&windows, |w| w.g("remainingPercent")?.le_i(0))?;
        if reason.in_s(&["below_margin", "blocked"])? && !spent.is_empty() {
            used.push(spent);
        } else if reason.eq_s("eligible")? {
            ready += 1;
        } else if reason.in_s(&["authentication_required", "relogin_required", "no_credentials"])? {
            sign_in += 1;
        } else if reason.in_s(&["stale", "unknown", "window_stale", "window_unknown", "meter_unknown", "constraint_unknown", "timeout", "home_busy", "reset_unconfirmed"])? {
            unread += 1;
        }
    }

    if !used.is_empty() && used.len() == rows.len() {
        let mut names: Vec<String> = Vec::new();
        for window in used.iter().flatten() {
            let name = window_name(window)?;
            if !names.contains(&name) {
                names.push(name);
            }
        }
        names.sort_by_key(|name| name != "weekly");
        let mut what = names.join(" and ");
        if let Some(first) = what.get(..1) {
            what = cat!(first.to_ascii_uppercase(), &what[1..]);
        }
        // A time is promised only when one window of one account is all there is to wait for.
        let reset = match (&used[..], used.first().map(Vec::as_slice)) {
            ([_], Some([window])) => window.g("resetAt")?,
            _ => V::Null,
        };
        let headline = if reset.t()? {
            let at = Dto::of(&reset)?;
            let local = Dto { ticks: at.ticks, offset_minutes: local_offset_minutes(at)? }.month_day_time();
            format!("{what} allowance used until about {local}.")
        } else {
            format!("{what} allowance used.")
        };
        return note(headline, "Refresh after the estimated reset.");
    }

    if let Some((row, binding)) = buffer_hold(part, &rows, emergency)? {
        let mut parts = Vec::new();
        for window in &binding {
            let buffer = provider_margin(part, &row, window, emergency)?;
            parts.push(cat!(window.g("remainingPercent")?, "% ", window_name(window)?, " left · ", buffer, "% buffer"));
        }
        let action = if row.g("reserve")?.t()? {
            "A reserve account keeps its buffer."
        } else if emergency {
            "Wait for the reset."
        } else {
            "Use remaining allowance or keep the buffer."
        };
        return note(format!("Held · {}.", parts.join("; ")), action);
    }

    if ready > 0 {
        return note("Held · account selection is on hold.".to_string(), "Run hotpl8 explain.");
    }
    if sign_in == rows.len() {
        return note("Held · sign-in needed.".to_string(), "Sign in, then refresh.");
    }
    if unread == rows.len() {
        return note("Held · no current reading.".to_string(), "Run hotpl8 refresh.");
    }
    note("Held · accounts are stopped for different reasons.".to_string(), "Run hotpl8 explain.")
}

/// `$reasons`: a table keyed by slot name. Its comparison ignores case by the rules of
/// the current culture, so names that differ by case alone are not read.
#[derive(Default)]
struct Reasons(Vec<(String, V)>);
impl Reasons {
    fn find(&self, key: &str) -> R<Option<usize>> {
        for (index, (known, _)) in self.0.iter().enumerate() {
            if known == key {
                return Ok(Some(index));
            }
            if !printable(known) || !printable(key) || known.eq_ignore_ascii_case(key) {
                return unreadable();
            }
        }
        Ok(None)
    }
    fn put(&mut self, key: String, value: V) -> R<()> {
        match self.find(&key)? {
            Some(index) => self.0[index].1 = value,
            None => self.0.push((key, value)),
        }
        Ok(())
    }
    fn get(&self, key: &str) -> R<V> {
        Ok(self.find(key)?.map_or(V::Null, |index| self.0[index].1.clone()))
    }
}

/// The lines of status.txt for Codex: the account the next launch takes, then each
/// account and its windows.
pub fn format_codex_status(codex: &V, policy: &V, now: Dto) -> R<Vec<String>> {
    let recommended = codex.g("recommendedSlot")?;
    let mut chosen = if recommended.t()? { recommended.s()? } else { "unavailable".to_string() };
    let meter = codex.g("defaultMeter")?.s()?;
    let critical_accounts = capacity_accounts(&obj! {"providers" => hash! {"codex" => codex}}, policy, "codex", now, &meter, false)?;
    let states = codex.g("critical")?;
    // `$null.$name` is null whatever the name; any other name taken from data is checked.
    let state = if states.is_null() { V::Null } else { states.gd(&meter)? };
    let critical = critical_decision(&critical_accounts, policy, &chosen, &state, now)?;
    let mut reasons = Reasons::default();
    for slot in codex.g("slots")?.arr() {
        let mut reason = slot.g("status")?.sv()?;
        if reason.eq_s("ok")? {
            match catch(|| Ok(now.since(Dto::of(&slot.g("observedAt")?)?).total_seconds()))? {
                Some(age) => {
                    if age < -5.0 || age > 900.0 {
                        reason = "stale".into();
                    }
                }
                None => reason = "unknown".into(),
            }
            if reason.eq_s("ok")? && policy.t()? {
                reason = codex_eligibility(&slot, policy, &meter, now, critical.g("active")?.t()?)?;
            }
        }
        reasons.put(slot.g("id")?.s()?, reason)?;
    }
    // A cached selection is a historical decision. Choose again at display time,
    // without polling or rewriting the snapshot, and say when the two differ.
    let cached = if recommended.t()? { chosen.clone() } else { String::new() };
    if policy.t()? {
        let next = next_codex_slot(codex, policy, &meter, now)?;
        chosen = if next.t()? { next.s()? } else { "unavailable".to_string() };
    }
    if reasons.find(&chosen)?.is_none() || !reasons.get(&chosen)?.in_s(&["ok", "eligible"])? {
        chosen = "unavailable".to_string();
    }
    if !cached.is_empty() && !text_eq(&cached, &chosen)? {
        chosen = cat!(chosen, " (last collection chose ", cached, "; refresh required)");
    }
    let mut lines = vec![cat!("Codex: next launch = ", chosen, " | ", codex.g("status")?, " | observed ", codex.g("observedAt")?)];
    if policy.t()? {
        if let Some(note) = codex_note(codex, policy, &meter, now)? {
            lines.push(format!("  {} {}", note.headline, note.action));
        }
    }
    for slot in codex.g("slots")?.arr() {
        let reason = reasons.get(&slot.g("id")?.s()?)?;
        lines.push(cat!("  ", slot.g("label")?, " [", slot.g("id")?, "] ", reason, " | quota observed ", slot.g("observedAt")?));
        if let Some(reset) = crate::resets::badge(&slot, now) {
            lines.push(format!("    {}", reset.text));
        }
        for (name, bucket) in slot.g("buckets")?.props()? {
            let mut parts = Vec::new();
            for (window, w) in bucket.g("windows")?.props()? {
                let resets_at = w.g("resetsAt")?;
                let reset = if resets_at.is_null() {
                    "unknown".to_string()
                } else {
                    let at = Dto::from_unix_seconds(resets_at.to_long()?)?;
                    Dto { ticks: at.ticks, offset_minutes: local_offset_minutes(at)? }.month_day_time()
                };
                let duration = if text_eq(&window, "300")? { "5h" } else { "7d" };
                parts.push(cat!(duration, " ", w.g("remainingPercent")?, "% remaining; reset ", reset, " (", w.g("anchorState")?, ")"));
            }
            lines.push(cat!("    ", &*name, ": ", bucket.g("status")?, " | ", parts.join(" | "), " | warm: ", bucket.g("warm")?));
        }
    }
    Ok(lines)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::parse;

    /// An account as a collection leaves it: one weekly window, read at `observed`.
    fn slot(id: &str, observed: &str, used: i32) -> String {
        format!(
            r#"{{"id":"{id}","label":"{id}","status":"ok","observedAt":"{observed}","buckets":{{"codex":{{"meter":"codex","status":"observed","blockReason":null,"windows":{{"10080":{{"usedPercent":{used},"remainingPercent":{},"resetsAt":1789304400,"anchorState":"observed-active","observedAt":"2026-09-13T12:00:00.0000000+00:00"}}}},"warm":"not applicable: no five-hour window"}}}},"defaultModel":"fixture-model","modelProvider":"openai"}}"#,
            100 - used
        )
    }

    /// A choice made at collection is looked at again when it is shown, and what was
    /// collected is left as it was.
    #[test]
    fn a_choice_that_no_longer_holds_is_shown_as_none() {
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        crate::time::set_zone(Some(-300));
        let noon = "2026-09-13T12:00:00.0000000+00:00";
        let now = Dto::parse(noon).ok().unwrap();
        let policy = parse(r#"{"prefer":["a","b"],"defaultMeter":"codex","margin7dWork":5,"order":"soonest-reset","reserve":[],"margin5h":25,"margin7d":20,"modelMeters":{"fixture-model":"codex"},"slots":[{"id":"a","home":"home A"},{"id":"b","home":"home B"}]}"#, "").ok().unwrap();
        let shown = |first: &str| {
            let text = format!(r#"{{"observedAt":"{noon}","recommendations":{{"codex":"a"}},"slots":[{first},{}],"recommendedSlot":"a","defaultMeter":"codex"}}"#, slot("b", noon, 10));
            let status = parse(&text, "").ok().unwrap();
            let lines = format_codex_status(&status, &policy, now).ok().unwrap();
            assert_eq!(crate::json::write(&status, 24).ok().unwrap(), crate::json::write(&parse(&text, "").ok().unwrap(), 24).ok().unwrap());
            lines
        };
        let window = |left: i32| format!("    codex: observed | 7d {left}% remaining; reset 09-13 08:00 -05:00 (observed-active) | warm: not applicable: no five-hour window");
        let other = "  b [b] eligible | quota observed 2026-09-13T12:00:00.0000000+00:00";
        assert_eq!(
            shown(&slot("a", "2026-09-13T11:00:00.0000000+00:00", 10)),
            ["Codex: next launch = unavailable (last collection chose a; refresh required) |  | observed 2026-09-13T12:00:00.0000000+00:00", "  a [a] stale | quota observed 2026-09-13T11:00:00.0000000+00:00", &window(90), other, &window(90)]
        );
        assert_eq!(
            shown(&slot("a", noon, 100)),
            ["Codex: next launch = unavailable (last collection chose a; refresh required) |  | observed 2026-09-13T12:00:00.0000000+00:00", "  a [a] below_margin | quota observed 2026-09-13T12:00:00.0000000+00:00", &window(0), other, &window(90)]
        );
        assert_eq!(
            shown(&slot("a", noon, 10)),
            ["Codex: next launch = a |  | observed 2026-09-13T12:00:00.0000000+00:00", "  a [a] eligible | quota observed 2026-09-13T12:00:00.0000000+00:00", &window(90), other, &window(90)]
        );
        crate::time::set_zone(None);
    }

    #[test]
    fn overview_distinguishes_a_lapsed_choice_from_a_selection_hold() {
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let noon = "2026-09-13T12:00:00.0000000+00:00";
        let now = Dto::parse(noon).ok().unwrap();
        let policy = parse(r#"{"codex":{"prefer":["a","b"],"defaultMeter":"codex","margin7dWork":5,"order":"soonest-reset","reserve":[],"margin5h":25,"margin7d":20,"slots":[{"id":"a"},{"id":"b"}]}}"#, "").ok().unwrap();
        let shown = |extra: &str| {
            let old = slot("a", "2026-09-13T10:00:00.0000000+00:00", 10);
            let fresh = slot("b", noon, 10);
            let text = format!(r#"{{"providers":{{"codex":{{"slots":[{old},{fresh}],"defaultMeter":"codex","recommendedSlot":"a"{extra}}}}}}}"#);
            let snapshot = parse(&text, "").ok().unwrap();
            let overview = crate::overview::provider_overview(&snapshot, &policy, now).ok().unwrap().g("codex").ok().unwrap();
            assert!(overview.g("selected").ok().unwrap().is_null());
            overview.g("availability").ok().unwrap().s().ok().unwrap()
        };
        assert_eq!(shown(""), "Account available - refresh required");
        assert_eq!(shown(r#","hold":{"slot":"a","until":"2026-09-13T13:00:00Z"}"#), "Account available - selection held");
        assert_eq!(shown(r#","hold":{"slot":"a","until":"2026-09-13T11:00:00Z"}"#), "Account available - refresh required");
    }

    /// A choice the collection could not make is made again when it is shown, so status
    /// names the account the overview and the next launch do, without a new collection.
    #[test]
    fn a_setting_changed_after_a_collection_is_shown_at_once() {
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        let noon = "2026-09-13T12:00:00.0000000+00:00";
        let now = Dto::parse(noon).ok().unwrap();
        let text = format!(r#"{{"observedAt":"{noon}","slots":[{}],"recommendedSlot":null,"defaultMeter":"codex"}}"#, slot("a", noon, 96));
        let status = parse(&text, "").ok().unwrap();
        let policy = |emergency: &str, more: &str| {
            parse(&format!(r#"{{"prefer":["a"],"defaultMeter":"codex","margin7dWork":5,"order":"soonest-reset","reserve":[],"margin5h":25,"margin7d":20,"slots":[{{"id":"a","home":"home A"}}]{emergency}{more}}}"#), "").ok().unwrap()
        };
        let first = |policy: &V, status: &V| format_codex_status(status, policy, now).ok().unwrap()[0].clone();
        let critical_on = r#","critical":{"enabled":true,"enterPercent":25,"exitPercent":30,"drainToZero":true}"#;
        let said = |policy: &V, status: &V| format_codex_status(status, policy, now).ok().unwrap()[1].clone();
        assert_eq!(said(&policy("", ""), &status), "  Held · 4% weekly left · 5% buffer. Use remaining allowance or keep the buffer.");
        assert_eq!(said(&policy(critical_on, ""), &status), "  Ready · 4% weekly left. A long turn may hit the limit.");
        let observed = "|  | observed 2026-09-13T12:00:00.0000000+00:00";
        assert_eq!(first(&policy("", ""), &status), format!("Codex: next launch = unavailable {observed}"));
        assert_eq!(first(&policy(critical_on, ""), &status), format!("Codex: next launch = a {observed}"));
        assert_eq!(first(&policy(critical_on, r#","disabled":["a"]"#), &status), format!("Codex: next launch = unavailable {observed}"));
        // The other way: the setting is taken away after a collection chose with it.
        let chose = parse(&text.replace("\"recommendedSlot\":null", "\"recommendedSlot\":\"a\""), "").ok().unwrap();
        assert_eq!(first(&policy("", ""), &chose), format!("Codex: next launch = unavailable (last collection chose a; refresh required) {observed}"));
    }

    #[test]
    fn a_held_launch_says_what_holds_it() {
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        crate::time::set_zone(Some(-300));
        let noon = "2026-09-13T12:00:00.0000000+00:00";
        let now = Dto::parse(noon).ok().unwrap();
        let policy = parse(r#"{"prefer":["a","b"],"defaultMeter":"codex","margin7dWork":5,"order":"soonest-reset","reserve":["b"],"margin5h":25,"margin7d":20,"slots":[{"id":"a","home":"home A"},{"id":"b","home":"home B"}]}"#, "").ok().unwrap();
        let said = |slots: &[String]| {
            let status = parse(&format!(r#"{{"observedAt":"{noon}","slots":[{}],"defaultMeter":"codex"}}"#, slots.join(",")), "").ok().unwrap();
            let note = codex_note(&status, &policy, "codex", now).ok().unwrap();
            note.map(|note| format!("{} {}", note.headline, note.action))
        };
        let a = |used: i32| slot("a", noon, used);
        assert_eq!(said(&[a(50)]), None);
        assert_eq!(said(&[a(92)]).as_deref(), Some("Ready · 8% weekly left. A long turn may hit the limit."));
        assert_eq!(said(&[a(100)]).as_deref(), Some("Weekly allowance used until about 09-13 08:00 -05:00. Refresh after the estimated reset."));
        // Two accounts may come back at different times, so none is promised.
        assert_eq!(said(&[a(100), slot("b", noon, 100)]).as_deref(), Some("Weekly allowance used. Refresh after the estimated reset."));
        assert_eq!(said(&[slot("b", noon, 85)]).as_deref(), Some("Held · 15% weekly left · 20% buffer. A reserve account keeps its buffer."));
        // The account with the most left speaks for both.
        assert_eq!(said(&[a(97), slot("b", noon, 100)]).as_deref(), Some("Held · 3% weekly left · 5% buffer. Use remaining allowance or keep the buffer."));
        // No percentage is quoted from an old reading.
        assert_eq!(said(&[slot("a", "2026-09-13T11:00:00.0000000+00:00", 96)]).as_deref(), Some("Held · no current reading. Run hotpl8 refresh."));
        assert_eq!(said(&[a(96).replace(r#""status":"ok""#, r#""status":"authentication_required""#)]).as_deref(), Some("Held · sign-in needed. Sign in, then refresh."));
        assert_eq!(said(&[]), None);
        crate::time::set_zone(None);
    }

    /// The account in use under soonest-reset whose five-hour window is unconfirmed and has
    /// no reset time: with nothing used in it, it has not started and is kept beside an
    /// account that resets days later; with some of it used, it is eligible but not kept.
    #[test]
    fn soonest_reset_keeps_a_codex_account_only_while_its_five_hour_window_is_unused() {
        let noon = "2026-09-13T12:00:00.0000000+00:00";
        let now = Dto::parse(noon).ok().unwrap();
        let policy = parse(r#"{"prefer":["a","b"],"defaultMeter":"codex","order":"soonest-reset","reserve":[],"margin5h":25,"margin7d":20,"resetLeadMin":10,"slots":[{"id":"a","home":"home A"},{"id":"b","home":"home B"}]}"#, "").ok().unwrap();
        let window = |minutes: &str, used: i32, reset: &str, anchor: &str| {
            format!(r#""{minutes}":{{"usedPercent":{used},"remainingPercent":{},"resetsAt":{reset},"anchorState":"{anchor}","observedAt":"{noon}"}}"#, 100 - used)
        };
        let slot = |id: &str, windows: &str| {
            parse(&format!(r#"{{"id":"{id}","label":"{id}","status":"ok","observedAt":"{noon}","buckets":{{"codex":{{"meter":"codex","status":"observed","blockReason":null,"windows":{{{windows}}}}}}},"defaultModel":"fixture-model","modelProvider":"openai"}}"#), "").ok().unwrap()
        };
        let other = slot("b", &window("10080", 10, "1789563600", "observed-active"));
        let in_use = |used: i32| slot("a", &format!("{},{}", window("300", used, "null", "unconfirmed"), window("10080", 3, "1789822800", "observed-active")));
        let chosen = |used: i32| select_codex_slot(&[in_use(used), other.clone()], &policy, "codex", "a", &V::Null, now, &V::Null).ok().unwrap().s().ok().unwrap();
        assert_eq!(chosen(0), "a");
        assert_eq!(chosen(10), "b");
    }
}
