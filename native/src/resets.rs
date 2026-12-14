//! Banked, one-use resets. Independent of quota windows and scheduling.
//! Codex supplies its own inventory. Claude notes are local and keyed by subscription.

use crate::capacity::fresh_timestamp;
use crate::codex_read::{self, Account};
use crate::policy::{assert_codex_policy, assert_policy};
use crate::ps::*;
use crate::registry::{provider_account_rows, provider_view};
use crate::time::Dto;
use crate::{files, json, obj, sha256};
use std::path::Path;

fn integer(value: &V) -> Option<i64> {
    match value {
        V::I32(i) => Some(*i as i64),
        V::I64(i) => Some(*i),
        _ => None,
    }
}

fn count(summary: &V) -> Option<i64> {
    integer(&summary.g("availableCount").ok()?).filter(|n| *n >= 0)
}

struct Credit {
    id: String,
    key: String,
    reference: String,
    expires: V,
}

// Keep provider IDs and free-form offer text out of status and agent output.
// One account + one credit always gives the same UUID, even after a lost reply.
fn credit(account: &Account, row: &V, now: Dto) -> Option<Credit> {
    if row.g("status").ok()?.as_str()? != "available" || row.g("resetType").ok()?.as_str()? != "codexRateLimits" {
        return None;
    }
    let raw = row.g("id").ok()?;
    let id = raw.as_str().filter(|s| !s.trim().is_empty() && s.len() <= 1024)?;
    let expires = match row.g("expiresAt").ok()? {
        V::Null => V::Null,
        value => {
            let at = Dto::from_unix_seconds(integer(&value)?).ok()?;
            if at.ticks <= now.ticks { return None; }
            at.o().into()
        }
    };
    let mut bytes = sha256::digest(format!("hotpl8/reset/{}/{id}", account.identity_key).as_bytes());
    bytes[6] = (bytes[6] & 15) | 0x80;
    bytes[8] = (bytes[8] & 63) | 0x80;
    let h = sha256::hex(&bytes, false);
    let key = format!("{}-{}-{}-{}-{}", &h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32]);
    Some(Credit { id: id.to_owned(), key, reference: h[32..48].to_owned(), expires })
}

fn credits(account: &Account, source: &V, now: Dto) -> Vec<Credit> {
    let Ok(V::Arr(rows)) = source.g("credits") else { return Vec::new() };
    rows.iter().filter_map(|row| credit(account, row, now)).collect()
}

pub fn summary(account: &Account, now: Dto) -> Option<V> {
    let source = account.quota.g("rateLimitResetCredits").ok()?;
    let available = count(&source)?;
    // The list can be absent or capped. Never infer the count from its length.
    let mut details = Vec::new();
    if available > 0 {
        for credit in credits(account, &source, now) {
            details.push(obj! {"reference" => credit.reference, "expiresAt" => credit.expires});
        }
    }
    Some(obj! {"source" => "codex", "availableCount" => available, "credits" => details})
}

pub fn selected(account: &Account, reference: &str, now: Dto) -> Option<(String, String)> {
    let source = account.quota.g("rateLimitResetCredits").ok()?;
    if count(&source)? == 0 { return None; }
    let mut matches = credits(account, &source, now).into_iter().filter(|credit| credit.reference == reference);
    let credit = matches.next()?;
    matches.next().is_none().then_some((credit.id, credit.key))
}

const KINDS: [&str; 4] = ["fable", "5h", "weekly", "full"];
const NOTES: &str = "reset-notes.json";

fn stream(slot: &V) -> Option<String> {
    let key = slot.g("streamKey").ok()?;
    let key = key.as_str()?;
    (key.len() == 64 && key.bytes().all(|b| b.is_ascii_hexdigit())).then(|| key.to_owned())
}

