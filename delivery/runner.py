"""Local Delivery protocol 1. Standard library only; no application imports.

An installed bootstrap invokes the runner from its immutable release. A candidate
cannot replace this process's source. Production selection is one atomic JSON
pointer; persistent application state is never copied or restored by this runner.
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile
from datetime import datetime, timezone

PROTOCOL = 1
SHA = re.compile(r"[0-9a-f]{40}")
REPO = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
NO_WINDOW = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0


class DeliveryError(Exception):
    pass


class Deferred(DeliveryError):
    pass


def now():
    return datetime.now(timezone.utc).isoformat()


def read(path, default=None):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return default


def write(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + "." + os.urandom(8).hex() + ".tmp")
    try:
        with tmp.open("x", encoding="utf-8", newline="\n") as stream:
            json.dump(value, stream, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _system_link(node):
    """A root-owned link in a root-owned directory that no one else can write.

    macOS reaches /tmp, /var and /etc through exactly such links. Only an
    administrator can repoint them, so they cannot redirect an installation the
    way a user-placed link could. Windows has no equivalent and trusts none."""
    if os.name == "nt":
        return False
    try:
        link, parent = node.lstat(), node.parent.lstat()
    except OSError:
        return False
    return link.st_uid == 0 and parent.st_uid == 0 and not parent.st_mode & 0o022


def safe_root(path):
    p = Path(path).absolute()
    if not p.is_absolute() or p == Path(p.anchor):
        raise DeliveryError("An absolute non-root installation path is required")
    for node in (p, *p.parents):
        if not node.exists():
            continue
        reparse = getattr(node.lstat(), "st_file_attributes", 0) & 1024
        if reparse or (node.is_symlink() and not _system_link(node)):
            raise DeliveryError("Installation paths cannot traverse links")
    return p


@contextlib.contextmanager
def lock(path, wait=0):
    """Windows sharing exclusion also interoperates with .NET File.Open."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + wait
    if os.name == "nt":
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateFileW.argtypes = [ctypes.c_wchar_p, ctypes.c_ulong, ctypes.c_ulong,
                                      ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_void_p]
        kernel.CreateFileW.restype = ctypes.c_void_p
        kernel.CloseHandle.argtypes = [ctypes.c_void_p]
        while True:
            handle = kernel.CreateFileW(str(path), 0xC0000000, 0, None, 4, 0x80, None)
            if handle != ctypes.c_void_p(-1).value:
                break
            error = ctypes.get_last_error()
            if error not in (32, 33):
                raise DeliveryError("Cannot acquire installation lock (Windows error %d)" % error)
            if time.monotonic() >= deadline:
                raise Deferred("Application is busy; update will retry")
            time.sleep(.2)
        try:
            yield
        finally:
            kernel.CloseHandle(handle)
    else:
        import fcntl
        with path.open("a+b") as stream:
            while True:
                try:
                    fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise Deferred("Application is busy; update will retry")
                    time.sleep(.2)
            try:
                yield
            finally:
                fcntl.flock(stream, fcntl.LOCK_UN)


# The one line of adapter output allowed into the status feed: the adapter's own
# refusal, as its last stderr line. Without it a refusal read only "Command failed:
# powershell.exe" (an update once stalled three days on that). Bounded
# printable ASCII with a known kind; any other line still never leaves the child.
ADAPTER_REASON = re.compile(r"delivery-(deferred|error): ([ -~]{1,240})")


def child_environment():
    """This process's environment for a child, less PSModulePath.

    PowerShell 7 lists its own module folders first in PSModulePath, and a Windows
    PowerShell 5.1 child that inherits them finds 7's Microsoft.PowerShell.Utility first,
    cannot load it and loses commands such as Get-FileHash: `hotpl8 delivery` typed in a
    PowerShell 7 window failed. Without the variable each PowerShell builds its own default.
    """
    return {key: value for key, value in os.environ.items() if key.upper() != "PSMODULEPATH"}


