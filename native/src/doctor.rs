//! The doctor's facts: what one state directory and this machine hold. Reading them runs no
//! provider and writes nothing. `runtime` and whether Claude's continue hook is present are
//! PowerShell's to add, and src/diagnostics.ps1 prints the report. `capabilities` is the
//! same kind of report, of what this copy can do with what it finds.

use std::path::Path;
use std::time::UNIX_EPOCH;

use crate::agent::instant;
use crate::capacity::{detected_plan, fresh_timestamp};
use crate::contract::setting;
use crate::critical::critical_setting;
use crate::files;
use crate::insights::{health, read_snapshot};
use crate::json;
use crate::obj;
use crate::overview::park_candidates;
use crate::policy::{actions, assert_codex_policy, assert_policy};
use crate::ps::*;
use crate::registry::{configured_providers, copy, provider_account_rows, provider_accounts, provider_driver, provider_view};
use crate::time::{Dto, TICKS_PER_SECOND};
use crate::version::version;

/// What this machine has installed, found by whoever asks.
#[derive(Clone, Copy)]
pub struct Found {
    pub cswap: bool,
    pub codex: bool,
}

/// A marker's name is the session it was written for: '^[A-Za-z0-9-]+$', whose end also
/// stands before one last line feed.
fn marker_name(name: &str) -> bool {
    let name = name.strip_suffix('\n').unwrap_or(name);
    !name.is_empty() && name.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
}

/// A file a listing shows without being asked for the hidden ones.
fn shown(entry: &std::fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        entry.is_file() && entry.file_attributes() & 2 == 0
    }
    #[cfg(not(windows))]
    {
        entry.is_file()
    }
}

/// When automatic continue last fired: the newest marker of the `continue` directory.
fn last_continue(directory: &Path) -> R<V> {
    let markers = directory.join("continue");
    let mut newest = None;
    let mut look = |name: &std::ffi::OsStr, entry: std::io::Result<std::fs::Metadata>| {
        let Ok(entry) = entry else { return };
        if name.to_str().is_some_and(marker_name) && shown(&entry) {
            if let Ok(written) = entry.modified() {
                newest = newest.max(Some(written));
            }
        }
    };
    if markers.is_dir() {
        let Ok(entries) = std::fs::read_dir(&markers) else { return throw() };
        for entry in entries.flatten() {
            look(&entry.file_name(), entry.metadata());
        }
    } else if markers.is_file() {
        look(std::ffi::OsStr::new("continue"), markers.metadata());
    }
    let Some(written) = newest else { return Ok(V::Null) };
    let Ok(since) = written.duration_since(UNIX_EPOCH) else { return throw() };
    let Ok(whole) = i64::try_from(since.as_secs()) else { return throw() };
    let second = Dto::from_unix_seconds(whole)?;
    debug_assert!(TICKS_PER_SECOND == 10_000_000);
    Ok(Dto { ticks: second.ticks + i64::from(since.subsec_nanos() / 100), offset_minutes: 0 }.o().into())
}

