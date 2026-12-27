//! `hotpl8 tray`: what the tray shows and what it may announce, worked out in one start.
//! The window, its menu and which announcements it already made stay with src/tray.ps1. The
//! notify command (notify.rs) delivers the same alerts, from [`alerts`].

use crate::automation::work_time;
use crate::capacity::{fresh_timestamp, quiet};
use crate::codex::{codex_eligibility, next_codex_slot};
use crate::cswap::{sign_in_left_text, sign_in_notice};
use crate::insights::{format_explanation, format_forecast, health, name_text};
use crate::overview::{format_overview, provider_overview, upper};
use crate::ps::*;
use crate::registry::{configured_providers, provider_view};
use crate::time::Dto;
use crate::{cat, obj};

/// `$line -match '(?i)^' + $start`, for a start of printable ASCII. The four characters
/// outside ASCII that some runtime reads as a letter's other case are not read.
fn starts(line: &str, start: &str) -> R<bool> {
    let mut rest = line.chars();
    for wanted in start.chars() {
        match rest.next() {
            Some(found) if found.eq_ignore_ascii_case(&wanted) => {}
            Some('\u{130}' | '\u{131}' | '\u{17f}' | '\u{212a}') if wanted.is_ascii_alphabetic() => return unreadable(),
            _ => return Ok(false),
        }
    }
    Ok(true)
}

/// `$text -replace ('(?i)^' + [regex]::Escape($family) + $after), ($name + $after)`
fn renamed(text: &str, family: &str, after: &str, name: &str) -> R<String> {
    if name.contains('$') || !printable(family) {
        return unreadable();
    }
    let start = cat!(family, after);
    if !starts(text, &start)? {
        return Ok(text.to_string());
    }
    Ok(cat!(name, after, &text[start.len()..]))
}

/// Test-Hotpl8CodexReadRetrying: one busy or slow read is not an outage.
pub(crate) fn read_retrying(slot: &V, now: Dto) -> R<bool> {
    Ok(slot.g("status")?.in_s(&["home_busy", "timeout"])? && fresh_timestamp(&slot.g("observedAt")?, now)?)
}

/// Get-Hotpl8CodexAccountState
pub fn codex_account_state(slot: &V, part: &V, provider: &V, now: Dto) -> R<String> {
    if !slot.t()? {
        return Ok("NO OBSERVATION".to_string());
    }
    let status = slot.g("status")?;
    if slot.g("id")?.is_in(&part.g("disabled")?)? || status.eq_s("disabled")? {
        return Ok("DISABLED".to_string());
    }
    if read_retrying(slot, now)? {
        return Ok("READ RETRYING".to_string());
    }
    if status.ne_s("ok")? {
        return upper(&status.s()?.replace('_', " "));
    }
    if !fresh_timestamp(&slot.g("observedAt")?, now)? {
        return Ok("STALE".to_string());
    }
    for (_, window) in slot.path(&["buckets", "codex", "windows"])?.props()? {
        let remaining = window.g("remainingPercent")?;
        if remaining.is_number() && remaining.eq_i(0)? {
            return Ok("EXHAUSTED".to_string());
        }
    }
    let eligibility = codex_eligibility(slot, part, "codex", now, provider.path(&["critical", "codex", "active"])?.t()?)?;
    if eligibility.eq_s("eligible")? {
        let next = next_codex_slot(provider, part, "codex", now)?;
        return Ok(if slot.g("id")?.eq(&next)? { "NEXT LAUNCH" } else { "AVAILABLE" }.to_string());
    }
    Ok(if eligibility.eq_s("below_margin")? {
        "LOW BALANCE"
    } else if eligibility.eq_s("blocked")? {
        "BLOCKED"
    } else {
        "LIMIT UNCONFIRMED"
    }
    .to_string())
}

/// `[string]$used + '%'`, or `unknown` without a reading.
fn used_text(used: &V) -> R<String> {
    if used.is_null() {
        return Ok("unknown".to_string());
    }
    Ok(cat!(used.s()?, "%"))
}