def run(args, timeout=120, reasons=False):
    try:
        result = subprocess.run([str(x) for x in args], capture_output=True, timeout=timeout,
                                env=child_environment(), creationflags=NO_WINDOW)
    except subprocess.TimeoutExpired:
        raise Deferred("Command timed out; update will retry") from None
    if result.returncode:
        if reasons:
            lines = (result.stderr or b"").decode("utf-8", "replace").strip().splitlines()
            match = ADAPTER_REASON.fullmatch(lines[-1].strip()) if lines else None
            if match:
                raise (Deferred if match[1] == "deferred" else DeliveryError)(match[2])
        # Subprocess output may include private paths/account data. Keep it out of
        # the status feed. Operators can run their own diagnostics explicitly.
        raise DeliveryError("Command failed: " + Path(str(args[0])).name)
    return result.stdout


def find_program(name):
    """Where PATH has a program, as a whole path, or None.

    On Windows shutil.which and the system's own search try the current directory before
    PATH, so a file called gh in a folder someone works in would be the one found. This
    search never looks there, and it passes over PATH entries that are not whole paths.
    """
    extensions = [e for e in os.environ.get("PATHEXT", ".COM;.EXE;.BAT;.CMD").split(os.pathsep) if e] if os.name == "nt" else [""]
    for folder in os.environ.get("PATH", "").split(os.pathsep):
        folder = folder.strip('"')
        if not folder or not Path(folder).is_absolute():
            continue
        for extension in extensions:
            candidate = Path(folder) / (name + extension)
            if candidate.is_file() and (os.name == "nt" or os.access(candidate, os.X_OK)):
                return str(candidate)
    return None


def program(value, name):
    """A program the registration names, as a whole path.

    A registration written before this check may hold a bare or relative name. That is
    looked up again by its name, never started as it stands.
    """
    if value and Path(value).is_absolute():
        return str(value)
    found = find_program(name)
    if not found:
        raise DeliveryError("Registered program was not found: " + name)
    return found


class GitHub:
    def __init__(self, repo, executable="gh"):
        if not REPO.fullmatch(repo):
            raise DeliveryError("Invalid repository")
        self.repo, self.executable = repo, executable

    def api(self, endpoint):
        return json.loads(run([self.executable, "api", "repos/" + self.repo + "/" + endpoint], 45))

    def main(self):
        sha = self.api("commits/main")["sha"]
        if not SHA.fullmatch(sha):
            raise DeliveryError("Invalid main revision")
        return sha

    def candidate(self, sha, config):
        try:
            release = self.api("releases/tags/main-" + sha)
        except DeliveryError:
            raise Deferred("Main has no available passing release (or GitHub is unavailable)") from None
        if release.get("draft") or release.get("tag_name") != "main-" + sha:
            raise DeliveryError("Invalid main release identity")
        if self.api("commits/main-" + sha).get("sha") != sha:
            raise DeliveryError("Release tag does not identify the selected commit")
        runs = self.api("actions/workflows/" + config["workflow"] + "/runs?head_sha=" + sha + "&event=push&per_page=30")
        eligible = [r for r in runs.get("workflow_runs", [])
                    if r.get("head_sha") == sha and r.get("head_branch") == "main"
                    and r.get("event") == "push" and r.get("status") == "completed"
                    and r.get("conclusion") == "success"
                    and r.get("head_repository", {}).get("full_name", "").lower() == self.repo.lower()]
        if not eligible:
            raise Deferred("Main release workflow has not completed successfully")
        assets = [a for a in release.get("assets", []) if a.get("name") == config["asset"]]
        if len(assets) != 1 or not re.fullmatch(r"sha256:[a-f0-9]{64}", assets[0].get("digest") or ""):
            raise DeliveryError("Release must contain one asset with an authenticated SHA256 digest")
        if assets[0].get("size", 0) > 250_000_000:
            raise DeliveryError("Release download exceeds size limit")
        return {"sha": sha, "assetId": assets[0]["id"], "digest": assets[0]["digest"][7:],
                "runId": eligible[0]["id"], "releaseId": release["id"]}

    def is_forward(self, previous, candidate):
        return self.api("compare/" + previous + "..." + candidate).get("status") in ("ahead", "identical")

    def download(self, candidate, path):
        # gh handles the authenticated asset redirect without putting tokens in
        # command lines or forwarding our own Authorization header to a CDN.
        with Path(path).open("wb") as stream:
            result = subprocess.run([self.executable, "api", "repos/" + self.repo + "/releases/assets/" + str(candidate["assetId"]),
                                     "-H", "Accept: application/octet-stream"], stdout=stream,
                                    stderr=subprocess.PIPE, timeout=180, creationflags=NO_WINDOW)
        if result.returncode:
            raise Deferred("Package download failed")
        if digest(path) != candidate["digest"]:
            raise DeliveryError("Package SHA256 mismatch")

    def attest(self, archive, sha, workflow):
        run([self.executable, "attestation", "verify", archive, "--repo", self.repo,
             "--signer-workflow", self.repo + "/.github/workflows/" + workflow,
             "--source-digest", sha, "--source-ref", "refs/heads/main", "--deny-self-hosted-runners"], 120)