/// Get-Hotpl8Doctor, but for `runtime` and `continue.hookPresent`.
pub fn facts(root: &Path, directory: &Path, found: Found, now: Dto) -> R<V> {
    let policy = json::read_or_null(&directory.join("policy.json"));
    let checked = || -> R<()> {
        assert_policy(&policy)?;
        if policy.path(&["codex", "slots"])?.t()? {
            assert_codex_policy(&policy.g("codex")?)?;
        }
        Ok(())
    };
    let valid = checked().is_ok();
    let status = json::read_or_null(&directory.join("status.json"));
    let age = match instant(&status.g("generatedAt").unwrap_or(V::Null)) {
        Ok(Some(at)) => Some(now.utc().since(at.utc()).total_seconds().round_ties_even()),
        _ => None,
    };
    // Do not create a lock or any other file during a doctor read.
    let lock = directory.join("tick.lock");
    let busy = lock.exists() && files::held(&lock);
    // Count only: labels are private and this report is the redacted export.
    let parked = if valid { park_candidates(&status, &policy, now).map_or(0, |candidates| candidates.len()) } else { 0 };
    let registered = obj! {};
    if valid {
        let accounts = provider_accounts(&policy)?;
        for registration in configured_providers(&policy, true)? {
            let id = registration.g("id")?.s()?;
            let driver = provider_driver(&registration.g("driver")?)?;
            let facts = obj! {
                "driver" => registration.g("driver")?,
                "configured" => accounts.iter().any(|account| account.provider == id),
                "installed" => if driver.g("slotKind")?.eq_s("numeric")? { found.cswap } else { found.codex },
            };
            registered.add_member(&id, facts, true)?;
        }
    }
    // Read only: whether automatic continue is on, and when it last fired.
    let continued = || -> R<V> { Ok(obj! {"enabled" => actions(&policy, false)?.continuing, "lastAt" => last_continue(directory)?}) };
    let continued = if valid { continued().unwrap_or(V::Null) } else { V::Null };
    Ok(obj! {
        "providers" => &registered,
        "version" => version(root)?,
        "policyPresent" => directory.join("policy.json").exists(),
        "policyValid" => valid,
        "mode" => if policy.g("mode")?.t()? { policy.g("mode")? } else { "legacy".into() },
        "claudeConfigured" => registered.path(&["claude", "configured"])?.t()?,
        "codexConfigured" => registered.path(&["codex", "configured"])?.t()?,
        "cswapFound" => found.cswap,
        "codexFound" => found.codex,
        "snapshotAgeSeconds" => age.map_or(V::Null, V::Dbl),
        "snapshotFresh" => age.is_some_and(|age| (-5.0..=900.0).contains(&age)),
        "collectorBusy" => busy,
        "parkCandidates" => i32::try_from(parked).unwrap_or(i32::MAX),
        "continue" => continued,
    })
}

/// A percentage as a person wrote it: whole ones without a decimal point.
fn percent(value: f64) -> V {
    if value.fract() == 0.0 {
        V::I32(value as i32)
    } else {
        V::Dbl(value)
    }
}

/// What each Codex provider keeps back of a work account's allowance, and the change that
/// would let it be used: the emergency settings, entered at the largest work margin and
/// drained to zero. Reserve accounts keep their own margins either way. `state` is `offer`,
/// `using` (nothing to change), `custom` (emergency settings a person chose, which are not
/// written over), `impossible` (no threshold can be both entered and left) or `none` (no
/// work account, or no margin to use).
pub fn allowance(policy: &V) -> R<Vec<V>> {
    assert_policy(policy)?;
    let accounts = provider_account_rows(policy)?;
    let mut out = Vec::new();
    for registration in configured_providers(policy, false)? {
        if !provider_driver(&registration.g("driver")?)?.g("provider")?.eq_s("codex")? {
            continue;
        }
        let id = registration.g("id")?.s()?;
        let part = registration.g("policy")?;
        let (mut work_accounts, mut reserve_accounts) = (0, 0);
        for account in &accounts {
            if account.g("provider")?.s()? != id || account.g("disabled")?.t()? {
                continue;
            }
            if account.g("reserve")?.t()? {
                reserve_accounts += 1;
            } else {
                work_accounts += 1;
            }
        }
        let short = setting(&part, "margin5h", V::I32(25))?.dbl()?;
        let weekly = setting(&part, "margin7d", V::I32(20))?.dbl()?;
        let inherited = part.g("margin7dWork")?.is_null();
        let work = if inherited { weekly } else { part.g("margin7dWork")?.dbl()? };
        let cutoff = short.max(work);

        let critical = part.g("critical")?;
        let enabled = part.path(&["critical", "enabled"])?.is_true()?;
        let drain = part.path(&["critical", "drainToZero"])?.t()?;
        let enter = critical_setting(&part, "enterPercent", 20.0)?;
        let exit = critical_setting(&part, "exitPercent", 25.0)?;
        let floor = critical_setting(&part, "floorPercent", 1.0)?;

        // The floor a threshold must still be at or above, and the exit strictly past it.
        let proposed_enter = cutoff.max(1.0);
        let proposed_exit = (proposed_enter + 5.0).min(100.0);
        // Every new install carries the shipped block, switched off (policy.example.json).
        // Its numbers, like the ones about to be proposed, are nobody's choice.
        let chosen = |name: &str, shipped: f64, proposed: f64| -> R<bool> {
            let value = critical.g(name)?;
            if value.is_null() {
                return Ok(false);
            }
            let value = value.dbl()?;
            Ok(value != shipped && value != proposed)
        };
        let state = if work_accounts == 0 || cutoff <= 0.0 {
            "none"
        } else if enabled && (drain || floor == 0.0) && enter >= cutoff {
            "using"
        } else if critical.t()?
            && (enabled
                || chosen("enterPercent", 20.0, proposed_enter)?
                || chosen("exitPercent", 25.0, proposed_exit)?
                || chosen("floorPercent", 1.0, 1.0)?)
        {
            "custom"
        } else if proposed_exit <= proposed_enter {
            "impossible"
        } else {
            "offer"
        };
        let proposed = if state == "offer" {
            let next = if critical.t()? { copy(&critical)? } else { obj! {} };
            next.add_member("enabled", true.into(), true)?;
            next.add_member("enterPercent", percent(proposed_enter), true)?;
            next.add_member("exitPercent", percent(proposed_exit), true)?;
            next.add_member("drainToZero", true.into(), true)?;
            next
        } else {
            V::Null
        };
        out.push(obj! {
            "provider" => id.as_str(),
            "name" => registration.g("name")?,
            "state" => state,
            "workAccounts" => work_accounts,
            "reserveAccounts" => reserve_accounts,
            "short" => percent(short),
            "work" => percent(work),
            "reserve" => percent(weekly),
            "workInherited" => inherited,
            "emergency" => obj! {
                "enabled" => enabled,
                "enter" => percent(enter),
                "exit" => percent(exit),
                "floor" => percent(if drain { 0.0 } else { floor }),
            },
            "gap" => enabled && work_accounts > 0 && enter < cutoff,
            "proposed" => proposed,
        });
    }
    Ok(out)
}

