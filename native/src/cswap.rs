//! The part of HotPl8 that touches cswap, the program that holds the
//! Claude accounts: where it is, how long it may take, and the one request HotPl8 ever
//! sends through it. HotPl8 never presents a credential itself. It asks cswap to run, and
//! cswap renews under its own per-account lock, taking up a newer credential where one
//! exists: replaying a superseded one is how a whole family of them is revoked.

use crate::json;
use crate::process;
use crate::ps::*;
use crate::sha256;
use crate::time::Dto;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

/// Get-CswapReadTimeoutMs. Reading the accounts renews a sign-in that has expired, and a
/// renewed sign-in replaces a single-use token: cswap stopped halfway has spent the old
/// token without storing the new one, and the account needs a person to sign in again.
/// Its longest road through one renewal is 85 seconds, so it is given 90.
pub const READ_TIMEOUT_MS: u64 = 90_000;

/// Get-Hotpl8UserHome: where cswap keeps its accounts.
pub fn user_home() -> R<PathBuf> {
    for name in ["USERPROFILE", "HOME"] {
        if let Some(home) = std::env::var_os(name).filter(|home| !home.is_empty()) {
            return Ok(PathBuf::from(home));
        }
    }
    fail("Neither USERPROFILE nor HOME is set.")
}

/// Where a cswap may be: what this machine's environment says, or what a test names.
pub struct Places {
    /// HOTPL8_NATIVE_BIN, the directory of the programs HotPl8 installed.
    pub owned: Option<PathBuf>,
    pub home: Option<PathBuf>,
    /// The one place every user of the machine shares.
    pub shared: PathBuf,
    pub path: Option<OsString>,
    pub extensions: Option<String>,
    /// LOCALAPPDATA and APPDATA, under which Windows keeps a person's Pythons.
    pub local: Option<PathBuf>,
    pub roaming: Option<PathBuf>,
}

impl Places {
    pub fn here() -> Places {
        let directory = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty()).map(PathBuf::from);
        Places {
            owned: directory("HOTPL8_NATIVE_BIN"),
            home: user_home().ok(),
            shared: PathBuf::from("/usr/local/bin/cswap"),
            path: std::env::var_os("PATH"),
            extensions: std::env::var("PATHEXT").ok(),
            local: directory("LOCALAPPDATA"),
            roaming: directory("APPDATA"),
        }
    }
}