def validate_manifest_identity(manifest, config, sha):
    platform = config.get("platform", "windows")
    if (platform not in ("windows", "macos")
            or manifest.get("protocol") != PROTOCOL or manifest.get("product") != config["product"]
            or manifest.get("repository") != config["repository"] or manifest.get("sha") != sha
            or manifest.get("platform") != platform
            or manifest.get("stateCompatibility") != config["stateCompatibility"]):
        raise DeliveryError("Incompatible or incorrectly identified release")


def unpack(archive, destination, config, sha):
    """Validate the complete archive BEFORE extracting or executing any code."""
    with zipfile.ZipFile(archive) as z:
        infos = z.infolist()
        if len(infos) > 5000 or sum(i.file_size for i in infos) > 250_000_000:
            raise DeliveryError("Package exceeds extraction limits")
        seen = set()
        for item in infos:
            name = item.filename
            parts = PurePosixPath(name).parts
            if (not re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", name)
                    or any(x in (".", "..") or x.endswith((".", " ")) for x in parts)
                    or any(re.fullmatch(r"(?i)(con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\..*)?", x) for x in parts)
                    or name.lower() in seen or stat.S_ISLNK(item.external_attr >> 16)):
                raise DeliveryError("Unsafe or duplicate archive path")
            seen.add(name.lower())
        try:
            manifest = json.loads(z.read("delivery-manifest.json"))
        except (KeyError, ValueError):
            raise DeliveryError("Missing delivery manifest") from None
        validate_manifest_identity(manifest, config, sha)
        hashes = manifest.get("files", {})
        if set(hashes) != {i.filename for i in infos} - {"delivery-manifest.json"}:
            raise DeliveryError("Release file inventory mismatch")
        for name, expected in hashes.items():
            if hashlib.sha256(z.read(name)).hexdigest() != expected:
                raise DeliveryError("Release file checksum mismatch")
        if config["adapter"] not in hashes:
            raise DeliveryError("Missing application adapter")
        z.extractall(destination)
    return manifest


def invoke_adapter(config, release, operation, root):
    if config.get("platform") == "macos" and config["adapter"].endswith(".py"):
        return run([config["python"], Path(release) / config["adapter"], operation,
                    "--install", root, "--release", release], config.get("adapterTimeout", 120), reasons=True)
    ps = config.get("powershell") or str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
    return run([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
         Path(release) / config["adapter"], "-Operation", operation,
         "-InstallDirectory", root, "-ReleaseDirectory", release,
         "-StateDirectory", config["stateDirectory"]], config.get("adapterTimeout", 120), reasons=True)


@contextlib.contextmanager
def drained(root, config):
    with contextlib.ExitStack() as stack:
        stack.enter_context(lock(root / "runtime.lock", config.get("drainSeconds", 30)))
        for path in config.get("writerLocks", []):
            stack.enter_context(lock(path, config.get("drainSeconds", 30)))
        yield


ACTIVATION_ATTEMPTS = 3