fn count(items: usize) -> i32 {
    i32::try_from(items).unwrap_or(i32::MAX)
}

/// Get-Hotpl8Capabilities, but for `runtime`: what this copy can do with what is configured
/// and installed here.
pub fn capabilities(root: &Path, directory: &Path, found: Found, now: Dto) -> R<V> {
    let doctor = facts(root, directory, found, now)?;
    let stored = json::read_or_null(&directory.join("policy.json"));
    let status = read_snapshot(directory, &stored, false, now)?;
    let policy = if stored.t()? { stored } else { obj! {} };
    let providers = obj! {};
    for registration in configured_providers(&policy, true)? {
        let id = registration.g("id")?.s()?;
        let view = provider_view(&status, &policy, &id, &[])?;
        let part = if view.g("provider")?.eq_s("claude")? { view.g("snapshot")? } else { view.path(&["snapshot", "providers", "codex"])? };
        let slots = part.g("slots")?.each();
        let numeric = view.path(&["driver", "slotKind"])?.eq_s("numeric")?;
        let able = registration.path(&["definition", "capabilities"])?;
        let fresh = filter(&slots, |slot| Ok(slot.g("status")?.eq_s("ok")? && fresh_timestamp(&slot.g("observedAt")?, now)?))?.len();
        let facts = obj! {
            "installed" => if numeric { found.cswap } else { found.codex },
            "configured" => provider_accounts(&policy)?.iter().any(|account| account.provider == id),
            "freshAccounts" => count(fresh),
            "observe" => if numeric { "supported adapter" } else { "native app-server" },
            "selection" => if numeric { "experimental" } else { "next-launch" },
            "warming" => if able.g("warming")?.t()? { "experimental" } else { "unsupported" },
            "authentication" => "native; verify with refresh",
            "driver" => registration.g("driver")?,
            "capabilities" => &able,
            "contexts" => obj! {
                "native" => if able.g("nativeLaunch")?.t()? { "next-launch" } else { "global-native-activation" },
                "t3" => if able.g("t3Rollover")?.t()? { "managed bridge: qualified request boundary" } else { "native client adoption" },
            },
        };
        if numeric {
            facts.add_member("planDetection", "automatic profile discovery".into(), true)?;
            facts.add_member("detectedPlans", count(filter(&slots, |slot| detected_plan(&slot.g("plan")?, now))?.len()).into(), true)?;
        }
        providers.add_member(&id, facts, true)?;
    }
    Ok(obj! {
        "schemaVersion" => 1,
        "platform" => if cfg!(windows) { "windows-preview" } else { "source-only-unqualified" },
        "policyValid" => doctor.g("policyValid")?,
        "collector" => health(&json::read_or_null(&directory.join("collector.json")), now, "")?,
        "providers" => &providers,
        "capacity" => "configured relative-window estimates",
        "critical" => "opt-in; action-scope selection",
        "motion" => "cat and nyan; reduced-motion supported",
        "tray" => cfg!(windows),
        "macHandoff" => "docs/plans/macos-handoff.md",
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::tests::{changed, noon, set, state};
    use crate::display::packaged_data;
    use crate::files::tests::scratch;
    use std::fs;
    use std::path::PathBuf;
    use std::time::{Duration, SystemTime};

    fn root() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("..")
    }
    const BOTH: Found = Found { cswap: true, codex: true };
    const NEITHER: Found = Found { cswap: false, codex: false };

    fn text(facts: &V) -> String {
        json::compact(facts, 12).unwrap()
    }
    fn member(facts: &V, path: &[&str]) -> String {
        json::compact(&obj! {"is" => facts.path(path).unwrap()}, 12).unwrap()
    }

    #[test]
    fn a_directory_with_nothing_in_it_is_reported_as_that() {
        packaged_data(&root());
        let directory = scratch("doctor-empty");
        let facts = facts(&root(), &directory, NEITHER, noon()).unwrap();
        let version = fs::read_to_string(root().join("VERSION")).unwrap();
        assert_eq!(
            text(&facts),
            format!(
                "{{\"providers\":{{}},\"version\":\"{}\",\"policyPresent\":false,\"policyValid\":false,\"mode\":\"legacy\",\"claudeConfigured\":false,\"codexConfigured\":false,\"cswapFound\":false,\"codexFound\":false,\"snapshotAgeSeconds\":null,\"snapshotFresh\":false,\"collectorBusy\":false,\"parkCandidates\":0,\"continue\":null}}",
                version.trim()
            )
        );
        assert!(fs::read_dir(&directory).unwrap().next().is_none(), "the doctor wrote something");
    }

    #[test]
    fn a_valid_policy_names_its_providers_and_what_is_installed_for_them() {
        let directory = state("doctor-valid");
        let both = facts(&root(), &directory, BOTH, noon()).unwrap();
        assert_eq!(member(&both, &["policyPresent"]), r#"{"is":true}"#);
        assert_eq!(member(&both, &["policyValid"]), r#"{"is":true}"#);
        assert_eq!(member(&both, &["mode"]), r#"{"is":"monitor"}"#);
        assert_eq!(
            member(&both, &["providers"]),
            r#"{"is":{"claude":{"driver":"claude-cswap","configured":true,"installed":true},"codex":{"driver":"codex-app-server","configured":true,"installed":true}}}"#
        );
        assert_eq!(member(&both, &["claudeConfigured"]), r#"{"is":true}"#);
        assert_eq!(member(&both, &["codexConfigured"]), r#"{"is":true}"#);
        // Each provider is installed when its own program is found, and not the other's.
        let claude = facts(&root(), &directory, Found { cswap: true, codex: false }, noon()).unwrap();
        assert_eq!(member(&claude, &["providers", "claude", "installed"]), r#"{"is":true}"#);
        assert_eq!(member(&claude, &["providers", "codex", "installed"]), r#"{"is":false}"#);
        assert_eq!(member(&claude, &["cswapFound"]), r#"{"is":true}"#);
        assert_eq!(member(&claude, &["codexFound"]), r#"{"is":false}"#);
        let codex = facts(&root(), &directory, Found { cswap: false, codex: true }, noon()).unwrap();
        assert_eq!(member(&codex, &["providers", "claude", "installed"]), r#"{"is":false}"#);
        assert_eq!(member(&codex, &["providers", "codex", "installed"]), r#"{"is":true}"#);
    }

    #[test]
    fn the_snapshot_is_as_old_as_the_clock_says_and_fresh_for_fifteen_minutes() {
        let directory = state("doctor-age");
        let at = |seconds: f64| facts(&root(), &directory, BOTH, noon().plus(seconds).unwrap()).unwrap();
        // The fixture's snapshot was written 42 seconds before noon.
        let now = at(0.0);
        assert!(matches!(now.g("snapshotAgeSeconds").unwrap(), V::Dbl(age) if age == 42.0));
        assert_eq!(member(&now, &["snapshotFresh"]), r#"{"is":true}"#);
        assert_eq!(member(&at(858.0), &["snapshotFresh"]), r#"{"is":true}"#);
        assert_eq!(member(&at(859.0), &["snapshotFresh"]), r#"{"is":false}"#);
        // A clock a little behind the file's is a clock, and one far behind is not trusted.
        assert_eq!(member(&at(-47.0), &["snapshotFresh"]), r#"{"is":true}"#);
        assert_eq!(member(&at(-48.0), &["snapshotFresh"]), r#"{"is":false}"#);
        // Half a second is rounded to the even second.
        assert!(matches!(at(0.5).g("snapshotAgeSeconds").unwrap(), V::Dbl(age) if age == 42.0));
        assert!(matches!(at(1.5).g("snapshotAgeSeconds").unwrap(), V::Dbl(age) if age == 44.0));
        fs::write(directory.join("status.json"), r#"{"generatedAt":"yesterday"}"#).unwrap();
        assert_eq!(member(&at(0.0), &["snapshotAgeSeconds"]), r#"{"is":null}"#);
        assert_eq!(member(&at(0.0), &["snapshotFresh"]), r#"{"is":false}"#);
    }

    #[test]
    fn a_policy_that_is_not_valid_is_named_and_nothing_is_read_from_it() {
        let directory = state("doctor-invalid");
        fs::write(directory.join("policy.json"), r#"{"mode":"automate","prefer":"one"}"#).unwrap();
        let facts = facts(&root(), &directory, BOTH, noon()).unwrap();
        assert_eq!(member(&facts, &["policyPresent"]), r#"{"is":true}"#);
        assert_eq!(member(&facts, &["policyValid"]), r#"{"is":false}"#);
        assert_eq!(member(&facts, &["mode"]), r#"{"is":"automate"}"#);
        assert_eq!(member(&facts, &["providers"]), r#"{"is":{}}"#);
        assert_eq!(member(&facts, &["continue"]), r#"{"is":null}"#);
        assert_eq!(member(&facts, &["parkCandidates"]), r#"{"is":0}"#);
    }

    #[test]
    fn accounts_that_could_be_parked_are_counted_and_not_named() {
        let directory = state("doctor-park");
        let count = |seconds: f64| member(&facts(&root(), &directory, BOTH, noon().plus(seconds).unwrap()).unwrap(), &["parkCandidates"]);
        assert_eq!(count(0.0), r#"{"is":0}"#);
        // An account read just now whose plan is no longer a paid one.
        changed(&directory, "status.json", |status| {
            for slot in status.path(&["providers", "codex", "slots"]).unwrap().arr() {
                set(&slot, "planType", "free".into());
            }
        });
        assert_eq!(count(0.0), r#"{"is":2}"#);
        // A snapshot that is no longer fresh is evidence of nothing.
        assert_eq!(count(3600.0), r#"{"is":0}"#);
    }

    /// One Codex part with these members beside two accounts, the second a reserve.
    fn margins(members: &str) -> V {
        let policy = format!(
            r#"{{"schemaVersion":2,"mode":"automate","codex":{{"slots":[{{"id":"a","home":"home A"}},{{"id":"b","home":"home B"}}],"prefer":["a","b"],"reserve":["b"],"margin5h":25,"margin7d":20,"margin7dWork":5{members}}}}}"#
        );
        json::parse_asked(policy.as_bytes()).unwrap()
    }
    fn said(policy: &V, name: &str) -> String {
        packaged_data(&root());
        let rows = allowance(policy).unwrap();
        assert_eq!(rows.len(), 1);
        json::compact(&obj! {"is" => rows[0].g(name).unwrap()}, 12).unwrap()
    }

    #[test]
    fn ordinary_margins_are_offered_an_emergency_threshold_that_covers_them() {
        let policy = margins("");
        assert_eq!(said(&policy, "state"), r#"{"is":"offer"}"#);
        assert_eq!(said(&policy, "proposed"), r#"{"is":{"enabled":true,"enterPercent":25,"exitPercent":30,"drainToZero":true}}"#);
        assert_eq!((said(&policy, "workAccounts"), said(&policy, "reserveAccounts")), (r#"{"is":1}"#.into(), r#"{"is":1}"#.into()));
        assert_eq!((said(&policy, "work"), said(&policy, "reserve")), (r#"{"is":5}"#.into(), r#"{"is":20}"#.into()));
        // What a person set beside them is kept, and settings that say what is proposed are not a choice against it.
        let kept = margins(r#","critical":{"enabled":false,"enterPercent":25,"exitPercent":30,"dwellSeconds":600,"advantagePercent":0}"#);
        assert_eq!(
            said(&kept, "proposed"),
            r#"{"is":{"dwellSeconds":600,"advantagePercent":0,"enabled":true,"enterPercent":25,"exitPercent":30,"drainToZero":true}}"#
        );
    }

    /// What install.ps1 and first-time setup write, once an account is in it: the case the
    /// offer exists for.
    #[test]
    fn a_new_install_is_offered_its_remaining_allowance() {
        let shipped = std::fs::read(root().join("policy.example.json")).unwrap();
        let policy = json::parse_asked(shipped.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&shipped)).unwrap();
        let enrolled = json::parse_asked(br#"{"slots":[{"id":"a","home":"home A"}]}"#).unwrap();
        policy.g("codex").unwrap().add_member("slots", enrolled.g("slots").unwrap(), true).unwrap();
        assert_eq!(said(&policy, "state"), r#"{"is":"offer"}"#);
        assert_eq!(
            said(&policy, "proposed"),
            r#"{"is":{"floorPercent":1,"pollSeconds":60,"dwellSeconds":900,"advantagePercent":10,"enabled":true,"enterPercent":25,"exitPercent":30,"drainToZero":true}}"#
        );
    }

    #[test]
    fn emergency_settings_a_person_chose_are_not_written_over() {
        for critical in [r#"{"enabled":true}"#, r#"{"enabled":true,"enterPercent":25,"exitPercent":30}"#, r#"{"enterPercent":40,"exitPercent":45}"#, r#"{"floorPercent":3}"#] {
            let policy = margins(&format!(r#","critical":{critical}"#));
            assert_eq!(said(&policy, "state"), r#"{"is":"custom"}"#, "{critical}");
            assert_eq!(said(&policy, "proposed"), r#"{"is":null}"#, "{critical}");
        }
        let gap = margins(r#","critical":{"enabled":true,"enterPercent":10,"exitPercent":15}"#);
        assert_eq!(said(&gap, "gap"), r#"{"is":true}"#);
    }

    #[test]
    fn nothing_is_offered_where_nothing_would_change() {
        let using = margins(r#","critical":{"enabled":true,"enterPercent":25,"exitPercent":30,"drainToZero":true}"#);
        assert_eq!(said(&using, "state"), r#"{"is":"using"}"#);
        let nothing = json::parse_asked(br#"{"schemaVersion":2,"mode":"automate","codex":{"slots":[{"id":"a","home":"h"}],"prefer":["a"],"reserve":["a"]}}"#).unwrap();
        assert_eq!(said(&nothing, "state"), r#"{"is":"none"}"#);
        let spent = json::parse_asked(br#"{"schemaVersion":2,"mode":"automate","codex":{"slots":[{"id":"a","home":"h"}],"prefer":["a"],"margin5h":0,"margin7d":20,"margin7dWork":0}}"#).unwrap();
        assert_eq!(said(&spent, "state"), r#"{"is":"none"}"#);
        let whole = json::parse_asked(br#"{"schemaVersion":2,"mode":"automate","codex":{"slots":[{"id":"a","home":"h"}],"prefer":["a"],"margin5h":100}}"#).unwrap();
        assert_eq!(said(&whole, "state"), r#"{"is":"impossible"}"#);
        // A work account that falls back to the weekly margin is named as doing so.
        assert_eq!(said(&whole, "workInherited"), r#"{"is":true}"#);
        let claude = json::parse_asked(br#"{"schemaVersion":2,"mode":"automate","prefer":[1]}"#).unwrap();
        assert!(allowance(&claude).unwrap().is_empty());
    }

    #[test]
    fn a_held_lock_is_a_busy_collector_and_looking_makes_no_lock() {
        let directory = state("doctor-lock");
        let busy = |directory: &Path| member(&facts(&root(), directory, BOTH, noon()).unwrap(), &["collectorBusy"]);
        assert_eq!(busy(&directory), r#"{"is":false}"#);
        assert!(!directory.join("tick.lock").exists(), "the doctor made a lock");
        let held = files::lock(&directory.join("tick.lock")).ok().unwrap();
        assert_eq!(busy(&directory), r#"{"is":true}"#);
        drop(held);
        assert_eq!(busy(&directory), r#"{"is":false}"#);
    }

    #[test]
    fn continue_reports_whether_it_is_on_and_its_newest_marker() {
        let directory = state("doctor-continue");
        let report = |directory: &Path| member(&facts(&root(), directory, BOTH, noon()).unwrap(), &["continue"]);
        // The fixture policy only watches.
        assert_eq!(report(&directory), r#"{"is":{"enabled":false,"lastAt":null}}"#);
        changed(&directory, "policy.json", |policy| set(policy, "mode", "automate".into()));
        assert_eq!(report(&directory), r#"{"is":{"enabled":true,"lastAt":null}}"#);
        let markers = directory.join("continue");
        fs::create_dir(&markers).unwrap();
        let written = |name: &str, seconds: u64, nanos: u32| {
            let file = fs::File::create(markers.join(name)).unwrap();
            file.set_modified(SystemTime::UNIX_EPOCH + Duration::new(seconds, nanos)).unwrap();
        };
        // 2026-09-12T11:00:00Z is 1789210800.
        written("session-A1", 1_789_210_800, 123_456_700);
        written("session-B2", 1_789_210_700, 0);
        assert_eq!(report(&directory), r#"{"is":{"enabled":true,"lastAt":"2026-09-12T11:00:00.1234567+00:00"}}"#);
        // A newer file that is not a marker changes nothing: a name of other letters, a directory.
        written("session.tmp", 1_789_210_900, 0);
        written("under_score", 1_789_210_900, 0);
        fs::create_dir(markers.join("later")).unwrap();
        assert_eq!(report(&directory), r#"{"is":{"enabled":true,"lastAt":"2026-09-12T11:00:00.1234567+00:00"}}"#);
        written("session-C3", 1_789_210_900, 0);
        assert_eq!(report(&directory), r#"{"is":{"enabled":true,"lastAt":"2026-09-12T11:01:40.0000000+00:00"}}"#);
    }

    #[cfg(windows)]
    #[test]
    fn a_hidden_marker_is_not_one_a_listing_shows() {
        use std::os::windows::fs::OpenOptionsExt;
        let directory = state("doctor-hidden");
        changed(&directory, "policy.json", |policy| set(policy, "mode", "automate".into()));
        let markers = directory.join("continue");
        fs::create_dir(&markers).unwrap();
        fs::OpenOptions::new().write(true).create(true).truncate(true).attributes(2).open(markers.join("session-A1")).unwrap();
        assert_eq!(member(&facts(&root(), &directory, BOTH, noon()).unwrap(), &["continue"]), r#"{"is":{"enabled":true,"lastAt":null}}"#);
    }

    #[test]
    fn the_version_is_the_one_of_the_release_asked_about() {
        packaged_data(&root());
        let release = scratch("doctor-release");
        fs::write(release.join("VERSION"), "9.8.7\n").unwrap();
        let directory = scratch("doctor-release-state");
        assert_eq!(member(&facts(&release, &directory, NEITHER, noon()).unwrap(), &["version"]), r#"{"is":"9.8.7"}"#);
    }

    #[test]
    fn marker_names_are_letters_digits_and_hyphens() {
        for name in ["a", "A-1", "0123456789-abc-XYZ", "session\n"] {
            assert!(marker_name(name), "{name:?}");
        }
        for name in ["", "\n", "a.b", "a_b", "a b", "é", "a\n\n", "\na"] {
            assert!(!marker_name(name), "{name:?}");
        }
    }

    /// What the report says of each shipped provider, but for what is found of it here.
    fn provider(claude: bool, found: &str) -> String {
        if claude {
            format!(
                r#"{{{found},"observe":"supported adapter","selection":"experimental","warming":"experimental","authentication":"native; verify with refresh","driver":"claude-cswap","capabilities":{{"observation":true,"enrollment":true,"selection":true,"nativeLaunch":false,"warming":true,"recoveryProbe":true,"t3Rollover":false}},"contexts":{{"native":"global-native-activation","t3":"native client adoption"}},"planDetection":"automatic profile discovery","detectedPlans":0}}"#
            )
        } else {
            format!(
                r#"{{{found},"observe":"native app-server","selection":"next-launch","warming":"unsupported","authentication":"native; verify with refresh","driver":"codex-app-server","capabilities":{{"observation":true,"enrollment":true,"selection":true,"nativeLaunch":true,"warming":false,"recoveryProbe":false,"t3Rollover":true}},"contexts":{{"native":"next-launch","t3":"managed bridge: qualified request boundary"}}}}"#
            )
        }
    }
    fn report(valid: bool, collector: &str, claude: &str, codex: &str) -> String {
        let (platform, tray) = if cfg!(windows) { ("windows-preview", true) } else { ("source-only-unqualified", false) };
        format!(
            r#"{{"schemaVersion":1,"platform":"{platform}","policyValid":{valid},"collector":"{collector}","providers":{{"claude":{},"codex":{}}},"capacity":"configured relative-window estimates","critical":"opt-in; action-scope selection","motion":"cat and nyan; reduced-motion supported","tray":{tray},"macHandoff":"docs/plans/macos-handoff.md"}}"#,
            provider(true, claude),
            provider(false, codex)
        )
    }

    #[test]
    fn capabilities_report_each_registered_provider_and_what_is_fresh_of_it() {
        let directory = state("doctor-capabilities");
        let found = capabilities(&root(), &directory, Found { cswap: true, codex: false }, noon()).unwrap();
        assert_eq!(
            text(&found),
            report(true, "manual / no collector evidence", r#""installed":true,"configured":true,"freshAccounts":2"#, r#""installed":false,"configured":true,"freshAccounts":2"#)
        );
        // Each provider is installed when its own program is found, and not the other's.
        let other = capabilities(&root(), &directory, Found { cswap: false, codex: true }, noon()).unwrap();
        assert_eq!(member(&other, &["providers", "claude", "installed"]), r#"{"is":false}"#);
        assert_eq!(member(&other, &["providers", "codex", "installed"]), r#"{"is":true}"#);
    }

    #[test]
    fn capabilities_count_what_was_read_lately_and_the_plans_found_lately() {
        let directory = state("doctor-capabilities-fresh");
        let counted = |now: Dto| {
            let report = capabilities(&root(), &directory, BOTH, now).unwrap();
            let count = |path: &[&str]| report.path(path).unwrap().to_int().unwrap();
            (count(&["providers", "claude", "freshAccounts"]), count(&["providers", "codex", "freshAccounts"]), count(&["providers", "claude", "detectedPlans"]))
        };
        assert_eq!(counted(noon()), (2, 2, 0));
        changed(&directory, "status.json", |status| {
            let slots = status.g("slots").unwrap().arr();
            // An account whose read failed is not a fresh one, however lately it was tried.
            set(&slots[0], "status", "unavailable".into());
            set(&slots[1], "plan", obj! {"status" => "detected", "observedAt" => "2026-09-12T11:40:00.0000000+00:00", "profile" => "claude-pro"});
            set(&status.path(&["providers", "codex", "slots"]).unwrap().arr()[0], "observedAt", "2026-09-12T11:45:00.0000000+00:00".into());
        });
        // A reading is fresh for fifteen minutes and a plan for twenty, to the second.
        assert_eq!(counted(noon()), (1, 2, 1));
        assert_eq!(counted(noon().plus(1.0).unwrap()), (1, 1, 0));
        assert_eq!(counted(noon().plus(900.0).unwrap()), (0, 0, 0));
    }

    #[test]
    fn capabilities_of_a_directory_with_nothing_in_it_name_what_could_be_registered() {
        packaged_data(&root());
        let directory = scratch("doctor-capabilities-empty");
        let nothing = r#""installed":false,"configured":false,"freshAccounts":0"#;
        let said = || capabilities(&root(), &directory, NEITHER, noon()).map(|report| text(&report)).map_err(|stop| stop.message());
        assert_eq!(said(), Ok(report(false, "manual / no collector evidence", nothing, nothing)));
        assert!(fs::read_dir(&directory).unwrap().next().is_none(), "the report wrote something");
        fs::write(directory.join("collector.json"), r#"{"status":"ok","startedAt":"2026-09-12T11:59:00.0000000+00:00","completedAt":"2026-09-12T11:59:18.0000000+00:00"}"#).unwrap();
        assert_eq!(said(), Ok(report(false, "recent collection completed", nothing, nothing)));
        fs::write(directory.join("policy.json"), r#"{"mode":"automate","prefer":"one"}"#).unwrap();
        // A policy the reader cannot lay a snapshot out by is refused, and nothing is guessed.
        let refused = said().unwrap_err();
        assert!(refused.starts_with("This state cannot be shown: one of its values is not one HotPl8 writes (") && refused.ends_with("Run hotpl8 refresh; if that changes nothing, run hotpl8 doctor."), "{refused}");
    }
}