/// `(Get-Command cswap).Source`: the first cswap a directory of PATH holds.
fn on_path(places: &Places) -> Option<PathBuf> {
    let path = places.path.as_ref()?;
    let extensions: Vec<String> = if cfg!(windows) {
        let known = places.extensions.clone().unwrap_or_else(|| ".COM;.EXE;.BAT;.CMD".into());
        // The collector starts programs, and a batch shim only with the words it knows.
        known.split(';').map(str::to_ascii_lowercase).filter(|e| [".com", ".exe", ".bat", ".cmd"].contains(&e.as_str())).collect()
    } else {
        vec![String::new()]
    };
    for directory in std::env::split_paths(path).filter(|directory| directory.is_absolute()) {
        for extension in &extensions {
            let candidate = directory.join(format!("cswap{extension}"));
            if runnable(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

#[cfg(unix)]
pub(crate) fn runnable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|file| file.is_file() && file.permissions().mode() & 0o111 != 0)
}
#[cfg(not(unix))]
pub(crate) fn runnable(path: &Path) -> bool {
    path.is_file()
}

/// The cswap of the newest-named Python under `base`: `Python*\Scripts\cswap.exe`.
fn beside_python(base: PathBuf) -> Option<PathBuf> {
    let mut found: Vec<PathBuf> = std::fs::read_dir(base)
        .ok()?
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().to_ascii_lowercase().starts_with("python"))
        .map(|entry| entry.path().join("Scripts").join("cswap.exe"))
        .filter(|candidate| candidate.is_file())
        .collect();
    found.sort_by_key(|candidate| candidate.to_string_lossy().to_ascii_lowercase());
    found.pop()
}

/// Resolve-CswapExecutable: the one named, then the one HotPl8 installed, then the ones a
/// person installs. On Windows `pip install --user` puts cswap in a Scripts directory that
/// is not on PATH, so the usual places are looked in as well.
pub fn resolve_executable(named: Option<&str>) -> Option<String> {
    if let Some(named) = named.filter(|named| !named.is_empty()) {
        return Some(named.to_string());
    }
    found_in(&Places::here()).map(|path| path.to_string_lossy().into_owned())
}

/// The cswap that is used when none is named.
fn found_in(places: &Places) -> Option<PathBuf> {
    if let Some(owned) = &places.owned {
        let owned = owned.join(if cfg!(windows) { "cswap.exe" } else { "cswap" });
        if owned.is_file() {
            return Some(owned);
        }
    }
    let usual = [places.home.as_ref().map(|home| home.join(".local").join("bin").join("cswap")), Some(places.shared.clone())];
    if let Some(found) = usual.into_iter().flatten().find(|candidate| candidate.exists()) {
        return Some(found);
    }
    if let Some(found) = on_path(places) {
        return Some(found);
    }
    let local = places.local.as_ref().and_then(|base| beside_python(base.join("Programs").join("Python")));
    local.or_else(|| places.roaming.as_ref().and_then(|base| beside_python(base.join("Python"))))
}

/// How long past the moment cswap planned to read an account again a reading is still
/// waited for: the collector lists cswap every minute, so two of its runs.
pub const PACED_GRACE_S: f64 = 120.0;
/// The longest wait between reads cswap plans on purpose: POST_429_MAX_INTERVAL_S (1800)
/// with its JITTER_FRAC (0.1) on top (claude_swap/poll_policy.py). A plan for a longer
/// one is not pacing HotPl8 vouches for.
pub const PACED_MAX_S: f64 = 1800.0 * 1.1;
/// The longest wait cswap sets after a refused read: the server's Retry-After with its
/// margin, capped at RETRY_AFTER_FLOOR_CAP_S (claude_swap/usage_store.py).
pub const REFUSED_WAIT_MAX_S: f64 = 4500.0;
/// How old a reading cswap goes on trusting after a refused read:
/// RATE_LIMIT_TRUST_MAX_AGE_S (claude_swap/usage_store.py).
pub const REFUSED_TRUST_MAX_S: f64 = 7200.0;

/// Until when a reading older than HotPl8 would like is one cswap is deliberately not
/// renewing yet: its own usage cache says this account's reading was taken when the age
/// says it was and names the moment it will read again. That moment is the plan
/// (`nextPollAt`), or, after a refused read (`lastError` `http-429`), the end of the wait
/// cswap set then (`backoffUntil`): cswap leaves the plan as it was, already due, and does
/// not read the account before the wait ends. After any other failure, or a wait outside
/// cswap's bounds (longer than it ever sets, from an attempt before this reading, past the
/// age it trusts after a refusal), the plan alone counts. Anything that does not say so
/// exactly (no cache, another schema, another account, another reading, no plan, a plan
/// longer than cswap ever makes, a planned read that is long gone) is not pacing: None,
/// and the reading is stale as before.
pub fn paced_until(home: &Path, slot: i32, email: &str, organization: &V, age: f64, now: Dto) -> Option<Dto> {
    let text = std::fs::read_to_string(home.join(".claude-swap-backup").join("cache").join("usage.json")).ok()?;
    let cache = json::parse_foreign(text.trim_start_matches('\u{feff}')).ok()?;
    if !cache.g("schemaVersion").ok()?.eq_i(2).ok()? {
        return None;
    }
    let row = cache.g("accounts").ok()?.g(&slot.to_string()).ok()?;
    if !row.g("email").ok()?.is_str() || row.g("email").ok()?.s().ok()? != email {
        return None;
    }
    if organization.is_str() && row.g("organizationUuid").ok()?.s().ok()? != organization.s().ok()? {
        return None;
    }
    let number = |name: &str| row.g(name).ok().filter(V::is_number).and_then(|value| value.dbl().ok());
    let (fetched, next) = (number("fetchedAt")?, number("nextPollAt")?);
    let now = now.unix_seconds() as f64;
    let consistent = (now - age - fetched).abs() <= 30.0;
    if !consistent || next < fetched || next - fetched > PACED_MAX_S + 30.0 {
        return None;
    }
    let refused = row.g("lastError").ok().is_some_and(|error| error.eq_s("http-429").unwrap_or(false));
    // Only a refusal inside cswap's own bounds moves the planned read to the end of its
    // wait. Any other failure (cswap waits at least 30 s after each one) leaves the plan in
    // charge, with its grace, as before.
    let planned = match (number("backoffUntil"), number("lastAttemptAt")) {
        (Some(wait), Some(attempt))
            if wait > next
                && refused
                && attempt >= fetched
                && attempt <= now + 30.0
                && wait >= attempt
                && wait - attempt <= REFUSED_WAIT_MAX_S + 30.0
                && wait - fetched <= REFUSED_TRUST_MAX_S + 30.0 =>
        {
            wait
        }
        _ => next,
    };
    if now > planned + PACED_GRACE_S {
        return None;
    }
    Dto::from_unix_seconds((planned + PACED_GRACE_S).ceil() as i64).ok()
}

/// The name cswap gives an account's own session directory.
pub fn slug_email(email: &str) -> String {
    email.chars().map(|c| if c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-') { c } else { '_' }).collect()
}

/// Where cswap stores the sign-in it will use for this account next.
pub fn stored_credential(home: &Path, slot: i32, email: &str) -> PathBuf {
    home.join(".claude-swap-backup").join("credentials").join(format!(".creds-{slot}-{email}.enc"))
}

/// The copy of the sign-in a request through cswap leaves in the account's own session.
pub fn session_credential(home: &Path, slot: i32, email: &str) -> PathBuf {
    home.join(".claude-swap-backup").join("sessions").join(format!("{slot}-{}", slug_email(email))).join(".credentials.json")
}

/// [Convert]::FromBase64String
fn base64(text: &str) -> Option<Vec<u8>> {
    let symbols: Vec<u8> = text.bytes().filter(|b| !matches!(b, b' ' | b'\t' | b'\r' | b'\n')).collect();
    if symbols.len() % 4 != 0 {
        return None;
    }
    let mut out = Vec::with_capacity(symbols.len() / 4 * 3);
    for (index, group) in symbols.chunks(4).enumerate() {
        let last = index + 1 == symbols.len() / 4;
        let padding = group.iter().rev().take_while(|b| **b == b'=').count();
        if padding > 2 || (padding > 0 && !last) {
            return None;
        }
        let mut bits = 0u32;
        for symbol in &group[..4 - padding] {
            let value = match symbol {
                b'A'..=b'Z' => symbol - b'A',
                b'a'..=b'z' => symbol - b'a' + 26,
                b'0'..=b'9' => symbol - b'0' + 52,
                b'+' => 62,
                b'/' => 63,
                _ => return None,
            };
            bits = bits << 6 | u32::from(value);
        }
        bits <<= 6 * padding;
        out.extend_from_slice(&bits.to_be_bytes()[1..4 - padding]);
    }
    Some(out)
}

/// Which sign-in a file holds and when it expires, as text that is no
/// secret: the start of a digest of the token, never the token. `-` says there is no such
/// file and `?` that it cannot be read; the difference matters, because a file that is
/// absent after a request has been cleaned up and one that cannot be read has not. A
/// refresh token is used once, so two holders replaying one can get it revoked; the mark
/// lets the log show one sign-in giving way to the next. It does not show which program
/// renewed a token, or why the provider refused one.
pub fn credential_mark(path: &Path, encoded: bool) -> String {
    if !path.exists() {
        return "-".into();
    }
    let read = || -> Option<String> {
        let bytes = std::fs::read(path).ok().filter(|bytes| bytes.len() <= 1_048_576)?;
        let bytes = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(&bytes).to_vec();
        let bytes = if encoded { base64(String::from_utf8_lossy(&bytes).trim())? } else { bytes };
        let sign_in = json::parse(&String::from_utf8_lossy(&bytes), "").ok()?.g("claudeAiOauth").ok()?;
        if !sign_in.t().ok()? {
            return None;
        }
        let token = sign_in.g("refreshToken").ok()?.s().ok()?;
        if blank(&token).ok()? {
            return None;
        }
        let print = sha256::hex(&sha256::digest(token.as_bytes())[..6], false);
        let expires = sign_in.g("expiresAt").ok()?;
        let until = || -> R<String> {
            if !expires.t()? {
                return throw();
            }
            Ok(Dto::from_unix_milliseconds(expires.to_long()?)?.month_day_hour_minute())
        };
        Some(format!("{print}@{}", until().unwrap_or_else(|_| "?".into())))
    };
    read().unwrap_or_else(|| "?".into())
}

/// Claude Code's own folder: `CLAUDE_CONFIG_DIR` when set, else `.claude` in the home.
pub fn claude_folder(home: &Path) -> PathBuf {
    folder_named(home, std::env::var_os("CLAUDE_CONFIG_DIR"))
}

fn folder_named(home: &Path, named: Option<OsString>) -> PathBuf {
    named.filter(|value| !value.is_empty()).map_or_else(|| home.join(".claude"), PathBuf::from)
}

/// When the active account's sign-in ends: the date on what Claude Code itself holds, else
/// on cswap's copy, which can lag behind a sign-in made inside Claude Code. A Mac gives no
/// date: Claude Code renews there in the Keychain, which does not show one, and a file
/// beside it can be out of date. A stale date would call for a sign-in nobody needs and
/// stop the account's warm and recovery requests, so no warning is the safer answer.
pub fn active_sign_in_end(folder: &Path, stored: &Path) -> Option<Dto> {
    if cfg!(target_os = "macos") {
        return None;
    }
    sign_in_end(&folder.join(".credentials.json"), false).or_else(|| sign_in_end(stored, true))
}

/// When a sign-in can no longer be renewed, by the provider's own date. Each renewal
/// replaces the token and leaves this date where it was, so a sign-in in daily use still
/// ends and only a person signing in again sets a new one. `None` says the file does not
/// tell: it is absent, unreadable, or written by a client that does not keep the date.
pub fn sign_in_end(path: &Path, encoded: bool) -> Option<Dto> {
    let bytes = std::fs::read(path).ok().filter(|bytes| bytes.len() <= 1_048_576)?;
    let bytes = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(&bytes).to_vec();
    let bytes = if encoded { base64(String::from_utf8_lossy(&bytes).trim())? } else { bytes };
    let sign_in = json::parse(&String::from_utf8_lossy(&bytes), "").ok()?.g("claudeAiOauth").ok()?;
    let end = sign_in.g("refreshTokenExpiresAt").ok()?;
    if !end.is_number() {
        return None;
    }
    Dto::from_unix_milliseconds(end.to_long().ok()?).ok()
}

/// How long before its end a sign-in is mentioned. The client's own notice comes three
/// days before, and only inside its own screen.
const SIGN_IN_WARN_SECONDS: f64 = 7.0 * 86_400.0;

/// The seconds left of a sign-in that is near its end, not above zero once it has passed.
/// `None` when the end is unknown or still far away.
pub fn sign_in_left(ends_at: &V, now: Dto) -> R<Option<f64>> {
    if !ends_at.t()? {
        return Ok(None);
    }
    let Ok(end) = Dto::parse_external(&ends_at.s()?) else { return Ok(None) };
    let left = end.since(now).total_seconds();
    Ok((left <= SIGN_IN_WARN_SECONDS).then_some(left))
}

/// How much of a sign-in is left, in the largest unit that fits.
pub fn sign_in_left_text(left: f64) -> String {
    let seconds = left.max(0.0) as i64;
    if seconds >= 86_400 {
        format!("{}d", seconds / 86_400)
    } else if seconds >= 3_600 {
        format!("{}h", seconds / 3_600)
    } else {
        format!("{}m", seconds / 60)
    }
}

/// What to tell a person about a sign-in near or past its end, once for any screen.
pub fn sign_in_notice(ends_at: &V, now: Dto) -> R<Option<String>> {
    Ok(sign_in_left(ends_at, now)?.map(|left| if left <= 0.0 { "sign-in ended".to_string() } else { format!("sign-in ends in {}", sign_in_left_text(left)) }))
}

/// A request that worked through a session of the account's own, yet
/// left the stored sign-in exactly as it was. The session renewed its own copy, that copy
/// is deleted afterwards, and the stored one was not replaced: the account will need a
/// person to sign in when it expires. A mark that could not be read proves nothing.
pub fn ping_unrenewed(ok: bool, before: &str, after: &str, cleared: &str) -> bool {
    ok && cleared != "absent" && before.contains('@') && before == after
}

/// What a request through cswap came to.
pub struct Ping {
    pub ok: bool,
    pub unrenewed: bool,
}

fn delete(path: &Path) -> std::io::Result<()> {
    let Err(error) = std::fs::remove_file(path) else { return Ok(()) };
    // Remove-Item -Force also removes a file marked read-only.
    let Ok(file) = std::fs::metadata(path) else { return Err(error) };
    let mut permissions = file.permissions();
    #[allow(clippy::permissions_set_readonly_false)]
    permissions.set_readonly(false);
    std::fs::set_permissions(path, permissions)?;
    std::fs::remove_file(path)
}

/// One smallest request as this account, to open its window or to test a
/// sign-in cswap has stopped testing.
///
/// `cswap run` belongs to the one process it starts and never moves the account every
/// other session uses, so it is safe while a hold is in force. `--strict-mcp-config`
/// keeps the request from starting the user's tool servers. What follows `--` is handed to
/// `claude` as it stands, so it opens on the first flag: a `claude` there was the request's
/// prompt, and every ping until 2026-12 asked a whole turn about it. `--require-session` is left
/// out on purpose: for the account already in use cswap takes a road that makes no second
/// copy of the sign-in, and that flag turns the road into a refusal.
///
/// A request that fails must never read as one that worked: only exit status 0 is a
/// request sent. Afterwards the session's copy of the sign-in is deleted whatever the
/// result, because a sign-in is renewed by a single-use token and two stored copies of
/// one token are how an account is locked out. One line of the audit says what the
/// stored sign-in was before and after, in marks that are no secret.
pub fn slot_ping(cswap: &str, home: &Path, slot: i32, email: &str, root: &Path, kind: &str) -> Ping {
    let stored = stored_credential(home, slot, email);
    let session = session_credential(home, slot, email);
    let stored_before = credential_mark(&stored, true);
    let session_before = credential_mark(&session, false);
    let words = ["run", &slot.to_string(), "--", "--model", "haiku", "--strict-mcp-config", "-p", "."];
    let ok = process::run(cswap, &words, 90_000).is_ok_and(|finished| finished.exit_code == 0);
    let session_after = credential_mark(&session, false);
    let cleared = if !session.exists() {
        "absent"
    } else if delete(&session).is_ok() {
        "cleared"
    } else {
        "CLEAR-FAILED"
    };
    let stored_after = credential_mark(&stored, true);
    let unrenewed = ping_unrenewed(ok, &stored_before, &stored_after, cleared);
    let at = Dto::now().map_or_else(|_| String::new(), Dto::o);
    let said = if ok { "True" } else { "False" };
    let line = format!("{at} slot {slot} kind={kind} ok={said} enc {stored_before} -> {stored_after} prof-before={session_before} prof={cleared} prof-after={session_after}");
    audit(&root.join("cred-audit.log"), &line);
    Ping { ok, unrenewed }
}

/// One more line in cred-audit.log, which never grows past two files. Best effort: the
/// request has been made whether or not it can be written down.
fn audit(path: &Path, line: &str) {
    use std::io::Write;
    if std::fs::metadata(path).is_ok_and(|file| file.len() > 262_144) {
        let mut kept = path.as_os_str().to_owned();
        kept.push(".1");
        let _ = std::fs::copy(path, kept);
        let _ = std::fs::write(path, "");
    }
    let Ok(mut file) = std::fs::OpenOptions::new().append(true).create(true).open(path) else { return };
    let _ = file.write_all(format!("{line}{}", if cfg!(windows) { "\r\n" } else { "\n" }).as_bytes());
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::files::tests::{scratch, shared_rules};

    /// A sign-in no account has: `{"claudeAiOauth":{"refreshToken":"fictional-refresh-token","expiresAt":1791288000000}}`.
    const SESSION: &str = r#"{"claudeAiOauth":{"refreshToken":"fictional-refresh-token","expiresAt":1791288000000}}"#;
    const STORED: &str = "eyJjbGF1ZGVBaU9hdXRoIjp7InJlZnJlc2hUb2tlbiI6ImZpY3Rpb25hbC1yZWZyZXNoLXRva2VuIiwiZXhwaXJlc0F0IjoxNzkxMjg4MDAwMDAwfX0=";

    #[test]
    fn a_sign_in_says_when_it_ends_and_never_guesses() {
        let directory = scratch("sign-in-end");
        let plain = directory.join("plain.json");
        let noon = Dto::parse("2026-10-06T12:00:00Z").ok().unwrap().o();
        std::fs::write(&plain, r#"{"claudeAiOauth":{"refreshToken":"fictional","refreshTokenExpiresAt":1791288000000}}"#).unwrap();
        assert_eq!(sign_in_end(&plain, false).unwrap().o(), noon);
        // `{"claudeAiOauth":{"refreshToken":"fictional","refreshTokenExpiresAt":1791288000000}}`, as cswap stores it.
        let stored = directory.join("stored.enc");
        std::fs::write(&stored, "eyJjbGF1ZGVBaU9hdXRoIjp7InJlZnJlc2hUb2tlbiI6ImZpY3Rpb25hbCIsInJlZnJlc2hUb2tlbkV4cGlyZXNBdCI6MTc5MTI4ODAwMDAwMH19").unwrap();
        assert_eq!(sign_in_end(&stored, true).unwrap().o(), noon);
        // Nothing that does not state the date is taken to have one.
        std::fs::write(&plain, SESSION).unwrap();
        assert!(sign_in_end(&plain, false).is_none());
        std::fs::write(&plain, r#"{"claudeAiOauth":{"refreshTokenExpiresAt":"soon"}}"#).unwrap();
        assert!(sign_in_end(&plain, false).is_none());
        std::fs::write(&plain, "not json").unwrap();
        assert!(sign_in_end(&plain, false).is_none());
        assert!(sign_in_end(&directory.join("absent"), false).is_none());

        let home = Path::new("home");
        assert_eq!(folder_named(home, None), home.join(".claude"));
        assert_eq!(folder_named(home, Some(OsString::new())), home.join(".claude"));
        assert_eq!(folder_named(home, Some(OsString::from("elsewhere"))), PathBuf::from("elsewhere"));
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn a_sign_in_is_mentioned_only_near_its_end() {
        let now = Dto::parse("2026-10-06T12:00:00Z").ok().unwrap();
        let notice = |ends: &str| sign_in_notice(&V::from(ends), now).ok().unwrap();
        assert_eq!(notice("2026-10-13T12:00:01Z"), None);
        assert_eq!(notice("2026-10-13T12:00:00Z").as_deref(), Some("sign-in ends in 7d"));
        assert_eq!(notice("2026-10-06T14:30:00Z").as_deref(), Some("sign-in ends in 2h"));
        assert_eq!(notice("2026-10-06T12:10:00Z").as_deref(), Some("sign-in ends in 10m"));
        assert_eq!(notice("2026-10-06T12:00:00Z").as_deref(), Some("sign-in ended"));
        assert_eq!(notice("2026-09-06T12:00:00Z").as_deref(), Some("sign-in ended"));
        assert_eq!(notice("not a time"), None);
        assert_eq!(sign_in_notice(&V::Null, now).ok().unwrap(), None);
    }

    /// cswap's cache vouches for an old reading only when it names this account, this very
    /// reading and a next read cswap could have planned, not long gone.
    #[test]
    fn a_reading_is_paced_only_when_cswap_s_own_cache_says_exactly_so() {
        let directory = scratch("paced-until");
        let home = directory.join("home");
        let cache = home.join(".claude-swap-backup").join("cache");
        let now = Dto::parse("2026-10-06T12:00:00Z").ok().unwrap();
        let noon = 1_791_288_000_i64;
        let organization = V::from("org-1");
        let until = |age: f64| paced_until(&home, 1, "one@example.invalid", &organization, age, now).map(|at| at.unix_seconds() - noon);
        let row = |email: &str, org: &str, fetched: i64, next: i64| {
            format!(r#"{{"schemaVersion":2,"accounts":{{"1":{{"email":"{email}","organizationUuid":"{org}","fetchedAt":{},"nextPollAt":{}}}}}}}"#, noon + fetched, noon + next)
        };
        let write = |text: &str| std::fs::write(cache.join("usage.json"), text).unwrap();
        // No cache at all.
        assert_eq!(until(1200.0), None);
        std::fs::create_dir_all(&cache).unwrap();
        // Read twenty minutes ago, next read planned in ten: paced until two minutes past it.
        write(&row("one@example.invalid", "org-1", -1200, 600));
        assert_eq!(until(1200.0), Some(720));
        write(&format!("\u{feff}{}", row("one@example.invalid", "org-1", -1200, 600)));
        assert_eq!(until(1200.0), Some(720));
        // The planned read went by more than two minutes ago.
        write(&row("one@example.invalid", "org-1", -1200, -300));
        assert_eq!(until(1200.0), None);
        // Another schema, account, organization or reading.
        write(&row("one@example.invalid", "org-1", -1200, 600).replace(r#""schemaVersion":2"#, r#""schemaVersion":1"#));
        assert_eq!(until(1200.0), None);
        write(&row("someone@example.invalid", "org-1", -1200, 600));
        assert_eq!(until(1200.0), None);
        write(&row("one@example.invalid", "org-2", -1200, 600));
        assert_eq!(until(1200.0), None);
        write(&row("one@example.invalid", "org-1", -1260, 600));
        assert_eq!(until(1200.0), None);
        // No plan, and plans cswap never makes.
        write(&row("one@example.invalid", "org-1", -1200, 600).replace(r#","nextPollAt""#, r#","plannedAt""#));
        assert_eq!(until(1200.0), None);
        write(&row("one@example.invalid", "org-1", -1200, 780));
        assert_eq!(until(1200.0), Some(900));
        write(&row("one@example.invalid", "org-1", -1200, 900));
        assert_eq!(until(1200.0), None);
        write(&row("one@example.invalid", "org-1", -60, -90));
        assert_eq!(until(60.0), None);
        write("not json");
        assert_eq!(until(1200.0), None);
        std::fs::remove_dir_all(directory).unwrap();
    }

    /// After a refused read cswap leaves its plan as it was, long gone, and waits until
    /// `backoffUntil` before it reads the account again. That wait is pacing too, as long as
    /// it is one cswap sets after a 429 and the reading is one it still trusts.
    #[test]
    fn a_reading_cswap_waits_on_after_a_refused_read_is_paced() {
        let directory = scratch("paced-backoff");
        let home = directory.join("home");
        let cache = home.join(".claude-swap-backup").join("cache");
        std::fs::create_dir_all(&cache).unwrap();
        let now = Dto::parse("2026-10-06T12:00:00Z").ok().unwrap();
        let noon = 1_791_288_000_i64;
        let organization = V::from("org-1");
        let until = |age: f64| paced_until(&home, 1, "one@example.invalid", &organization, age, now).map(|at| at.unix_seconds() - noon);
        let row = |fetched: i64, next: i64, attempt: i64, backoff: i64, error: &str| {
            format!(
                r#"{{"schemaVersion":2,"accounts":{{"1":{{"email":"one@example.invalid","organizationUuid":"org-1","fetchedAt":{},"nextPollAt":{},"lastAttemptAt":{},"backoffUntil":{},"lastError":"{error}"}}}}}}"#,
                noon + fetched,
                noon + next,
                noon + attempt,
                noon + backoff
            )
        };
        let write = |text: &str| std::fs::write(cache.join("usage.json"), text).unwrap();
        // Read twenty-one minutes ago; the read planned fifteen minutes ago was refused, and
        // cswap waits fourteen more minutes: paced until two minutes past the end of the wait.
        write(&row(-1260, -900, -900, 840, "http-429"));
        assert_eq!(until(1260.0), Some(960));
        // The wait ended more than two minutes ago.
        write(&row(-1260, -900, -900, -180, "http-429"));
        assert_eq!(until(1260.0), None);
        // A failure that is not a refusal is not pacing: once the plan's grace is over the
        // reading is stale, and inside it the plan alone counts, as before.
        for error in ["timeout", "network", "invalid_grant", "refresh-failed"] {
            write(&row(-1260, -900, -900, 840, error));
            assert_eq!(until(1260.0), None, "{error}");
            write(&row(-960, -60, -60, -30, error));
            assert_eq!(until(960.0), Some(60), "{error} inside the grace");
        }
        // A refusal whose wait is outside cswap's bounds leaves the plan in charge too.
        write(&row(-960, -60, -60, 4600, "http-429"));
        assert_eq!(until(960.0), Some(60));
        // A wait longer than cswap ever sets, an attempt before this reading, and a reading
        // older than cswap trusts after a refusal.
        write(&row(-1260, -900, -900, 3700, "http-429"));
        assert_eq!(until(1260.0), None);
        write(&row(-1260, -900, -1290, 840, "http-429"));
        assert_eq!(until(1260.0), None);
        write(&row(-7000, -6700, -300, 300, "http-429"));
        assert_eq!(until(7000.0), None);
        // A wait that ends before the plan leaves the plan in charge.
        write(&row(-1200, 600, -1100, -900, "http-429"));
        assert_eq!(until(1200.0), Some(720));
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn base64_reads_what_dotnet_reads() {
        assert_eq!(base64("").unwrap(), b"");
        assert_eq!(base64("Zg==").unwrap(), b"f");
        assert_eq!(base64("Zm8=").unwrap(), b"fo");
        assert_eq!(base64("Zm9v").unwrap(), b"foo");
        assert_eq!(base64("Zm9v\r\nYmFy").unwrap(), b"foobar");
        assert_eq!(base64("+/+/").unwrap(), [0xfb, 0xff, 0xbf]);
        for refused in ["Zg", "Zg=", "Z===", "Zg==Zm9v", "Zm9*", "=Zm9"] {
            assert!(base64(refused).is_none(), "{refused}");
        }
        assert_eq!(String::from_utf8(base64(STORED).unwrap()).unwrap(), SESSION);
    }

    #[test]
    fn a_mark_names_a_sign_in_without_holding_it() {
        let directory = scratch("mark");
        let path = directory.join("credential");
        assert_eq!(credential_mark(&path, false), "-");
        std::fs::write(&path, SESSION).unwrap();
        let mark = credential_mark(&path, false);
        assert_eq!(mark, format!("{}@10-06 12:00", &sha256::hash("fictional-refresh-token")[..12]));
        std::fs::write(&path, format!("\u{feff}{STORED}\r\n")).unwrap();
        assert_eq!(credential_mark(&path, true), mark);
        assert_eq!(credential_mark(&path, false), "?");
        for (text, said) in [
            ("{oh no", "?"),
            ("{}", "?"),
            (r#"{"claudeAiOauth":{"refreshToken":" "}}"#, "?"),
            (r#"{"claudeAiOauth":{"refreshToken":"fictional-refresh-token"}}"#, "@?"),
            (r#"{"claudeAiOauth":{"refreshToken":"fictional-refresh-token","expiresAt":"soon"}}"#, "@?"),
        ] {
            std::fs::write(&path, text).unwrap();
            assert!(credential_mark(&path, false).ends_with(said), "{text}");
        }
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[test]
    fn only_a_request_that_left_the_stored_sign_in_alone_is_unrenewed() {
        let before = "aaaaaaaaaaaa@10-05 06:00";
        assert!(ping_unrenewed(true, before, before, "cleared"));
        assert!(ping_unrenewed(true, before, before, "CLEAR-FAILED"));
        assert!(!ping_unrenewed(true, before, "bbbbbbbbbbbb@10-05 07:00", "cleared"));
        assert!(!ping_unrenewed(true, before, before, "absent"));
        assert!(!ping_unrenewed(false, before, before, "cleared"));
        for unread in ["-", "?"] {
            assert!(!ping_unrenewed(true, unread, unread, "cleared"));
        }
    }

    #[test]
    fn a_session_directory_is_named_as_cswap_names_it() {
        assert_eq!(slug_email("first.last+tag@example.test"), "first.last_tag_example.test");
        assert_eq!(slug_email("ü_n-1@example.test"), "__n-1_example.test");
    }

    fn stub(directory: &Path, status: i32) -> String {
        if cfg!(windows) {
            let path = directory.join("cswap-stub.cmd");
            std::fs::write(&path, format!("@echo off\r\necho %*>>\"%~dp0runs\"\r\nexit /b {status}\r\n")).unwrap();
            path.to_string_lossy().into_owned()
        } else {
            let path = directory.join("cswap-stub");
            std::fs::write(&path, format!("#!/bin/sh\necho \"$*\" >> \"$(dirname \"$0\")/runs\"\nexit {status}\n")).unwrap();
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
            }
            path.to_string_lossy().into_owned()
        }
    }

    #[test]
    fn a_request_is_one_run_and_leaves_one_stored_sign_in() {
        let directory = scratch("ping");
        let home = directory.join("home");
        let email = "pilot@example.test";
        let stored = stored_credential(&home, 2, email);
        let session = session_credential(&home, 2, email);
        std::fs::create_dir_all(stored.parent().unwrap()).unwrap();
        std::fs::create_dir_all(session.parent().unwrap()).unwrap();
        std::fs::write(&stored, STORED).unwrap();
        std::fs::write(&session, SESSION).unwrap();
        let ping = slot_ping(&stub(&directory, 0), &home, 2, email, &directory, "warm");
        assert!(ping.ok && ping.unrenewed);
        assert!(!session.exists() && stored.exists());
        let runs = std::fs::read_to_string(directory.join("runs")).unwrap();
        assert_eq!(runs.trim(), "run 2 -- --model haiku --strict-mcp-config -p .");
        let mark = format!("{}@10-06 12:00", &sha256::hash("fictional-refresh-token")[..12]);
        let audit = std::fs::read_to_string(directory.join("cred-audit.log")).unwrap();
        assert!(audit.trim_end().ends_with(&format!(" slot 2 kind=warm ok=True enc {mark} -> {mark} prof-before={mark} prof=cleared prof-after={mark}")), "{audit}");

        // A request that fails is not one that worked, and nothing is left to clear.
        let ping = slot_ping(&stub(&directory, 3), &home, 2, email, &directory, "probe");
        assert!(!ping.ok && !ping.unrenewed);
        let audit = std::fs::read_to_string(directory.join("cred-audit.log")).unwrap();
        assert_eq!(audit.lines().count(), 2);
        assert!(audit.trim_end().ends_with(&format!(" slot 2 kind=probe ok=False enc {mark} -> {mark} prof-before=- prof=absent prof-after=-")), "{audit}");
        let ping = slot_ping(&directory.join("no-such-program").to_string_lossy(), &home, 2, email, &directory, "probe");
        assert!(!ping.ok);

        // The audit keeps one earlier file and starts again.
        std::fs::write(directory.join("cred-audit.log"), "x".repeat(262_145)).unwrap();
        slot_ping(&stub(&directory, 0), &home, 2, email, &directory, "warm");
        assert_eq!(std::fs::metadata(directory.join("cred-audit.log.1")).unwrap().len(), 262_145);
        assert_eq!(std::fs::read_to_string(directory.join("cred-audit.log")).unwrap().lines().count(), 1);
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[test]
    fn cswap_is_found_where_the_shared_cases_say() {
        let cases = shared_rules("cswap").arr();
        assert!(cases.len() > 8);
        let mut wrong = Vec::new();
        for case in &cases {
            let field = |name: &str| case.g(name).ok().unwrap();
            let root = scratch("shared-cswap");
            for place in ["owned", "home", "path", "local", "roaming"] {
                std::fs::create_dir_all(root.join(place)).unwrap();
            }
            // Each staged cswap holds the name of its place, which is how the one found is told.
            for place in field("present").each() {
                let place = place.s().ok().unwrap();
                let file = match place.as_str() {
                    "owned" | "path" => root.join(&place).join(if cfg!(windows) { "cswap.exe" } else { "cswap" }),
                    _ => root.join(&place),
                };
                std::fs::create_dir_all(file.parent().unwrap()).unwrap();
                std::fs::write(&file, &place).unwrap();
                #[cfg(unix)]
                std::fs::set_permissions(&file, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
            }
            let places = Places {
                owned: Some(root.join("owned")),
                home: Some(root.join("home")),
                shared: root.join("shared").join("cswap"),
                path: Some(root.join("path").into_os_string()),
                extensions: None,
                local: Some(root.join("local")),
                roaming: Some(root.join("roaming")),
            };
            let named = field("named").s().ok().unwrap();
            let answer = match named.is_empty() {
                true => found_in(&places).map(|found| std::fs::read_to_string(found).unwrap()),
                false => resolve_executable(Some(&named)),
            };
            let expected = field("expected");
            let expected = if expected.is_null() { None } else { Some(expected.s().ok().unwrap()) };
            if answer != expected {
                wrong.push(format!("{}: expected {expected:?}, answered {answer:?}", field("name").s().ok().unwrap()));
            }
            std::fs::remove_dir_all(&root).unwrap();
        }
        assert!(wrong.is_empty(), "{} of {} cases differ:\n{}", wrong.len(), cases.len(), wrong.join("\n"));
        assert!(shared_rules("readTimeoutMs").eq_i(READ_TIMEOUT_MS as i32).ok().unwrap());
    }

    #[test]
    fn the_named_cswap_is_the_one_used() {
        assert_eq!(resolve_executable(Some("C:/fictional/cswap.exe")).as_deref(), Some("C:/fictional/cswap.exe"));
        let directory = scratch("python");
        for name in ["Python39", "Python312", "Other"] {
            std::fs::create_dir_all(directory.join(name).join("Scripts")).unwrap();
            std::fs::write(directory.join(name).join("Scripts").join("cswap.exe"), "").unwrap();
        }
        // The newest by name, as the PowerShell sort had it: 39 sorts after 312.
        assert_eq!(beside_python(directory.clone()), Some(directory.join("Python39").join("Scripts").join("cswap.exe")));
        assert_eq!(beside_python(directory.join("none")), None);
        std::fs::remove_dir_all(&directory).unwrap();
    }
}