def reject(root, sha, reason):
    """Count one failed activation of sha in rejected.json.

    An activation cut off by a restart, a sleep or the scheduler's time limit, or one whose
    health check met a busy machine, usually succeeds the next time, so update tries the
    same revision again until it has failed ACTIVATION_ATTEMPTS times in a row; only then is
    it held back until main moves. A record from before attempts were counted is one.
    """
    prior = read(root / "rejected.json", {})
    attempts = int(prior.get("attempts", 1)) + 1 if prior.get("sha") == sha else 1
    write(root / "rejected.json", {"sha": sha, "at": now(), "reason": reason, "attempts": attempts})


def recover(root, config, adapter=invoke_adapter):
    txn = read(root / "transaction.json")
    if not txn:
        return False
    # An interrupted activation is never silently declared healthy. Restore the
    # prior pointer, keeping all state written since deployment and both releases.
    previous = txn.get("previous")
    if previous:
        with drained(root, config):
            # State survives deployments. An older release must prove it can
            # still read that state before it becomes the selected reader.
            adapter(config, root / previous["release"], "preflight", root)
            write(root / "current.json", previous)
            adapter(config, root / previous["release"], "recover", root)
    elif read(root / "current.json"):
        raise DeliveryError("Interrupted first activation requires operator recovery")
    reject(root, txn["candidate"]["sha"], "Interrupted activation")
    (root / "transaction.json").unlink()
    return True


KEEP_RELEASES = 3
PREVIEW_DAYS = 14


def prune(root, config, adapter=invoke_adapter):
    """Remove releases and previews nothing needs. Returns an error name or None; never raises.

    Kept: the current, previous and rejected releases and the newest others. The adapter
    names every folder a running process still uses; when it cannot tell, nothing is
    removed. A release is first renamed aside, so it is either whole or gone: on Windows the
    rename fails while any file in it is open, and that release is kept for the next update.
    """
    try:
        current = read(root / "current.json", {})
        release = root / current["release"]
        used = json.loads(adapter(config, release, "inuse", root) or b"{}")
        if used.get("refuse") or not isinstance(used.get("paths"), list):
            return "InUseUnknown"
        used = {os.path.normcase(os.path.abspath(p)) for p in used["paths"] if isinstance(p, str)}
        held = lambda path: os.path.normcase(os.path.abspath(path)) in used
        releases = root / "releases"
        for leftover in releases.glob(".prune-*"):
            shutil.rmtree(leftover, ignore_errors=True)
        keep = {current.get("sha"), read(root / "previous.json", {}).get("sha"), read(root / "rejected.json", {}).get("sha")}
        others = sorted((d for d in releases.iterdir() if d.is_dir() and SHA.fullmatch(d.name) and d.name not in keep),
                        key=lambda d: d.stat().st_mtime, reverse=True)
        for old in others[KEEP_RELEASES:]:
            if held(old):
                continue
            aside = releases / (".prune-" + old.name + "-" + os.urandom(8).hex())
            try:
                os.rename(old, aside)
            except OSError:
                continue
            shutil.rmtree(aside, ignore_errors=True)
        cutoff = time.time() - PREVIEW_DAYS * 86400
        for pr in (root / "previews").glob("pr-*"):
            for old in pr.iterdir():
                if old.is_dir() and SHA.fullmatch(old.name) and old.stat().st_mtime < cutoff and not held(old):
                    shutil.rmtree(old, ignore_errors=True)
            with contextlib.suppress(OSError):
                pr.rmdir()
        # Main releases unpacked as observe baselines, and any an interrupted unpack left.
        for old in (root / "previews").glob("*baseline-*"):
            if old.is_dir() and old.stat().st_mtime < cutoff and not held(old):
                shutil.rmtree(old, ignore_errors=True)
        return None
    except Exception as error:
        return type(error).__name__