/// Each account of one provider's view, as its family names it.
fn account_lines(snapshot: &V, policy: &V, now: Dto) -> R<Vec<String>> {
    let mut lines = Vec::new();
    for s in snapshot.g("slots")?.arr() {
        if !s.t()? {
            continue;
        }
        let fresh = (s.g("fresh")?.t()? && fresh_timestamp(&s.g("observedAt")?, now)?) || (!s.g("fresh")?.t()? && quiet(&s, now)?);
        let unreported = s.g("limit5h")?.eq_s("unreported")?;
        lines.push(cat!("Claude ", s.g("label")?, ": ", s.g("status")?, if fresh { "" } else if unreported { " / incomplete" } else { " / stale" }));
        if s.g("limit5h")?.eq_s("none")? {
            lines.push(cat!("  weekly used: ", used_text(&s.g("used7d")?)?));
        } else if unreported {
            lines.push(cat!("  5h used: not reported; weekly used: ", used_text(&s.g("used7d")?)?));
        } else {
            lines.push(cat!("  5h used: ", used_text(&s.g("used5h")?)?, "; weekly used: ", used_text(&s.g("used7d")?)?));
        }
        if fresh && s.g("forecast")?.t()? {
            lines.push(cat!("  ", format_forecast(&s.g("forecast")?)?));
        }
        if s.g("warmOutcome")?.t()? {
            lines.push(cat!("  warm: ", s.path(&["warmOutcome", "outcome"])?));
        }
        if s.g("actionBlock")?.t()? {
            lines.push(cat!("  warming: ", s.g("actionBlock")?));
        }
    }
    let codex = snapshot.path(&["providers", "codex"])?;
    for s in codex.g("slots")?.each() {
        let fresh = s.g("status")?.eq_s("ok")? && fresh_timestamp(&s.g("observedAt")?, now)?;
        lines.push(cat!("Codex ", s.g("label")?, " [", s.g("id")?, "]: ", codex_account_state(&s, &policy.g("codex")?, &codex, now)?));
        for (name, bucket) in s.g("buckets")?.props()? {
            if text_eq(&name, "codex_bengalfox")? {
                continue;
            }
            for (minutes, window) in bucket.g("windows")?.props()? {
                lines.push(cat!("  ", &*name, " ", &*minutes, "m: ", window.g("usedPercent")?, "% used; reset ", window.g("anchorState")?));
            }
            if fresh && bucket.g("forecast")?.t()? {
                lines.push(cat!("  ", format_forecast(&bucket.g("forecast")?)?));
            }
        }
    }
    Ok(lines)
}

/// Something to announce once: `key` names what it is about.
pub struct Alert {
    pub key: String,
    /// What sort of alert it is, in a word a notify command can test.
    pub kind: &'static str,
    /// The registered provider and the account it is about, where it is about one.
    pub provider: Option<String>,
    pub slot: Option<String>,
    pub title: String,
    pub text: String,
    /// An announcement that stays made until then, though the alert goes away and comes back.
    pub until: Option<Dto>,
}
impl Alert {
    fn new(kind: &'static str, key: String, title: &str, text: String) -> Alert {
        Alert { key, kind, provider: None, slot: None, title: title.to_string(), text, until: None }
    }
    fn about(self, slot: &V) -> R<Alert> {
        Ok(Alert { slot: Some(slot.s()?), ..self })
    }
}

/// A pace that runs out before its reset.
fn runs_out(forecast: &V) -> R<bool> {
    Ok(forecast.t()? && !forecast.g("lastsToReset")?.t()?)
}

/// How near its reset, and with how much left, a weekly window is worth a word.
struct Unused {
    seconds: f64,
    percent: f64,
}
impl Unused {
    /// What the policy asks for, or nothing when it does not ask.
    fn asked(policy: &V) -> R<Option<Unused>> {
        let asked = policy.g("unusedQuotaAlert")?;
        if !asked.g("enabled")?.is_true()? {
            return Ok(None);
        }
        let set = |name: &str, usual: f64| -> R<f64> {
            let value = asked.g(name)?;
            if value.is_null() { Ok(usual) } else { value.dbl() }
        };
        Ok(Some(Unused { seconds: set("hours", 6.0)? * 3600.0, percent: set("percent", 40.0)? }))
    }

    /// The alert for one account's weekly window, when that much of it is about to go. The
    /// reset is remembered an hour past its time: providers move it by seconds between
    /// readings, and the same week is not announced twice.
    fn alert(&self, key: String, title: &str, slot: &V, used: &V, reset: Dto, now: Dto) -> R<Option<Alert>> {
        let left = reset.since(now).total_seconds();
        if !used.is_number() || left <= 0.0 || left > self.seconds {
            return Ok(None);
        }
        let unused = 100.0 - used.dbl()?;
        if unused < self.percent {
            return Ok(None);
        }
        let text = format!("Slot {}: {}% of this week's quota is unused and is lost at the reset in {}.", slot.s()?, unused.floor(), sign_in_left_text(left));
        let mut alert = Alert::new("weekly-unused", key, title, text).about(slot)?;
        alert.until = Some(reset.plus_seconds(3600)?);
        Ok(Some(alert))
    }
}

/// Whether anything may be announced now: the owner asked for it, and works at this hour.
pub fn may_announce(policy: &V, now: Dto) -> R<bool> {
    Ok(policy.g("notificationsEnabled")?.is_true()? && work_time(&policy.path(&["automation", "schedule"])?, now)?)
}

/// Which subscription an alert is about. A reading that names none goes by its slot, so that
/// two such accounts are not taken for one.
fn stream(account: &V, slot: &str) -> R<String> {
    let stream = account.g("streamKey")?;
    if stream.t()? { stream.s() } else { Ok(cat!("slot-", account.g(slot)?)) }
}