fn noted(notes: &V, slot: &V, now: Dto) -> Option<V> {
    let saved = notes.g(&stream(slot)?).ok()?;
    let mut details = Vec::new();
    let mut total = 0;
    for kind in KINDS {
        let row = saved.g(kind).ok()?;
        if row.is_null() { continue; }
        let mut n = count(&row).filter(|n| *n <= 999)?;
        let expiry = row.g("expiresAt").ok()?;
        if !expiry.is_null() && Dto::of(&expiry).ok()?.ticks <= now.ticks { n = 0; }
        total += n;
        details.push(obj! {"kind" => kind, "availableCount" => n, "expiresAt" => expiry, "recordedAt" => row.g("recordedAt").ok()?});
    }
    let source = if saved.g("source").ok()?.as_str() == Some("browser") { "browser" } else { "manual" };
    (!details.is_empty()).then(|| obj! {"source" => source, "availableCount" => total, "credits" => details})
}

/// Attach notes to the display copy only. A bad optional file cannot break a dashboard.
pub fn annotate(directory: &Path, snapshot: &V, now: Dto) -> R<()> {
    let notes = json::read_or_null(&directory.join(NOTES));
    if !notes.is_obj() { return Ok(()); }
    for slot in snapshot.g("slots")?.arr().into_iter().chain(snapshot.path(&["providers", "claude", "slots"])?.arr()) {
        if let Some(note) = noted(&notes, &slot, now) {
            slot.add_member("bankedResets", note, true)?;
        }
    }
    Ok(())
}

fn entry(kind: &str, asked: &V, now: Dto) -> R<V> {
    let Some(n) = integer(&asked.g("setCount")?).filter(|n| (0..=999).contains(n) && KINDS.contains(&kind)) else {
        return fail("Use -Kind fable, 5h, weekly or full and -SetCount 0 through 999.");
    };
    let expiry = asked.g("expiresAt")?.s()?;
    let expires = if expiry.is_empty() {
        V::Null
    } else {
        let Some(at) = Dto::parse(&expiry).ok().filter(|at| at.ticks > now.ticks && n > 0) else {
            return fail("Use a positive count and a future expiry including the time zone, e.g. 2027-03-01T18:00:00Z.");
        };
        at.utc().o().into()
    };
    Ok(obj! {"availableCount" => n, "expiresAt" => expires, "recordedAt" => now.utc().o()})
}

fn record(directory: &Path, slot: &V, asked: &V, now: Dto) -> R<V> {
    let Some(key) = stream(slot) else { return fail("Run hotpl8 refresh to identify this subscription first.") };
    let Ok(_lock) = files::lock(&directory.join("reset-notes.lock")) else { return fail("Could not lock reset notes.") };
    let path = directory.join(NOTES);
    let notes = json::read_file(&path)?.unwrap_or_else(|| obj! {});
    let mut saved = notes.g(&key)?;
    if saved.is_null() { saved = obj! {}; }
    let inventory = asked.g("inventory")?;
    if inventory.is_null() {
        let kind = asked.g("kind")?.s()?;
        saved.add_member(&kind, entry(&kind, asked, now)?, true)?;
        saved.remove_member("source")?;
    } else {
        // A browser observation replaces all kinds together, for exactly the
        // subscription checked by the caller. A newer manual edit wins.
        let began = asked.g("startedAt")?;
        if asked.g("expectedStream")?.as_str() != Some(&key) || !fresh_timestamp(&began, now)?
            || !asked.g("setCount")?.is_null() || !inventory.is_obj() || inventory.props()?.len() != KINDS.len() {
            return fail("Expected a current, complete reset inventory for this subscription.");
        }
        let start = Dto::of(&began)?;
        for kind in KINDS {
            let prior = saved.g(kind)?;
            if !prior.is_null() && Dto::of(&prior.g("recordedAt")?)?.ticks >= start.ticks {
                return fail("The reset balance changed during the check. Check again.");
            }
            saved.add_member(kind, entry(kind, &inventory.g(kind)?, now)?, true)?;
        }
        saved.add_member("source", "browser".into(), true)?;
    }
    notes.add_member(&key, saved, true)?;
    let Some(summary) = noted(&notes, slot, now) else { return fail("Invalid reset notes.") };
    files::write_json(&path, &notes, 6)?;
    Ok(summary)
}