def update(root, github=None, adapter=invoke_adapter):
    root = safe_root(root)
    config = read(root / "delivery.json")
    if not config or config.get("protocol") != PROTOCOL or config.get("channel") != "main":
        raise DeliveryError("Installation is not registered for main delivery")
    if not re.fullmatch(r"[a-z][a-z0-9-]*", config.get("product", "")):
        raise DeliveryError("Invalid product")
    github = github or GitHub(config["repository"], program(config.get("gh"), "gh"))
    with lock(root / "update.lock"):
        status = read(root / "delivery-status.json", {})
        status.update(lastCheck=now(), channel="main")
        candidate = None
        try:
            if recover(root, config, adapter):
                # The next wake, five minutes on, tries the revision again (see reject).
                raise Deferred("An activation was interrupted and rolled back; the next update tries again")
            current = read(root / "current.json")
            sha = github.main()
            status.update(desiredSha=sha, installedSha=current.get("sha") if current else None)
            if current and current["sha"] == sha:
                # Existing enrollments can gain components without a new main
                # commit. Product readiness must still cover those components.
                if config.get("componentHealth"):
                    adapter(config, root / current["release"], "health", root)
                status.update(state="current", reason=None)
                return status
            if current and not github.is_forward(current["sha"], sha):
                raise Deferred("Main history was rewritten; automatic downgrade or divergence is not permitted")
            rejected = read(root / "rejected.json", {})
            if rejected.get("sha") == sha and int(rejected.get("attempts", 1)) >= ACTIVATION_ATTEMPTS:
                raise Deferred("This revision failed activation %d times (%s); awaiting a newer main revision"
                               % (int(rejected["attempts"]), rejected.get("reason") or "no reason recorded"))
            candidate = github.candidate(sha, config)
            releases = root / "releases"
            releases.mkdir(exist_ok=True)
            destination = safe_root(releases / sha)
            # Never trust an existing directory by name alone. A previous fully
            # verified extraction has a digest receipt outside its signed files.
            receipt = read(root / "receipts" / (sha + ".json"))
            if destination.exists():
                if not receipt or receipt.get("digest") != candidate["digest"]:
                    raise DeliveryError("Existing candidate has no matching verified receipt")
                if digest(destination / "delivery-manifest.json") != receipt.get("manifestDigest"):
                    raise DeliveryError("Previously staged manifest was modified")
                manifest = read(destination / "delivery-manifest.json")
                validate_manifest_identity(manifest, config, sha)
                for name, expected in manifest["files"].items():
                    if digest(destination / name) != expected:
                        raise DeliveryError("Previously staged release was modified")
            else:
                with tempfile.TemporaryDirectory(prefix="download-", dir=root) as temporary:
                    temporary = Path(temporary)
                    archive = temporary / "package.zip"
                    github.download(candidate, archive)
                    if config.get("attestation"):
                        github.attest(archive, sha, config["workflow"])
                    stage = temporary / "release"
                    unpack(archive, stage, config, sha)
                    adapter(config, stage, "preflight", root)
                    os.replace(stage, destination)
                    candidate["manifestDigest"] = digest(destination / "delivery-manifest.json")
                    write(root / "receipts" / (sha + ".json"), candidate)
            adapter(config, destination, "preflight", root)
            if github.main() != sha:
                raise Deferred("Main advanced while staging; update will retry the newer revision")
            pointer = {"protocol": PROTOCOL, "sha": sha, "release": "releases/" + sha, "activatedAt": now()}
            with drained(root, config):
                write(root / "transaction.json", {"previous": current, "candidate": pointer, "at": now()})
                try:
                    adapter(config, destination, "drain", root)
                    write(root / "current.json", pointer)
                    adapter(config, destination, "activate", root)
                    adapter(config, destination, "health", root)
                except Exception as error:
                    if current:
                        # Activation may have advanced a state schema. Preserve
                        # the candidate pointer and transaction if rollback is
                        # incompatible, so recovery cannot select a bad reader.
                        adapter(config, root / current["release"], "preflight", root)
                        write(root / "current.json", current)
                        adapter(config, root / current["release"], "recover", root)
                    reject(root, sha, "Activation failed: "
                           + (str(error) if isinstance(error, DeliveryError) else type(error).__name__))
                    # A first activation that failed before its pointer was written left
                    # nothing to recover: dropping the transaction keeps the next update
                    # from counting the same failure again as an interruption.
                    if current or not (root / "current.json").exists():
                        (root / "transaction.json").unlink()
                    raise
                if current:
                    write(root / "previous.json", current)
                (root / "transaction.json").unlink()
                if read(root / "rejected.json", {}).get("sha") == sha:
                    (root / "rejected.json").unlink()
            status.update(state="current", reason=None, installedSha=sha, lastUpdate=now(),
                          pruneError=prune(root, config, adapter))
            return status
        except Deferred as error:
            status.update(state="pending", reason=str(error))
            return status
        except Exception as error:
            status.update(state="error", reason=str(error) if isinstance(error, DeliveryError) else type(error).__name__)
            return status
        finally:
            # The pointer is the actual installed state, including after recovery.
            current = read(root / "current.json", {})
            status["installedSha"] = current.get("sha")
            write(root / "delivery-status.json", status)