/// What one provider's view gives to announce.
fn view_alerts(snapshot: &V, policy: &V, now: Dto) -> R<Vec<Alert>> {
    let mut alerts = Vec::new();
    let unused = Unused::asked(policy)?;
    let collector = snapshot.g("collector")?;
    let state = health(&collector, now, "")?;
    let repeated = collector.g("incompleteRuns")?.ge_i(2)?;
    if state == "collector stalled" || state == "collector overdue" || (state == "provider checks incomplete" && repeated) {
        alerts.push(Alert::new("collector", "collector".to_string(), "HotPl8 needs attention", cat!(state, ". Run hotpl8 doctor.")));
    }
    for s in snapshot.g("slots")?.arr() {
        if s.g("status")?.in_s(&["relogin_required", "no_credentials"])? {
            let text = cat!("Slot ", s.g("slot")?, " needs sign-in. Run: hotpl8 renew");
            alerts.push(Alert::new("sign-in-needed", cat!("claude/", s.g("slot")?, "/auth"), "Claude sign-in needed", text).about(&s.g("slot")?)?);
        } else if let Some(notice) = sign_in_notice(&s.g("signInEndsAt")?, now)? {
            let text = cat!("Slot ", s.g("slot")?, " ", notice, ". Run: hotpl8 renew");
            alerts.push(Alert::new("sign-in-ending", cat!("claude/", s.g("slot")?, "/sign-in-end"), "Claude sign-in ending", text).about(&s.g("slot")?)?);
        }
        let fresh = s.g("fresh")?.t()? && fresh_timestamp(&s.g("observedAt")?, now)?;
        if fresh && runs_out(&s.g("forecast")?)? {
            // Identity and window duration identify the stream; recovery rearms it.
            let alert = Alert::new("weekly-may-run-out", cat!("claude/", s.g("streamKey")?, "/weekly"), "Claude weekly quota may run out", format_forecast(&s.g("forecast")?)?);
            alerts.push(alert.about(&s.g("slot")?)?);
        }
        if let Some(unused) = unused.as_ref().filter(|_| fresh) {
            let reset = s.g("reset7d")?;
            if reset.t()? && !s.g("slot")?.is_in(&policy.g("disabled")?)? {
                let key = cat!("claude/", stream(&s, "slot")?, "/unused");
                alerts.extend(unused.alert(key, "Claude weekly quota going unused", &s.g("slot")?, &s.g("used7d")?, Dto::of(&reset)?, now)?);
            }
        }
    }
    let codex = snapshot.path(&["providers", "codex"])?;
    for s in codex.g("slots")?.each() {
        if s.g("status")?.in_s(&["authentication_required", "subscription_login_required"])? {
            alerts.push(Alert::new("sign-in-needed", cat!("codex/", s.g("id")?, "/auth"), "Codex sign-in needed", cat!("Slot ", s.g("id")?, " needs native sign-in.")).about(&s.g("id")?)?);
        }
        let fresh = s.g("status")?.eq_s("ok")? && fresh_timestamp(&s.g("observedAt")?, now)?;
        for (name, bucket) in s.g("buckets")?.props()? {
            if fresh && runs_out(&bucket.g("forecast")?)? {
                let key = cat!("codex/", s.g("streamKey")?, "/", &*name, "/weekly");
                alerts.push(Alert::new("weekly-may-run-out", key, "Codex weekly quota may run out", format_forecast(&bucket.g("forecast")?)?).about(&s.g("id")?)?);
            }
            // The one meter the policy launches by. A window with no confirmed anchor has
            // not started, so nothing of it is about to be lost.
            let Some(unused) = unused.as_ref().filter(|_| fresh) else { continue };
            let window = bucket.g("windows")?.g("10080")?;
            if codex.g("defaultMeter")?.eq_s(&name)?
                && bucket.g("status")?.eq_s("observed")?
                && window.g("anchorState")?.eq_s("observed-active")?
                && !s.g("id")?.is_in(&policy.path(&["codex", "disabled"])?)?
            {
                let key = cat!("codex/", stream(&s, "id")?, "/unused");
                let reset = Dto::from_unix_seconds(window.g("resetsAt")?.to_long()?)?;
                alerts.extend(unused.alert(key, "Codex weekly quota going unused", &s.g("id")?, &window.g("usedPercent")?, reset, now)?);
            }
        }
    }
    if fresh_timestamp(&snapshot.g("generatedAt")?, now)? {
        let accounts = filter(&snapshot.path(&["decision", "accounts"])?.arr(), |account| account.t())?;
        let eligible = filter(&accounts, |account| {
            let reason = account.g("reason")?;
            Ok(!reason.is_null() && starts(&reason.s()?, "eligible_")?)
        })?;
        if !accounts.is_empty() && eligible.is_empty() {
            alerts.push(Alert::new("no-eligible-account", "claude/no-eligible".to_string(), "No eligible Claude account", "Run hotpl8 explain for the recorded reasons.".to_string()));
        }
        for d in codex.g("decisions")?.each() {
            let accounts = d.g("accounts")?.each();
            if d.g("meter")?.eq(&codex.g("defaultMeter")?)? && !accounts.is_empty() && filter(&accounts, |account| account.g("reason")?.eq_s("eligible"))?.is_empty() {
                alerts.push(Alert::new("no-eligible-account", cat!("codex/", d.g("meter")?, "/no-eligible"), "No eligible Codex account", "Run hotpl8 explain before the next launch.".to_string()));
            }
        }
    }
    Ok(alerts)
}