fn first_expiry(summary: &V) -> Option<Dto> {
    // Expired Claude notes are projected with a zero count. Each Codex row
    // represents one credit, with no per-row count.
    summary.g("credits").ok()?.each().iter()
        .filter(|row| count(row) != Some(0))
        .filter_map(|row| Dto::of(&row.g("expiresAt").ok()?).ok())
        .min_by_key(|at| at.ticks)
}

/// The agent interface projects the balance alone. It never forwards arbitrary
/// snapshot data, offer identifiers or redemption references.
pub fn for_agent(slot: &V, claude: bool, now: Dto) -> Option<V> {
    let summary = slot.g("bankedResets").ok()?;
    let source = if !claude { "codex" } else if summary.g("source").ok()?.as_str() == Some("browser") { "browser" } else { "manual" };
    if summary.g("source").ok()?.as_str()? != source || (!claude && first_expiry(&summary).is_some_and(|at| at.ticks <= now.ticks)) {
        return None;
    }
    Some(obj! {"source" => source, "availableCount" => count(&summary)?})
}

#[derive(Default)]
pub struct Badge {
    pub text: String,
    pub soon: bool,
    pub compact: Option<String>,
}

// Show one unit, rounded down so the display never promises extra time.
fn expiry_text(seconds: i64) -> String {
    match seconds {
        ..60 => "<1m".into(),
        60..3600 => format!("{}m", seconds / 60),
        3600..86400 => format!("{}h", seconds / 3600),
        _ => format!("{}d", seconds / 86400),
    }
}

pub fn badge(slot: &V, now: Dto) -> Option<Badge> {
    let summary = slot.g("bankedResets").ok()?;
    let n = count(&summary)?;
    let origin = summary.g("source").ok()?;
    let mut text = if let Some(source @ ("manual" | "browser")) = origin.as_str() {
        let mut parts = Vec::new();
        for row in summary.g("credits").ok()?.arr() {
            let kind = row.g("kind").ok()?;
            let kind = kind.as_str().filter(|s| KINDS.contains(s))?;
            let num = count(&row)?;
            if num > 0 { parts.push(format!("{num} {kind}")); }
        }
        format!("Resets: {} ({source})", if parts.is_empty() { "0".into() } else { parts.join(", ") })
    } else {
        if slot.g("status").ok()?.as_str()? != "ok" || !fresh_timestamp(&slot.g("observedAt").ok()?, now).ok()? {
            return None;
        }
        format!("Resets: {n}")
    };
    if let Some(at) = first_expiry(&summary) {
        if at.ticks <= now.ticks {
            return Some(Badge { text: "Resets: refresh".into(), ..Badge::default() });
        }
        let seconds = at.since(now).total_seconds().floor() as i64;
        let time = expiry_text(seconds);
        text.push_str(&format!(" · exp {time}"));
        return Some(Badge { text, soon: seconds < 86400, compact: Some(format!("{n}R exp {time}")) });
    }
    Some(Badge { text, ..Badge::default() })
}