def preview_revision(config, number, gh, pr=None):
    pr = pr or gh.api("pulls/" + str(number))
    sha = pr["head"]["sha"]
    if not SHA.fullmatch(sha):
        raise DeliveryError("Invalid PR revision")
    runs = gh.api("actions/workflows/" + config["previewWorkflow"] + "/runs?event=pull_request&per_page=100")
    def belongs_to_pr(run):
        if any(p.get("number") == number for p in run.get("pull_requests", [])):
            return True
        # GitHub can clear the run's PR association after merge. Retained inert
        # renders remain attributable through the exact head repository, branch
        # and SHA from the merged PR. Never infer this from branch name alone.
        head = pr.get("head", {})
        repository_id = head.get("repo", {}).get("id")
        return (pr.get("merged") is True and not run.get("pull_requests")
                and repository_id is not None
                and run.get("head_repository", {}).get("id") == repository_id
                and run.get("head_branch") == head.get("ref"))
    matches = [r for r in runs.get("workflow_runs", []) if r.get("conclusion") == "success"
               and r.get("event") == "pull_request" and r.get("status") == "completed"
               and r.get("head_sha") == sha and belongs_to_pr(r)]
    if not matches:
        raise Deferred("No completed preview for this PR revision yet")
    return sha, matches[0]

def preview(root, number, gh=None):
    root = safe_root(root)
    config = read(root / "delivery.json")
    gh = gh or GitHub(config["repository"], program(config.get("gh"), "gh"))
    sha, workflow = preview_revision(config, number, gh)
    target = root / "previews" / ("pr-" + str(number)) / sha
    artifacts = gh.api("actions/runs/" + str(workflow["id"]) + "/artifacts")
    artifacts = [a for a in artifacts.get("artifacts", []) if a.get("name") == "preview-images" and not a.get("expired")]
    if len(artifacts) != 1:
        raise Deferred("Preview images are missing or expired; rerun the PR workflow")
    images = []
    with tempfile.TemporaryDirectory(prefix="preview-", dir=root) as temporary:
        archive = Path(temporary) / "images.zip"
        with archive.open("wb") as output:
            result = subprocess.run([gh.executable, "api", "repos/" + gh.repo + "/actions/artifacts/" + str(artifacts[0]["id"]) + "/zip"],
                                    stdout=output, stderr=subprocess.PIPE, timeout=120, creationflags=NO_WINDOW)
        if result.returncode:
            raise Deferred("Preview download failed")
        with zipfile.ZipFile(archive) as z:
            infos = z.infolist()
            if len(infos) > 100 or sum(i.file_size for i in infos) > 50_000_000:
                raise DeliveryError("Preview exceeds extraction limits")
            seen = set()
            for item in infos:
                if (not re.fullmatch(r"[A-Za-z0-9_-]+\.png", item.filename)
                        or item.filename.lower() in seen or stat.S_ISLNK(item.external_attr >> 16)
                        or z.read(item)[:8] != b"\x89PNG\r\n\x1a\n"):
                    raise DeliveryError("Preview artifact contains unsafe or non-image content")
                seen.add(item.filename.lower())
            target.mkdir(parents=True, exist_ok=True)
            for item in infos:
                path = target / item.filename
                path.write_bytes(z.read(item))
                images.append(str(path))
    info = {"pr": number, "sha": sha, "mode": "CI-rendered fictional data", "images": images}
    write(target / "preview.json", info)
    return info


