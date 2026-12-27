//! The notify command: the user's own command, run by the collector once for each new alert.
//! The alerts are the tray's (tray.rs), and so is every rule about when there is one. The
//! command runs as the user, so only an edit of policy.json sets it: no HotPl8 command, agent
//! operation or MCP tool does. HotPl8 itself contacts nobody.

use crate::files;
use crate::insights::read_snapshot;
use crate::json;
use crate::obj;
use crate::process;
use crate::ps::*;
use crate::sha256;
use crate::time::Dto;
use crate::tray::{alerts, may_announce, Alert};
use std::path::Path;
use std::time::{Duration, Instant};

/// Which alerts the command was told. The tray keeps notification-state.json, a record of
/// its own, so neither silences the other.
const RECORD: &str = "notify-state.json";
/// How long one command may take, and how long after the first began another one may still
/// start. The wake holds tick.lock meanwhile, and `hotpl8 pause` and a policy edit fail at
/// once on a held lock, so slow commands do not follow one another.
const LIMIT: Duration = Duration::from_secs(30);
const ANOTHER: Duration = Duration::from_secs(10);
/// An alert that went away and came back is not told again sooner than this.
const AGAIN: f64 = 3600.0;

/// Runs the command given with the alert given, and answers its exit status.
pub type Send<'a> = &'a dyn Fn(&str, &V) -> R<i32>;

/// Tells the user's command each alert it has not been told. The record is written before
/// the command starts: a wake that is ended in the middle loses one alert, and never repeats
/// it every minute.
pub fn deliver(directory: &Path, policy: &V, now: Dto, send: Send) -> R<()> {
    deliver_within(directory, policy, now, send, ANOTHER)
}

fn deliver_within(directory: &Path, policy: &V, now: Dto, send: Send, another: Duration) -> R<()> {
    let path = directory.join(RECORD);
    let command = policy.g("notifyCommand")?;
    let (Some(command), true) = (command.as_str(), policy.g("notificationsEnabled")?.is_true()?) else {
        // Turned on again, it is told what is wrong then.
        let _ = std::fs::remove_file(&path);
        return Ok(());
    };
    if !may_announce(policy, now)? {
        return Ok(());
    }
    let found = alerts(&read_snapshot(directory, policy, false, now)?, policy, now)?;
    let hash = sha256::hash(command);
    let kept = json::read_or_null(&path);
    let earlier = made_before(&kept, &hash).unwrap_or(V::Null);
    let before = json::compact(&kept, 8).ok();

    let made = obj! {};
    let mut due = Vec::new();
    for alert in &found {
        let entry = earlier.gd(&alert.key)?;
        // An entry that does not read as one is no entry.
        if is_due(&entry, now).unwrap_or(true) {
            due.push(alert);
        } else {
            made.add_member(&alert.key, entry, true)?;
        }
    }
    for (key, entry) in earlier.props()? {
        if found.iter().any(|alert| alert.key == *key) {
            continue;
        }
        if is_remembered(&entry, now).unwrap_or(false) {
            entry.add_member("standing", false.into(), true)?;
            made.add_member(&key, entry, true)?;
        }
    }
    let record = obj! {"schemaVersion" => 1, "commandHash" => hash, "made" => &made};
    let written = json::compact(&record, 8)?;
    let started = Instant::now();
    let mut told = false;
    for alert in due {
        // What is left is in no record, so the next wake tells it.
        if started.elapsed() >= another {
            break;
        }
        let entry = obj! {"sentAt" => now.o(), "standing" => true};
        if let Some(until) = alert.until {
            entry.add_member("until", until.utc().o().into(), true)?;
        }
        made.add_member(&alert.key, entry, true)?;
        files::write_json(&path, &record, 8)?;
        told = true;
        let failure = match send(command, &payload(alert, now)?) {
            Ok(0) => continue,
            Ok(status) => format!("exit {status}"),
            Err(stop) => stop.said().unwrap_or("process_start_failed").to_string(),
        };
        // Never what the command printed, and never the command.
        files::event_detail(directory, "notify_failed", None, Some(&format!("{}: {failure}", alert.kind)));
    }
    if !told && before != Some(written) {
        files::write_json(&path, &record, 8)?;
    }
    Ok(())
}