/// Everything there is to announce now, over every provider: each alert named for the
/// provider it is about, and none twice. Nothing is announced unless the owner asked for it,
/// or outside the hours they work.
pub fn alerts(snapshot: &V, policy: &V, now: Dto) -> R<Vec<Alert>> {
    let (mut alerts, mut seen) = (Vec::new(), Keys::new());
    if !may_announce(policy, now)? {
        return Ok(alerts);
    }
    for registration in configured_providers(policy, false)? {
        let id = registration.g("id")?.s()?;
        let view = provider_view(snapshot, policy, &id, &["providerOverview", "parkCandidates"])?;
        let (family, name) = (view.g("provider")?.s()?, name_text(&registration.g("name")?)?);
        for mut alert in view_alerts(&view.g("snapshot")?, &view.g("policy")?, now)? {
            if starts(&alert.key, &cat!(family, "/"))? {
                alert.key = cat!(id, &alert.key[family.len()..]);
                alert.title = renamed(&alert.title, &family, "", &name)?;
                alert.provider = Some(id.clone());
            }
            if !seen.contains(&alert.key)? {
                seen.insert(&alert.key)?;
                alerts.push(alert);
            }
        }
    }
    Ok(alerts)
}

/// What the tray shows, with `notify`: whether it may announce anything now. The tray
/// asks that before it reads which announcements it has already made, so a quiet hour
/// forgets none of them.
///
/// `snapshot` is one `read_snapshot` returned: either nothing at all, or a snapshot that
/// carries its `providerOverview` already worked out for this policy and instant.
pub fn model(snapshot: &V, policy: &V, now: Dto) -> R<V> {
    let overview = if snapshot.t()? { snapshot.g("providerOverview")? } else { provider_overview(snapshot, policy, now)? };
    let mut details = format_overview(&overview)?;
    details.extend(format_explanation(snapshot, now, false)?);
    for registration in configured_providers(policy, false)? {
        let view = provider_view(snapshot, policy, &registration.g("id")?.s()?, &["providerOverview", "parkCandidates"])?;
        let (family, name) = (view.g("provider")?.s()?, name_text(&registration.g("name")?)?);
        for line in account_lines(&view.g("snapshot")?, &view.g("policy")?, now)? {
            details.push(renamed(&line, &family, " ", &name)?);
        }
    }
    let mut shown = Vec::new();
    for alert in alerts(snapshot, policy, now)? {
        let told = obj! {"key" => alert.key, "title" => alert.title, "text" => alert.text};
        if let Some(until) = alert.until {
            told.add_member("until", until.utc().o().into(), true)?;
        }
        shown.push(told);
    }
    let details: Vec<String> = details.iter().map(|line| safe_text(line)).collect();
    Ok(obj! {
        "providerOverview" => overview,
        "title" => cat!("HotPl8 - ", health(&snapshot.g("collector")?, now, "")?),
        "details" => details.join(if cfg!(windows) { "\r\n" } else { "\n" }),
        "alerts" => shown,
        "notify" => may_announce(policy, now)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::{parse, write};

    /// A Sunday.
    const NOON: &str = "2026-09-13T12:00:00.0000000+00:00";
    const HOUR_AGO: &str = "2026-09-13T11:00:00.0000000+00:00";
    const RUNS_OUT: &str = r#"{"pace":"fast","secondsToLimit":7200,"lastsToReset":false}"#;
    const PACE: &str = "Weekly pace: fast; ~2h to limit at cycle-average usage; may run out before reset";

    fn noon() -> Dto {
        crate::display::packaged_data(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
        crate::time::set_zone(Some(0));
        set_core(false);
        Dto::parse(NOON).ok().unwrap()
    }

    fn policy(more: &str) -> V {
        let codex = r#"{"prefer":["a","b"],"defaultMeter":"codex","margin7dWork":5,"order":"soonest-reset","reserve":[],"margin5h":25,"margin7d":20,"modelMeters":{"fixture-model":"codex"},"slots":[{"id":"a","home":"home A"},{"id":"b","home":"home B"}]}"#;
        parse(&format!(r#"{{"schemaVersion":2,"mode":"monitor","prefer":[1,2],"codex":{codex}{more}}}"#), "").ok().unwrap()
    }

    /// A Codex account as a collection leaves it: one weekly window, on a pace that runs out.
    fn account(id: &str, status: &str, observed: &str, used: i32) -> String {
        format!(
            r#"{{"id":"{id}","label":"{id}","status":"{status}","streamKey":"stream-{id}","observedAt":"{observed}","buckets":{{"codex":{{"meter":"codex","status":"observed","blockReason":null,"forecast":{RUNS_OUT},"windows":{{"10080":{{"usedPercent":{used},"remainingPercent":{},"resetsAt":1789304400,"anchorState":"observed-active","observedAt":"{observed}"}}}}}}}},"defaultModel":"fixture-model","modelProvider":"openai"}}"#,
            100 - used
        )
    }

    /// One Claude account read now and one that must sign in; two Codex accounts.
    fn snapshot(codex: &[String], policy: &V, now: Dto) -> V {
        let text = format!(
            r#"{{"generatedAt":"{NOON}","collector":{{"startedAt":"{NOON}","completedAt":"{NOON}","status":"ok"}},"slots":[{{"slot":1,"label":"one","status":"ok","fresh":true,"observedAt":"{NOON}","used5h":10,"used7d":54,"streamKey":"stream-one","forecast":{RUNS_OUT}}},{{"slot":2,"label":"two","status":"relogin_required","fresh":false,"observedAt":"{NOON}","used5h":null,"used7d":null}}],"decision":{{"policy":"balanced","reason":"switch held","accounts":[{{"slot":1,"reason":"model_below_margin","rank":1}}]}},"providers":{{"codex":{{"observedAt":"{NOON}","defaultMeter":"codex","recommendedSlot":"a","recommendations":{{"codex":"a"}},"slots":[{}],"decisions":[{{"meter":"codex","reason":"none","accounts":[{{"slot":"a","reason":"below_margin"}}]}}]}}}}}}"#,
            codex.join(",")
        );
        let snapshot = parse(&text, "").ok().unwrap();
        snapshot.add_member("providerOverview", provider_overview(&snapshot, policy, now).ok().unwrap(), true).ok().unwrap();
        snapshot
    }

    fn lines(shown: &V) -> Vec<String> {
        shown.g("details").ok().unwrap().s().ok().unwrap().lines().map(str::to_string).collect()
    }

    fn keys(shown: &V) -> Vec<String> {
        shown.g("alerts").ok().unwrap().arr().iter().map(|alert| alert.g("key").ok().unwrap().s().ok().unwrap()).collect()
    }

    #[test]
    fn a_line_start_is_compared_without_case_and_a_family_takes_its_registered_name() {
        assert!(starts("CODEX: ready", "Codex:").ok().unwrap());
        assert!(!starts("Codex", "Codex:").ok().unwrap());
        assert!(!starts(" Codex: ready", "Codex:").ok().unwrap());
        // U+212A reads as a k to a runtime that ignores case; it is not guessed at.
        assert!(starts("\u{212a}odex", "kodex").is_err());
        assert!(!starts("\u{212a}odex", "1odex").ok().unwrap());
        assert_eq!(renamed("codex a [a]: STALE", "Codex", " ", "Fictional").ok().unwrap(), "Fictional a [a]: STALE");
        assert_eq!(renamed("  codex 10080m", "codex", " ", "Fictional").ok().unwrap(), "  codex 10080m");
        assert_eq!(renamed("Codex sign-in needed", "codex", "", "Fictional").ok().unwrap(), "Fictional sign-in needed");
        assert!(renamed("Codex a", "codex", " ", "Fic$1tional").is_err());
    }

    #[test]
    fn a_codex_account_is_named_by_the_first_thing_that_stops_it() {
        let now = noon();
        let policy = policy("");
        let part = policy.g("codex").ok().unwrap();
        // Which account is next is judged from the accounts collected, not from the name the
        // collection left: here it left none, as after a setting was changed.
        let provider = parse(&format!(r#"{{"defaultMeter":"codex","recommendedSlot":null,"slots":[{},{}]}}"#, account("a", "ok", NOON, 10), account("b", "ok", NOON, 10)), "").ok().unwrap();
        let state = |text: &str, part: &V| codex_account_state(&parse(text, "").ok().unwrap(), part, &provider, now).ok().unwrap();
        // A choice that was collected and no longer holds marks no other account.
        let lapsed = parse(&format!(r#"{{"defaultMeter":"codex","recommendedSlot":"a","slots":[{},{}]}}"#, account("a", "ok", NOON, 100), account("b", "ok", NOON, 10)), "").ok().unwrap();
        assert_eq!(codex_account_state(&parse(&account("b", "ok", NOON, 10), "").ok().unwrap(), &part, &lapsed, now).ok().unwrap(), "AVAILABLE");
        assert_eq!(codex_account_state(&V::Null, &part, &provider, now).ok().unwrap(), "NO OBSERVATION");
        assert_eq!(state(&account("a", "disabled", NOON, 10), &part), "DISABLED");
        let off = parse(r#"{"disabled":["a"]}"#, "").ok().unwrap();
        assert_eq!(state(&account("a", "ok", NOON, 10), &off), "DISABLED");
        assert_eq!(state(&account("a", "timeout", NOON, 10), &part), "READ RETRYING");
        assert_eq!(state(&account("a", "home_busy", NOON, 10), &part), "READ RETRYING");
        assert_eq!(state(&account("a", "timeout", HOUR_AGO, 10), &part), "TIMEOUT");
        assert_eq!(state(&account("a", "authentication_required", NOON, 10), &part), "AUTHENTICATION REQUIRED");
        assert_eq!(state(&account("a", "ok", HOUR_AGO, 10), &part), "STALE");
        assert_eq!(state(&account("a", "ok", NOON, 100), &part), "EXHAUSTED");
        assert_eq!(state(&account("a", "ok", NOON, 10), &part), "NEXT LAUNCH");
        assert_eq!(state(&account("b", "ok", NOON, 10), &part), "AVAILABLE");
        assert_eq!(state(&account("a", "ok", NOON, 97), &part), "LOW BALANCE");
    }

    #[test]
    fn the_window_shows_each_account_under_one_copy_of_its_provider() {
        let now = noon();
        let policy = policy("");
        let snapshot = snapshot(&[account("a", "ok", NOON, 10), account("b", "authentication_required", NOON, 100)], &policy, now);
        let before = write(&snapshot, 24).ok().unwrap();
        let shown = model(&snapshot, &policy, now).ok().unwrap();
        assert_eq!(write(&snapshot, 24).ok().unwrap(), before);
        assert_eq!(shown.g("title").ok().unwrap().s().ok().unwrap(), "HotPl8 - recent collection completed");
        assert_eq!(write(&shown.g("providerOverview").ok().unwrap(), 24).ok().unwrap(), write(&snapshot.g("providerOverview").ok().unwrap(), 24).ok().unwrap());
        let lines = lines(&shown);
        // The overview is shown once, above the reasons recorded for it.
        for (start, times) in [("CLAUDE:", 1), ("CODEX:", 1), ("  Capacity:", 2), ("  Membership:", 2), ("  Next reset:", 1), ("Weekly headroom", 1)] {
            assert_eq!(lines.iter().filter(|line| line.starts_with(start)).count(), times, "{start}");
        }
        let pace = format!("  {PACE}");
        let has = |wanted: &[&str]| lines.windows(wanted.len()).any(|found| found == wanted);
        assert!(has(&["Observed: 2026-09-13T12:00:00.0000000+00:00", "Claude: switch held; policy balanced", "  slot 1: model_below_margin; rank 1", "Codex codex: next launch none; policy ", "  a: below_margin; reserve="]));
        // One line for each account there is, and none for an account there is not.
        assert_eq!(lines.iter().filter(|line| line.starts_with("Claude ") || line.starts_with("Codex ")).count(), 5, "{lines:?}");
        assert!(has(&["Native launches use the recommendation. Managed host sessions require their own confirmed routing evidence."]));
        assert!(has(&["Claude one: ok", "  5h used: 10%; weekly used: 54%", &pace, "Claude two: relogin_required / stale", "  5h used: unknown; weekly used: unknown"]));
        assert!(has(&["Codex a [a]: NEXT LAUNCH", "  codex 10080m: 10% used; reset observed-active", &pace, "Codex b [b]: AUTHENTICATION REQUIRED", "  codex 10080m: 100% used; reset observed-active"]));
    }

    #[test]
    fn a_provider_that_is_not_set_up_is_given_no_account_and_no_announcement() {
        let now = noon();
        let asked = parse(r#"{"schemaVersion":2,"mode":"monitor","prefer":[1,2],"notificationsEnabled":true}"#, "").ok().unwrap();
        let text = format!(r#"{{"generatedAt":"{NOON}","collector":{{"startedAt":"{NOON}","completedAt":"{NOON}","status":"ok"}},"slots":[{{"slot":1,"label":"one","status":"ok","fresh":true,"observedAt":"{NOON}","used5h":10,"used7d":54}}],"decision":{{"policy":"prefer","reason":"stay","accounts":[{{"slot":1,"reason":"eligible_active","rank":1}}]}},"providers":{{}}}}"#);
        let snapshot = parse(&text, "").ok().unwrap();
        snapshot.add_member("providerOverview", provider_overview(&snapshot, &asked, now).ok().unwrap(), true).ok().unwrap();
        let shown = model(&snapshot, &asked, now).ok().unwrap();
        assert!(shown.g("notify").ok().unwrap().t().ok().unwrap());
        assert!(keys(&shown).is_empty(), "{:?}", keys(&shown));
        let lines = lines(&shown);
        assert!(!lines.iter().any(|line| line.starts_with("Codex ")), "{lines:?}");
        assert!(lines.windows(2).any(|found| found == ["Claude: stay; policy prefer", "  slot 1: eligible_active; rank 1"]), "{lines:?}");
    }

    #[test]
    fn nothing_observed_is_said_once() {
        let now = noon();
        let shown = model(&V::Null, &policy(""), now).ok().unwrap();
        assert_eq!(shown.g("title").ok().unwrap().s().ok().unwrap(), "HotPl8 - manual / no collector evidence");
        assert_eq!(lines(&shown).iter().filter(|line| *line == "No observation. Run hotpl8 refresh.").count(), 1);
        assert!(keys(&shown).is_empty());
        assert!(!shown.g("notify").ok().unwrap().t().ok().unwrap());
    }

    #[test]
    fn an_announcement_is_made_only_when_asked_for_and_in_working_hours() {
        let now = noon();
        let accounts = [account("a", "ok", NOON, 10), account("b", "authentication_required", NOON, 100)];
        let asked = policy(r#","notificationsEnabled":true"#);
        let shown = model(&snapshot(&accounts, &asked, now), &asked, now).ok().unwrap();
        assert!(shown.g("notify").ok().unwrap().t().ok().unwrap());
        let keys_shown = keys(&shown);
        assert_eq!(keys_shown, ["claude/stream-one/weekly", "claude/2/auth", "claude/no-eligible", "codex/stream-a/codex/weekly", "codex/b/auth", "codex/codex/no-eligible"]);
        let weekly = shown.g("alerts").ok().unwrap().arr().into_iter().find(|alert| alert.g("key").ok().unwrap().eq_s("claude/stream-one/weekly").ok().unwrap()).unwrap();
        assert_eq!(weekly.g("title").ok().unwrap().s().ok().unwrap(), "Claude weekly quota may run out");
        assert_eq!(weekly.g("text").ok().unwrap().s().ok().unwrap(), PACE);
        // Not asked for: nothing said, or `false`.
        for quiet in ["", r#","notificationsEnabled":false"#] {
            let policy = policy(quiet);
            let shown = model(&snapshot(&accounts, &policy, now), &policy, now).ok().unwrap();
            assert!(keys(&shown).is_empty() && !shown.g("notify").ok().unwrap().t().ok().unwrap(), "{quiet}");
        }
        // Asked for, on a Sunday, by someone who works on Mondays.
        let monday = policy(r#","notificationsEnabled":true,"automation":{"schedule":{"days":[1],"start":"09:00","end":"17:00","timeZone":"UTC"}}"#);
        let shown = model(&snapshot(&accounts, &monday, now), &monday, now).ok().unwrap();
        assert!(keys(&shown).is_empty() && !shown.g("notify").ok().unwrap().t().ok().unwrap());
    }

    #[test]
    fn a_sign_in_near_its_end_is_announced_once_and_a_lost_one_says_only_that() {
        let now = noon();
        let asked = policy(r#","notificationsEnabled":true"#);
        let ending = |days: f64| {
            let shown = snapshot(&[account("a", "ok", NOON, 10)], &asked, now);
            for slot in shown.g("slots").ok().unwrap().arr() {
                slot.add_member("signInEndsAt", now.plus(days * 86_400.0).ok().unwrap().o().into(), true).ok().unwrap();
            }
            model(&shown, &asked, now).ok().unwrap()
        };
        assert!(!keys(&ending(20.0)).iter().any(|key| key.ends_with("/sign-in-end")));
        let near = ending(2.0);
        let found = keys(&near);
        assert_eq!(found.iter().filter(|key| key.ends_with("/sign-in-end")).collect::<Vec<_>>(), ["claude/1/sign-in-end"]);
        // The account that has lost its sign-in already says so, and is not told twice.
        assert_eq!(found.iter().filter(|key| *key == "claude/2/auth").count(), 1);
        let said = near.g("alerts").ok().unwrap().arr().into_iter().find(|alert| alert.g("key").ok().unwrap().eq_s("claude/1/sign-in-end").ok().unwrap()).unwrap();
        assert_eq!(said.g("text").ok().unwrap().s().ok().unwrap(), "Slot 1 sign-in ends in 2d. Run: hotpl8 renew");
    }

    /// One account of each provider with a week that ends in an hour (Codex) and in five.
    #[test]
    fn a_week_about_to_go_unused_is_announced_by_the_hours_and_the_share_asked_for() {
        let now = noon();
        // What is announced of unused weeks when the policy asks so, after an edit of the
        // snapshot's first Claude account and of its first Codex account.
        let told = |asked: &str, claude: &str, codex: &str| -> Vec<String> {
            let policy = policy(&format!(r#","notificationsEnabled":true{asked}"#));
            let shown = snapshot(&[account("a", "ok", NOON, 38)], &policy, now);
            let first = shown.g("slots").ok().unwrap().first().ok().unwrap();
            first.add_member("reset7d", "2026-09-13T17:00:00Z".into(), true).ok().unwrap();
            let merge = |into: &V, text: &str| {
                for (name, value) in parse(text, "").ok().unwrap().props().ok().unwrap() {
                    into.add_member(&name, value, true).ok().unwrap();
                }
            };
            merge(&first, claude);
            let window = shown.path(&["providers", "codex", "slots"]).ok().unwrap().first().ok().unwrap().path(&["buckets", "codex", "windows", "10080"]).ok().unwrap();
            merge(&window, codex);
            alerts(&shown, &policy, now).ok().unwrap().into_iter().filter(|alert| alert.kind == "weekly-unused").map(|alert| format!("{} {}", alert.key, alert.text)).collect()
        };
        const ON: &str = r#","unusedQuotaAlert":{"enabled":true}"#;
        const CLAUDE: &str = "claude/stream-one/unused Slot 1: 46% of this week's quota is unused and is lost at the reset in 5h.";
        const CODEX: &str = "codex/stream-a/unused Slot a: 62% of this week's quota is unused and is lost at the reset in 1h.";
        assert_eq!(told(ON, "{}", "{}"), [CLAUDE, CODEX]);
        for quiet in ["", r#","unusedQuotaAlert":{"enabled":false,"hours":72,"percent":1}"#] {
            assert!(told(quiet, "{}", "{}").is_empty(), "{quiet}");
        }
        assert_eq!(told(r#","unusedQuotaAlert":{"enabled":true,"hours":4}"#, "{}", "{}"), [CODEX]);
        assert_eq!(told(r#","unusedQuotaAlert":{"enabled":true,"percent":47}"#, "{}", "{}"), [CODEX]);
        assert_eq!(told(&format!(r#"{ON},"disabled":[1]"#), "{}", "{}"), [CODEX]);
        // The share asked for is enough, and a point less is not.
        assert_eq!(told(ON, r#"{"used7d":60}"#, "{}").len(), 2);
        for claude in [r#"{"used7d":60.5}"#, r#"{"used7d":null}"#, r#"{"fresh":false}"#, r#"{"observedAt":"2026-09-13T11:00:00Z"}"#, r#"{"reset7d":null}"#, r#"{"reset7d":"2026-09-13T12:00:00Z"}"#, r#"{"reset7d":"2026-09-13T18:00:01Z"}"#] {
            assert_eq!(told(ON, claude, "{}"), [CODEX], "{claude}");
        }
        for codex in [r#"{"anchorState":"needs_confirmation"}"#, r#"{"usedPercent":61}"#, r#"{"resetsAt":1789300800}"#] {
            assert_eq!(told(ON, "{}", codex), [CLAUDE], "{codex}");
        }
        // The tray is given how long to remember it: an hour past the reset.
        let asked = policy(&format!(r#","notificationsEnabled":true{ON}"#));
        let shown = model(&snapshot(&[account("a", "ok", NOON, 38)], &asked, now), &asked, now).ok().unwrap();
        let untils: Vec<String> = shown.g("alerts").ok().unwrap().arr().iter().filter(|alert| alert.has("until").ok().unwrap()).map(|alert| alert.g("until").ok().unwrap().s().ok().unwrap()).collect();
        assert_eq!(untils, ["2026-09-13T14:00:00.0000000+00:00"]);
    }

    #[test]
    fn a_reading_that_has_aged_announces_no_pace_and_a_stalled_collector_is_announced() {
        let now = noon();
        let asked = policy(r#","notificationsEnabled":true"#);
        let aged = snapshot(&[account("a", "ok", HOUR_AGO, 10)], &asked, now);
        let first = aged.g("slots").ok().unwrap().first().ok().unwrap();
        first.add_member("observedAt", HOUR_AGO.into(), true).ok().unwrap();
        aged.add_member("collector", parse(&format!(r#"{{"startedAt":"{HOUR_AGO}"}}"#), "").ok().unwrap(), true).ok().unwrap();
        let shown = model(&aged, &asked, now).ok().unwrap();
        let keys = keys(&shown);
        assert!(!keys.iter().any(|key| key.ends_with("/weekly")), "{keys:?}");
        assert_eq!(keys.iter().filter(|key| *key == "collector").count(), 1);
        assert_eq!(shown.g("title").ok().unwrap().s().ok().unwrap(), "HotPl8 - collector stalled");
        let lines = lines(&shown);
        assert!(lines.iter().any(|line| line == "Claude one: ok / stale") && lines.iter().any(|line| line == "Codex a [a]: STALE"));
        assert!(!lines.iter().any(|line| line.contains("Weekly pace")));
    }

    #[test]
    fn a_reading_that_is_not_one_hotpl8_writes_is_refused() {
        let now = noon();
        let policy = policy("");
        let snapshot = snapshot(&[account("a", "ok", NOON, 10)], &policy, now);
        snapshot.g("slots").ok().unwrap().first().ok().unwrap().add_member("used7d", parse(r#"{"value":54}"#, "").ok().unwrap(), true).ok().unwrap();
        assert!(model(&snapshot, &policy, now).is_err());
    }
}