pub fn answer(directory: &Path, asked: &V, machine: &crate::rule::Machine) -> R<V> {
    let now = (machine.clock)()?;
    let policy = json::read_or_null(&directory.join("policy.json"));
    assert_policy(&policy)?;
    let snapshot = json::read_or_null(&directory.join("status.json"));
    annotate(directory, &snapshot, now)?;
    let provider = asked.g("provider")?.s()?;
    let slot = asked.g("slot")?.s()?;
    let redeem = asked.g("redeem")?.s()?;
    let set = !asked.g("setCount")?.is_null() || !asked.g("inventory")?.is_null();
    if !redeem.is_empty() && (provider != "codex" || slot.is_empty() || set || !matches!(asked.g("yes")?, V::Bool(true)) || redeem.len() != 16 || !redeem.bytes().all(|b| b.is_ascii_hexdigit())) {
        return fail("To spend one banked Codex reset, use hotpl8 resets -Slot ID -Redeem REFERENCE -Yes.");
    }
    if set && (provider != "claude" || slot.is_empty()) {
        return fail("Manual reset counts require -Provider claude -Slot NUMBER.");
    }
    let mut accounts = Vec::new();
    for row in provider_account_rows(&policy)? {
        let owner = row.g("provider")?.s()?;
        let id = row.g("slot")?.s()?;
        if (!provider.is_empty() && owner != provider) || (!slot.is_empty() && slot != id) { continue; }
        let view = provider_view(&snapshot, &policy, &owner, &[])?;
        let claude = view.g("provider")?.eq_s("claude")?;
        let observations = if claude { view.path(&["snapshot","slots"])? } else { view.path(&["snapshot","providers","codex","slots"])? };
        let found = filter(&observations.arr(), |s| Ok(s.g(if claude { "slot" } else { "id" })?.s()? == id))?;
        let item = if found.len() == 1 { found[0].clone() } else { V::Null };
        let disabled = row.g("disabled")?.t()?;
        let mut summary = item.g("bankedResets")?;
        let expired = !claude && first_expiry(&summary).is_some_and(|at| at.ticks <= now.ticks);
        let fresh = !disabled && !expired && item.g("status")?.eq_s("ok")? && fresh_timestamp(&item.g("observedAt")?, now)?;
        if !fresh && !claude { summary = V::Null; }
        if set || !redeem.is_empty() {
            if !fresh { return fail("A fresh reading of this enabled account is required. Run hotpl8 refresh."); }
            if set {
                summary = record(directory, &item, asked, now)?;
            } else {
                let part = view.path(&["policy","codex"])?;
                assert_codex_policy(&part)?;
                let homes = filter(&part.g("slots")?.arr(), |s| s.g("id")?.ceq_s(&slot))?;
                if homes.len() != 1 || !summary.g("credits")?.arr().iter().any(|c| c.g("reference").is_ok_and(|v| v.as_str() == Some(&redeem))) {
                    return fail("No matching banked reset for this slot. Refresh and check hotpl8 resets.");
                }
                let explicit = asked.g("executable")?.s()?;
                let program = (machine.codex)((!explicit.is_empty()).then_some(&explicit));
                let home = homes[0].g("home")?.s()?;
                return match codex_read::redeem(&home, &program, &redeem, now) {
                    Ok(outcome) => Ok(obj! {"provider" => "codex", "slot" => slot, "outcome" => outcome}),
                    Err("outcome_unknown") => fail("Reset outcome unknown. Check Codex Usage and refresh before doing anything else. Do not try another reset."),
                    Err(reason) => fail(format!("Reset stopped before redemption ({reason}). Refresh and check Codex Usage.")),
                };
            }
        }
        accounts.push(obj! {"provider" => owner, "slot" => id, "observedAt" => item.g("observedAt")?, "fresh" => fresh, "bankedResets" => summary});
    }
    if accounts.is_empty() && (!slot.is_empty() || !provider.is_empty()) { return fail("No matching enrolled account."); }
    Ok(obj! {"accounts" => accounts})
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::tests::{changed, noon, set, state};
    use crate::codex_read::tests::{answers, stand_in};
    use crate::rule::Machine;
    use std::fs;

    #[test]
    fn expiry_is_compact_and_never_rounds_up() {
        for (seconds, text) in [(0, "<1m"), (59, "<1m"), (60, "1m"), (3599, "59m"),
            (3600, "1h"), (86399, "23h"), (86400, "1d"), (60 * 86400, "60d")] {
            assert_eq!(expiry_text(seconds), text);
        }
    }

    #[test]
    fn next_known_credit_counts_down_until_the_balance_needs_refresh() {
        let now = noon();
        let later = now.plus_seconds(60 * 86400).ok().unwrap().o();
        let first = now.plus_seconds(120).ok().unwrap().o();
        let bank = obj! {"source" => "codex", "availableCount" => 3, "credits" => vec![
            obj! {"expiresAt" => later}, obj! {"expiresAt" => V::Null}, obj! {"expiresAt" => first}]};
        let slot = obj! {"bankedResets" => bank, "status" => "ok", "observedAt" => now.o()};
        let view = badge(&slot, now).unwrap();
        assert_eq!(view.text, "Resets: 3 · exp 2m");
        assert!(view.soon);
        assert_eq!(badge(&slot, now.plus_seconds(61).ok().unwrap()).unwrap().text, "Resets: 3 · exp <1m");
        assert_eq!(badge(&slot, now.plus_seconds(120).ok().unwrap()).unwrap().text, "Resets: refresh");
        assert!(badge(&slot, now.plus_seconds(3600).ok().unwrap()).is_none());
    }

    const LIMITS: &str = r#"reply {"rateLimits":{},"rateLimitResetCredits":{"availableCount":3,"credits":[
        {"id":"private-id","status":"available","resetType":"codexRateLimits","expiresAt":1900000000,"title":"private-title"},
        {"id":"old","status":"available","resetType":"codexRateLimits","expiresAt":1},
        {"id":"used","status":"redeemed","resetType":"codexRateLimits"},
        {"id":"pending","status":"redeeming","resetType":"codexRateLimits"},
        {"id":"unsupported","status":"available","resetType":"unknown"}]}}"#;

    fn run(directory: &Path, request: &V) -> R<V> {
        answer(directory, request, &Machine { cswap: &|_| panic!(), codex: &|_| Ok(stand_in()), clock: &|| Ok(noon()) })
    }

    #[test]
    fn one_named_reset_is_confirmed_rechecked_and_sent_once_even_if_the_reply_is_lost() {
        let dir = state("one-reset");
        let home = dir.join("home-work");
        fs::create_dir(&home).unwrap();
        let home_text = home.to_str().unwrap();
        let setup = |outcome: &str, limits: &str| {
            let script = answers(&[("account/rateLimits/read", &limits.replace('\n', ""))]);
            fs::write(home.join("stand-in.txt"), format!("{script}account/rateLimitResetCredit/consume {outcome}\n")).unwrap();
        };
        let identity = |id: &str| fs::write(home.join("auth.json"), format!(r#"{{"tokens":{{"account_id":"{id}"}}}}"#)).unwrap();
        identity("fixture-a");
        setup("exit 1", LIMITS);
        let read = codex_read::read_home(home_text, &Ok(stand_in()), 10_000).outcome.unwrap();
        let summary = summary(&read, noon()).unwrap();
        let text = json::compact(&summary, 6).ok().unwrap();
        assert!(!text.contains("private"));
        assert_eq!(count(&summary), Some(3));
        let details = summary.g("credits").ok().unwrap().arr();
        assert_eq!(details.len(), 1);
        let reference = details[0].g("reference").ok().unwrap().s().ok().unwrap();
        changed(&dir, "status.json", |snapshot| {
            let row = &snapshot.path(&["providers","codex","slots"]).ok().unwrap().arr()[0];
            set(row, "bankedResets", summary);
        });
        let heard = || fs::read_to_string(home.join("heard.txt")).unwrap();
        let request = obj! {"provider" => "codex", "slot" => "work", "redeem" => reference.as_str()};
        assert!(run(&dir, &request).is_err());
        assert!(!heard().contains("consume"));
        set(&request, "yes", true.into());
        identity("another");
        assert!(run(&dir, &request).is_err());
        assert!(!heard().contains("consume"));
        identity("fixture-a");
        setup("exit 1", &LIMITS.replace("1900000000", "1"));
        assert!(run(&dir, &request).is_err());
        assert!(!heard().contains("consume"));
        let mut sent = None;
        for outcome in ["reset", "alreadyRedeemed", "noCredit", "nothingToReset", "unknown", "exit"] {
            let response = if outcome == "exit" { "exit 1".into() } else { format!(r#"reply {{"outcome":"{outcome}"}}"#) };
            setup(&response, LIMITS);
            let result = run(&dir, &request);
            match result {
                Ok(value) => assert_eq!(value.g("outcome").ok().unwrap().as_str(), Some(outcome)),
                Err(error) => assert!(matches!(outcome, "exit" | "unknown") && error.message().contains("unknown"), "{}", error.message()),
            }
            let log = heard();
            assert_eq!(log.matches("consume").count(), 1);
            let line = log.lines().last().unwrap();
            assert!(line.contains(r#""creditId":"private-id","idempotencyKey":""#));
            assert_eq!(sent.get_or_insert_with(|| line.to_owned()), line);
        }
    }

    #[test]
    fn an_import_requires_a_complete_account_match_and_preserves_newer_edits() {
        let dir = state("reset-import");
        let key = "a".repeat(64);
        changed(&dir, "status.json", |snapshot| set(&snapshot.g("slots").ok().unwrap().arr()[0], "streamKey", key.as_str().into()));
        let inventory = obj! {};
        for kind in KINDS {
            set(&inventory, kind, obj! {"setCount" => if kind == "fable" { 3 } else { 0 }});
        }
        let request = obj! {"provider" => "claude", "slot" => "1", "inventory" => &inventory, "startedAt" => noon().plus_seconds(-10).ok().unwrap().o()};
        set(&request, "expectedStream", "b".repeat(64).into());
        assert!(run(&dir, &request).is_err());
        set(&request, "expectedStream", key.into());
        set(&inventory, "full", obj! {"setCount" => -1});
        assert!(run(&dir, &request).is_err());
        assert!(!dir.join(NOTES).exists());
        set(&inventory, "full", obj! {"setCount" => 0});
        let result = run(&dir, &request).ok().unwrap().g("accounts").ok().unwrap().arr();
        assert_eq!(badge(&result[0], noon()).unwrap().text, "Resets: 3 fable (browser)");
        let before = fs::read(dir.join(NOTES)).unwrap();
        set(&inventory, "fable", obj! {"setCount" => 0});
        assert!(run(&dir, &request).is_err());
        assert_eq!(before, fs::read(dir.join(NOTES)).unwrap());
    }

    #[test]
    fn notes_expire_follow_the_subscription_and_never_touch_the_snapshot() {
        let dir = state("reset-notes");
        let key = "a".repeat(64);
        changed(&dir, "status.json", |snapshot| set(&snapshot.g("slots").ok().unwrap().arr()[0], "streamKey", key.as_str().into()));
        let before = fs::read(dir.join("status.json")).unwrap();
        let request = obj! {"provider" => "claude", "slot" => "1", "kind" => "fable", "setCount" => 2, "expiresAt" => noon().plus_seconds(60).ok().unwrap().o()};
        for _ in 0..2 { assert!(run(&dir, &request).is_ok()); }
        set(&request, "kind", "weekly".into());
        set(&request, "setCount", 1.into());
        set(&request, "expiresAt", V::Null);
        assert!(run(&dir, &request).is_ok());
        let notes = json::read_or_null(&dir.join(NOTES));
        let item = obj! {"streamKey" => key};
        assert_eq!(count(&noted(&notes, &item, noon()).unwrap()), Some(3));
        assert_eq!(count(&noted(&notes, &item, noon().plus_seconds(60).ok().unwrap()).unwrap()), Some(1));
        let slot = obj! {"bankedResets" => noted(&notes, &item, noon()).unwrap()};
        assert_eq!(badge(&slot, noon()).unwrap().text, "Resets: 2 fable, 1 weekly (manual) · exp 1m");
        let later = noon().plus_seconds(60).ok().unwrap();
        let slot = obj! {"bankedResets" => noted(&notes, &item, later).unwrap()};
        assert_eq!(badge(&slot, later).unwrap().text, "Resets: 1 weekly (manual)");
        assert!(noted(&notes, &obj! {"streamKey" => "b".repeat(64)}, noon()).is_none());
        set(&request, "setCount", (-1).into());
        assert!(run(&dir, &request).is_err());
        assert_eq!(before, fs::read(dir.join("status.json")).unwrap());
    }
}