/// The alerts this very command was told, where the record can be read and is of it.
fn made_before(kept: &V, hash: &str) -> R<V> {
    let made = kept.g("made")?;
    let ours = kept.g("schemaVersion")?.eq_i(1)? && kept.g("commandHash")?.ceq_s(hash)? && made.is_obj();
    Ok(if ours { made } else { V::Null })
}

/// Whether an alert there is now is told, by what the record says of it.
fn is_due(entry: &V, now: Dto) -> R<bool> {
    if entry.is_null() {
        return Ok(true);
    }
    let until = entry.g("until")?;
    if until.t()? {
        return Ok(Dto::of(&until)?.since(now).total_seconds() <= 0.0);
    }
    if entry.g("standing")?.is_true()? {
        return Ok(false);
    }
    let age = now.since(Dto::of(&entry.g("sentAt")?)?).total_seconds();
    // A time to come is a clock that was set back.
    Ok(age >= AGAIN || age < -300.0)
}

/// Whether the record of an alert that is not there now still has something to hold back.
fn is_remembered(entry: &V, now: Dto) -> R<bool> {
    if entry.is_null() {
        return Ok(false);
    }
    entry.g("sentAt").and_then(|sent| Dto::of(&sent))?;
    if entry.g("until")?.t()? {
        return Ok(!is_due(entry, now)?);
    }
    let age = now.since(Dto::of(&entry.g("sentAt")?)?).total_seconds();
    Ok((-300.0..AGAIN).contains(&age))
}

/// What the command is given. An account is its slot: never a label, an address or a token.
fn payload(alert: &Alert, now: Dto) -> R<V> {
    let text = |value: &Option<String>| value.as_deref().map_or(V::Null, |value| safe_text(value).into());
    Ok(obj! {
        "schemaVersion" => 1,
        "event" => alert.kind,
        "provider" => text(&alert.provider),
        "slot" => text(&alert.slot),
        "title" => safe_text(&alert.title),
        "message" => safe_text(&alert.text),
        "at" => now.o(),
    })
}

/// Runs the user's command in their home, with the alert as one line of JSON on its input and
/// as environment variables. One that holds nothing says `none`: cmd.exe leaves the name of an
/// empty variable where its value would go.
pub fn run(command: &str, payload: &V, home: &Path) -> R<i32> {
    let mut variables = Vec::new();
    for (name, member) in [("HOTPL8_EVENT", "event"), ("HOTPL8_PROVIDER", "provider"), ("HOTPL8_SLOT", "slot"), ("HOTPL8_TITLE", "title"), ("HOTPL8_MESSAGE", "message")] {
        variables.push((name, plain(payload.g(member)?.as_str().unwrap_or("none"), cfg!(windows))));
    }
    process::hand_over(command, &format!("{}\n", json::compact(payload, 4)?), &variables, home, LIMIT)
}