def main():
    # Keep adapter errors in the same class family when invoked as a script.
    sys.modules.setdefault("runner", sys.modules[__name__])
    parser = argparse.ArgumentParser(description="Local Delivery: tested main updates and PR previews")
    parser.add_argument("--install", required=True)
    parser.add_argument("command", choices=["update", "status", "preview", "job", "run"])
    parser.add_argument("arguments", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    root = safe_root(args.install)
    try:
        if args.command in ("job", "run"):
            config = read(root / "delivery.json", {})
            if config.get("platform") != "macos":
                raise DeliveryError("Native command requires a Mac enrollment")
            import importlib.util
            spec = importlib.util.spec_from_file_location("hotpl8_macos", Path(__file__).with_name("macos.py"))
            native = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(native)
            return native.dispatch(root, args.command, args.arguments)
        if args.command != "preview" and args.arguments:
            raise DeliveryError("Unexpected command arguments")
        if args.command == "update":
            result = update(root)
        elif args.command == "status":
            result = {"delivery": read(root / "delivery-status.json", {}), "installed": read(root / "current.json", {}),
                      "previous": read(root / "previous.json", {})}
            config = read(root / "delivery.json", {})
            if config.get("product") == "hotpl8":
                collector = read(Path(config["stateDirectory"]) / "collector.json", {})
                result["running"] = {"collectorSha": collector.get("runningSha"), "completedAt": collector.get("completedAt"),
                                     "collectorStatus": collector.get("status")}
                current = result["installed"]
                if current and (root / current["release"] / "src/t3-delivery.ps1").is_file():
                    result["components"] = json.loads(invoke_adapter(config, root / current["release"], "components", root))
        else:
            if not args.arguments or not args.arguments[0].isdigit() or int(args.arguments[0]) < 1:
                raise DeliveryError("Specify a positive PR number")
            if len(args.arguments) >= 3 and args.arguments[1] == "--trust-revision":
                # bootstrap.py uses runpy; its sys.path points at the install
                # root, not this immutable release's delivery directory.
                import importlib.util
                spec = importlib.util.spec_from_file_location("hotpl8_live_preview", Path(__file__).with_name("live_preview.py"))
                candidate_preview = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(candidate_preview)
                if len(args.arguments) == 3:
                    return candidate_preview.launch(root, int(args.arguments[0]), args.arguments[2])
                options = args.arguments[3:]
                if (len(options) % 2 or options[0] != "--observe" or len(set(options[::2])) != len(options[::2])
                        or not set(options[::2]) <= {"--observe", "--report", "--baseline"}):
                    raise DeliveryError("Use preview NUMBER --trust-revision FULL_SHA --observe SCENARIO"
                                        " [--report DIRECTORY] [--baseline FULL_SHA]")
                options = dict(zip(options[::2], options[1::2]))
                try:
                    return candidate_preview.observe(root, int(args.arguments[0]), args.arguments[2], options["--observe"],
                                                     options.get("--report"), options.get("--baseline"))
                except Deferred as error:
                    # Not yet observable (no package, a moved head): an agent retries later; not a FAIL.
                    print(json.dumps({"state": "blocked", "reason": str(error)}))
                    return candidate_preview.BLOCKED
            if len(args.arguments) != 1:
                raise DeliveryError("Use preview NUMBER [--trust-revision FULL_SHA [--observe SCENARIO]]")
            result = preview(root, int(args.arguments[0]))
        print(json.dumps(result, indent=2))
        return 1 if result.get("state") == "error" else 0
    except (DeliveryError, OSError, ValueError) as error:
        print(json.dumps({"state": "error", "reason": str(error) if isinstance(error, DeliveryError) else type(error).__name__}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