/// cmd.exe reads its line again once a variable is filled in, so what it would act on is
/// taken out. A Mac's shell does not.
fn plain(text: &str, windows: bool) -> String {
    text.chars().map(|c| if windows && matches!(c, '&' | '|' | '<' | '>' | '^' | '"') { ' ' } else { c }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::files::tests::{scratch, Scratch};
    use std::cell::RefCell;

    const NOON: &str = "2026-09-13T12:00:00.0000000+00:00";

    /// A state directory with one Claude account, and the clock it is looked at by.
    struct Lab {
        directory: Scratch,
        told: RefCell<Vec<String>>,
        answer: RefCell<R<i32>>,
    }
    impl Lab {
        fn new(name: &str) -> Lab {
            crate::display::packaged_data(&Path::new(env!("CARGO_MANIFEST_DIR")).join(".."));
            crate::time::set_zone(Some(0));
            Lab { directory: scratch(name), told: RefCell::new(Vec::new()), answer: RefCell::new(Ok(0)) }
        }
        fn at(later: i64) -> Dto {
            Dto::parse(NOON).and_then(|noon| noon.plus_seconds(later)).ok().unwrap()
        }
        /// The snapshot of a collection made so many seconds past noon.
        fn see(&self, later: i64, slot: &str) {
            let at = Lab::at(later).o();
            let slot = slot.replace("@at", &at);
            let text = format!(r#"{{"schemaVersion":2,"generatedAt":"{at}","collector":{{"startedAt":"{at}","completedAt":"{at}","status":"ok"}},"slots":[{slot}]}}"#);
            std::fs::write(self.directory.join("status.json"), text).unwrap();
        }
        /// What the command was told by a wake then.
        fn wake(&self, later: i64, policy: &V) -> Vec<String> {
            self.told.borrow_mut().clear();
            let send = |command: &str, payload: &V| -> R<i32> {
                self.told.borrow_mut().push(format!("{command} {} {}", payload.g("event")?.s()?, payload.g("slot")?.s()?));
                self.answer.replace(Ok(0))
            };
            deliver(&self.directory, policy, Lab::at(later), &send).ok().unwrap();
            self.told.borrow().clone()
        }
        fn events(&self) -> String {
            std::fs::read_to_string(self.directory.join("events.jsonl")).unwrap_or_default()
        }
    }
    fn policy(more: &str) -> V {
        json::parse(&format!(r#"{{"schemaVersion":2,"mode":"monitor","prefer":[1],"notificationsEnabled":true{more}}}"#), "").ok().unwrap()
    }
    const TELL: &str = r#","notifyCommand":"tell""#;
    const LOST: &str = r#"{"slot":1,"label":"one@example.invalid","email":"one@example.invalid","status":"relogin_required","fresh":false,"observedAt":"@at"}"#;
    const WELL: &str = r#"{"slot":1,"label":"one","status":"ok","fresh":true,"observedAt":"@at","used5h":10,"used7d":38,"streamKey":"stream-one"}"#;
    /// Its week ends at five in the afternoon.
    fn week(used: i32, reset: &str) -> String {
        format!(r#"{{"slot":1,"label":"one","status":"ok","fresh":true,"observedAt":"@at","used5h":10,"used7d":{used},"reset7d":"{reset}","streamKey":"stream-one"}}"#)
    }

    #[test]
    fn an_alert_is_told_once_while_it_stands_and_at_most_hourly_when_it_returns() {
        let lab = Lab::new("notify-once");
        let policy = policy(TELL);
        lab.see(0, LOST);
        assert_eq!(lab.wake(0, &policy), ["tell sign-in-needed 1"]);
        for later in [60, 4000] {
            lab.see(later, LOST);
            assert!(lab.wake(later, &policy).is_empty(), "{later}");
        }
        // Two hours on it has cleared, and it is back at once: the last word was long ago.
        lab.see(7200, WELL);
        assert!(lab.wake(7200, &policy).is_empty());
        lab.see(7260, LOST);
        assert_eq!(lab.wake(7260, &policy), ["tell sign-in-needed 1"]);
        // Gone and back within the hour: told when the hour is over, if it is still there.
        lab.see(7320, WELL);
        assert!(lab.wake(7320, &policy).is_empty());
        for later in [7380, 10_800] {
            lab.see(later, LOST);
            assert!(lab.wake(later, &policy).is_empty(), "{later}");
        }
        lab.see(10_860, LOST);
        assert_eq!(lab.wake(10_860, &policy), ["tell sign-in-needed 1"]);
        assert_eq!(lab.events(), "");
    }

    #[test]
    fn a_week_going_unused_is_told_once_until_an_hour_past_its_reset() {
        let lab = Lab::new("notify-week");
        let policy = policy(&format!(r#"{TELL},"unusedQuotaAlert":{{"enabled":true}}"#));
        lab.see(0, &week(38, "2026-09-13T17:00:00Z"));
        assert_eq!(lab.wake(0, &policy), ["tell weekly-unused 1"]);
        // It is gone for hours, and back with a reset some seconds later.
        lab.see(7200, WELL);
        assert!(lab.wake(7200, &policy).is_empty());
        lab.see(10_800, &week(38, "2026-09-13T17:00:20Z"));
        assert!(lab.wake(10_800, &policy).is_empty());
        // The next week, five hours before its own reset.
        let next = 7 * 86_400;
        lab.see(next, &week(20, "2026-09-20T17:00:00Z"));
        assert_eq!(lab.wake(next, &policy), ["tell weekly-unused 1"]);
    }

    #[test]
    fn nothing_is_told_that_was_not_asked_for_and_a_new_command_starts_over() {
        let lab = Lab::new("notify-asked");
        let record = lab.directory.join(RECORD);
        lab.see(0, LOST);
        assert!(lab.wake(0, &policy("")).is_empty() && !record.exists());
        // A Sunday, for someone who works on Mondays: nothing told, and nothing forgotten.
        let monday = policy(&format!(r#"{TELL},"automation":{{"schedule":{{"days":[1],"start":"09:00","end":"17:00","timeZone":"UTC"}}}}"#));
        assert!(lab.wake(0, &monday).is_empty() && !record.exists());
        assert_eq!(lab.wake(0, &policy(TELL)).len(), 1);
        assert!(lab.wake(60, &monday).is_empty() && record.exists());
        assert!(lab.wake(60, &policy(TELL)).is_empty());
        assert_eq!(lab.wake(120, &policy(r#","notifyCommand":"tell2""#)), ["tell2 sign-in-needed 1"]);
        let off = json::parse(r#"{"schemaVersion":2,"mode":"monitor","prefer":[1],"notifyCommand":"tell2"}"#, "").ok().unwrap();
        assert!(lab.wake(180, &off).is_empty() && !record.exists());
        assert_eq!(lab.wake(240, &policy(TELL)).len(), 1);
    }

    #[test]
    fn a_failed_command_is_an_event_and_is_not_tried_again() {
        let lab = Lab::new("notify-failed");
        lab.see(0, LOST);
        let _ = lab.answer.replace(Ok(3));
        assert_eq!(lab.wake(0, &policy(TELL)).len(), 1);
        assert!(lab.wake(60, &policy(TELL)).is_empty());
        assert!(lab.events().contains(r#""code":"notify_failed","detail":"sign-in-needed: exit 3""#), "{}", lab.events());
        let _ = lab.answer.replace(fail("process_timeout"));
        assert_eq!(lab.wake(120, &policy(r#","notifyCommand":"secret-word""#)).len(), 1);
        assert!(lab.events().contains(r#""detail":"sign-in-needed: process_timeout""#), "{}", lab.events());
        assert!(!lab.events().contains("secret-word"));
        assert!(!std::fs::read_to_string(lab.directory.join(RECORD)).unwrap().contains("secret-word"));
    }

    #[test]
    fn a_slow_command_leaves_the_next_alert_to_the_next_wake() {
        let lab = Lab::new("notify-slow");
        lab.see(0, &format!("{LOST},{}", LOST.replace(r#""slot":1"#, r#""slot":2"#)));
        let wake = |another: Duration| {
            let told = RefCell::new(Vec::new());
            let send = |_: &str, payload: &V| -> R<i32> {
                told.borrow_mut().push(payload.g("slot")?.s()?);
                std::thread::sleep(Duration::from_millis(1100));
                Ok(0)
            };
            deliver_within(&lab.directory, &policy(TELL), Lab::at(0), &send, another).ok().unwrap();
            told.into_inner()
        };
        // The first command outlasts the time another may still start in.
        assert_eq!(wake(Duration::from_secs(1)), ["1"]);
        assert_eq!(wake(Duration::from_secs(1)), ["2"]);
        assert!(wake(ANOTHER).is_empty());
    }

    /// Without a record that can be written an alert would be told every minute.
    #[test]
    fn nothing_is_told_that_cannot_be_recorded_and_a_spoiled_record_starts_over() {
        let lab = Lab::new("notify-record");
        let path = lab.directory.join(RECORD);
        lab.see(0, LOST);
        std::fs::create_dir_all(path.join("in the way")).unwrap();
        let send = |_: &str, _: &V| -> R<i32> { panic!("told without a record") };
        assert!(deliver(&lab.directory, &policy(TELL), Lab::at(0), &send).is_err());
        std::fs::remove_dir_all(&path).unwrap();
        for spoiled in ["not json", "[1]", r#"{"schemaVersion":1,"made":7}"#] {
            std::fs::write(&path, spoiled).unwrap();
            assert_eq!(lab.wake(0, &policy(TELL)).len(), 1, "{spoiled}");
        }
        let hash = sha256::hash("tell");
        for entry in ["7", r#"{"sentAt":"never","standing":false}"#, r#"{"sentAt":"2026-09-13T11:59:00Z","until":"never"}"#] {
            std::fs::write(&path, format!(r#"{{"schemaVersion":1,"commandHash":"{hash}","made":{{"claude/1/auth":{entry},"gone":{entry}}}}}"#)).unwrap();
            assert_eq!(lab.wake(0, &policy(TELL)).len(), 1, "{entry}");
            assert!(!std::fs::read_to_string(&path).unwrap().contains("gone"), "{entry}");
        }
    }

    #[test]
    fn the_command_is_given_a_slot_and_never_a_label_or_an_address() {
        let lab = Lab::new("notify-payload");
        lab.see(0, LOST);
        let given = RefCell::new(String::new());
        let send = |_: &str, payload: &V| -> R<i32> {
            given.replace(json::compact(payload, 4)?);
            Ok(0)
        };
        deliver(&lab.directory, &policy(TELL), Lab::at(0), &send).ok().unwrap();
        let given = given.into_inner();
        assert!(given.starts_with(r#"{"schemaVersion":1,"event":"sign-in-needed","provider":"claude","slot":"1","title":"Claude sign-in needed","message":""#), "{given}");
        assert!(given.ends_with(&format!(r#","at":"{NOON}"}}"#)) && !given.contains("example.invalid"), "{given}");
    }

    #[test]
    fn a_windows_shell_is_given_nothing_to_act_on() {
        assert_eq!(plain("a & b | c > \"d\" ^e < 62%", true), "a   b   c    d   e   62%");
        assert_eq!(plain("a & \"b\"", false), "a & \"b\"");
    }

    /// The real thing: a shell, its input and its variables.
    #[test]
    fn the_command_reads_the_alert_from_its_input_and_its_variables() {
        let directory = scratch("notify-run");
        let alert = Alert { key: "k".into(), kind: "weekly-unused", provider: Some("claude".into()), slot: Some("1".into()), title: "A & B".into(), text: "62% left".into(), until: None };
        let payload = payload(&alert, Lab::at(0)).ok().unwrap();
        let command = if cfg!(windows) { "findstr . > \"told.txt\" & echo %HOTPL8_EVENT%/%HOTPL8_SLOT%/%HOTPL8_TITLE%/%HOTPL8_MESSAGE%>> told.txt & exit /b 4" } else { "cat > told.txt; echo \"$HOTPL8_EVENT/$HOTPL8_SLOT/$HOTPL8_TITLE/$HOTPL8_MESSAGE\" >> told.txt; exit 4" };
        assert_eq!(run(command, &payload, &directory).ok().unwrap(), 4);
        let told = std::fs::read_to_string(directory.join("told.txt")).unwrap();
        let lines: Vec<&str> = told.lines().map(str::trim_end).collect();
        assert_eq!(lines[0], json::compact(&payload, 4).ok().unwrap());
        assert_eq!(lines[1], if cfg!(windows) { "weekly-unused/1/A   B/62% left" } else { "weekly-unused/1/A & B/62% left" });
        // One that is about no account.
        let whole = Alert { provider: None, slot: None, ..alert };
        let command = if cfg!(windows) { "echo %HOTPL8_PROVIDER%/%HOTPL8_SLOT%> told.txt" } else { "echo \"$HOTPL8_PROVIDER/$HOTPL8_SLOT\" > told.txt" };
        assert_eq!(run(command, &super::payload(&whole, Lab::at(0)).ok().unwrap(), &directory).ok().unwrap(), 0);
        assert_eq!(std::fs::read_to_string(directory.join("told.txt")).unwrap().trim_end(), "none/none");
    }
}
