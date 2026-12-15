"""Offline behavioral tests. All GitHub and product actions are fake."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
import os
import subprocess
import time
import uuid
import ctypes
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "delivery"))
import runner as d
from package import package


def product_files(source):
    """What a Windows release archive holds: the shared files and the compiled reader."""
    listed = d.read(source / "release-files.json")
    return [*listed["files"], *listed["platformFiles"]["windows"]]

A, B, C = "a" * 40, "b" * 40, "c" * 40


class FakeGitHub:
    def __init__(self, archive):
        self.archive = archive
        self.sha = B
        self.fail = False
        self.downloads = 0

    def main(self):
        return self.sha

    def candidate(self, sha, config):
        if self.fail:
            raise d.Deferred("CI has not passed")
        return {"sha": sha, "digest": d.digest(self.archive)}

    def is_forward(self, previous, candidate):
        return True

    def download(self, candidate, destination):
        self.downloads += 1
        shutil.copyfile(self.archive, destination)

    def attest(self, *args):
        pass


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "install with spaces"
        self.root.mkdir()
        self.state = Path(self.tmp.name) / "state"
        self.state.mkdir()
        (self.state / "ledger.json").write_text('{"request":42}')
        self.config = {"protocol": 1, "channel": "main", "product": "hotpl8", "repository": "example/hotpl8",
                       "workflow": "ci.yml", "asset": "hotpl8-main.zip", "stateCompatibility": 1,
                       "adapter": "adapter.ps1", "stateDirectory": str(self.state), "drainSeconds": 0,
                       "writerLocks": [str(self.state / "tick.lock")]}
        d.write(self.root / "delivery.json", self.config)
        self.previous = {"sha": A, "release": "releases/" + A}
        d.write(self.root / "current.json", self.previous)
        self.source = Path(self.tmp.name) / "source.zip"
        with zipfile.ZipFile(self.source, "w") as z:
            z.writestr("adapter.ps1", "# fake adapter")
            z.writestr("data.json", "{}")
        self.archive = Path(self.tmp.name) / "package.zip"
        package(self.source, self.archive, "hotpl8", "example/hotpl8", B)
        self.github = FakeGitHub(self.archive)
        self.calls = []

    def tearDown(self):
        self.tmp.cleanup()

    def adapter(self, config, release, operation, root):
        self.calls.append(operation)

    def update(self):
        return d.update(self.root, self.github, self.adapter)

    def test_success_preserves_state_and_previous(self):
        result = self.update()
        self.assertEqual(result["state"], "current")
        self.assertEqual(d.read(self.root / "current.json")["sha"], B)
        self.assertEqual(d.read(self.root / "previous.json"), self.previous)
        self.assertEqual((self.state / "ledger.json").read_text(), '{"request":42}')
        self.assertIn("health", self.calls)
        self.assertFalse((self.root / "transaction.json").exists())

    def test_macos_enrollment_rejects_windows_package_before_adapter(self):
        self.config["platform"] = "macos"
        d.write(self.root / "delivery.json", self.config)
        result = self.update()
        self.assertEqual(result["state"], "error")
        self.assertEqual(self.calls, [])
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)

    def test_windows_enrollment_rejects_macos_package_before_adapter(self):
        package(self.source, self.archive, "hotpl8", "example/hotpl8", B, "macos")
        result = self.update()
        self.assertEqual(result["state"], "error")
        self.assertEqual(self.calls, [])
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)

    def test_macos_package_updates_and_retains_rollback(self):
        self.config["platform"] = "macos"
        d.write(self.root / "delivery.json", self.config)
        package(self.source, self.archive, "hotpl8", "example/hotpl8", B, "macos")
        self.test_success_preserves_state_and_previous()

    def test_cached_windows_release_cannot_bypass_macos_identity_check(self):
        self.assertEqual(self.update()["state"], "current")
        d.write(self.root / "current.json", self.previous)
        self.config["platform"] = "macos"
        d.write(self.root / "delivery.json", self.config)
        self.calls.clear()
        result = self.update()
        self.assertEqual(result["state"], "error")
        self.assertEqual(self.calls, [])
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)

    def test_noop_does_not_download_or_restart(self):
        self.github.sha = A
        self.assertEqual(self.update()["state"], "current")
        self.assertEqual(self.calls, [])
        self.assertEqual(self.github.downloads, 0)

    def test_current_release_rechecks_enrolled_component_health(self):
        self.github.sha = A
        d.write(self.root / "delivery.json", {**self.config, "componentHealth": True})
        self.assertEqual(self.update()["state"], "current")
        self.assertEqual(self.calls, ["health"])
        def unhealthy(*args):
            raise d.DeliveryError("Missing component")
        self.assertEqual(d.update(self.root, self.github, unhealthy)["state"], "error")
        self.assertEqual(self.github.downloads, 0)

    def t3_fixture(self):
        """Real adapter/launcher/bootstrap; fake bridge does no provider work."""
        # Hosted Windows runners often expose TEMP through an 8.3 alias. The
        # PowerShell directory provider expands it; persisted paths may not.
        short_path = ctypes.windll.kernel32.GetShortPathNameW
        short_path.argtypes = [ctypes.c_wchar_p, ctypes.c_wchar_p, ctypes.c_uint32]
        short_path.restype = ctypes.c_uint32
        buffer = ctypes.create_unicode_buffer(32768)
        if short_path(str(self.root), buffer, len(buffer)):
            self.root = Path(buffer.value)
        source = Path(__file__).resolve().parents[1]
        self.config["adapter"] = "delivery/hotpl8-adapter.ps1"
        d.write(self.root / "delivery.json", self.config)
        d.write(self.root / "installation.json", {"product": "hotpl8", "id": "012345abcdef", "version": "fixture", "stateDirectory": str(self.state)})
        self.previous["protocol"] = 1
        d.write(self.root / "current.json", self.previous)
        shutil.copyfile(source / "policy.example.json", self.state / "policy.json")
        self.t3 = self.root / "integrations" / "t3-codex"
        self.t3.mkdir(parents=True)
        self.launcher = self.t3 / "hotpl8-codex.exe"
        self.ps = str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
        # Input paths are fixture-owned; the PowerShell script uses parameters.
        compile_script = Path(self.tmp.name) / "compile.ps1"
        compile_script.write_text("param($Source,$Target)\nAdd-Type -TypeDefinition ([IO.File]::ReadAllText($Source)) -ReferencedAssemblies System.Web.Extensions -OutputAssembly $Target -OutputType ConsoleApplication\n")
        d.run([self.ps, "-NoProfile", "-File", compile_script, source / "src/t3-launcher.cs", self.launcher])
        self.bridge = """import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
const sha = JSON.parse(readFileSync(new URL('../build-info.json', import.meta.url))).sha;
export async function main(config, args) {
  if (args[0] === '--version') { process.stdout.write(sha+'\\n'); return; }
  process.stdout.write(sha+'\\n');
  const lines=createInterface({input:process.stdin});
  for await(const line of lines) { if(line==='quit') break; process.stdout.write(sha+'\\n'); }
  lines.close(); process.stdin.destroy();
}
"""
        self.make_t3_package(A)
        old = self.root / "releases" / A
        d.unpack(self.archive, old, self.config, A)
        d.write(self.root / "receipts" / (A + ".json"), {"manifestDigest": d.digest(old / "delivery-manifest.json")})
        self.make_t3_package(B)
        self.shared = Path(self.tmp.name) / "shared"
        self.shared.mkdir()
        (self.shared / "auth.json").write_text('synthetic-auth-sentinel')
        self.settings_path = Path(self.tmp.name) / "settings.json"
        instance = {"driver": "codex", "config": {"binaryPath": str(self.launcher)}}
        d.write(self.settings_path, {"providerInstances": {"hotpl8-codex": instance}})
        d.write(self.t3 / "receipt.json", {"settingsPath": str(self.settings_path), "targetProviderId": "hotpl8-codex", "installedInstance": instance, "sourceCommit": A})
        self.bridge_config = self.t3 / "bridge-config.json"
        d.write(self.bridge_config, {"schemaVersion": 1, "node": shutil.which("node"), "codex": sys.executable,
                                    "powershell": self.ps, "script": str(old / "src/t3-codex.mjs"),
                                    "stateDirectory": str(self.state), "sharedHome": str(self.shared)})

    def make_t3_package(self, sha, broken=False):
        source = Path(__file__).resolve().parents[1]
        with zipfile.ZipFile(self.source, "w") as z:
            for name in product_files(source):
                if name == "src/t3-codex.mjs":
                    z.writestr(name, "not valid javascript {" if broken else self.bridge)
                elif name == "src/t3-launcher.cs" and sha == A:
                    # Existing archive installation vs Windows checkout packaging.
                    z.writestr(name, (source / name).read_bytes().replace(b"\r\n", b"\n"))
                elif name == "delivery/hotpl8-adapter.ps1" and sha == A:
                    # Prove recovery by a predecessor that has NO T3 migration.
                    z.writestr(name, "param($Operation,$InstallDirectory,$ReleaseDirectory,$StateDirectory)\n")
                else:
                    z.write(source / name, name)
        package(self.source, self.archive, "hotpl8", "example/hotpl8", sha)

    def t3_probe(self):
        return d.run([self.launcher, "--version"]).decode().strip()

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_real_upgrade_preserves_active_process_and_reports_versions(self):
        self.t3_fixture()
        # Convert A using the real migration so its live process has a receipt.
        source = Path(__file__).resolve().parents[1]
        # Run today's component adapter against the verified packaged A release.
        # A source checkout deliberately has no publishable build identity.
        d.run([self.ps, "-NoProfile", "-NonInteractive", "-File", source / self.config["adapter"],
               "-Operation", "activate", "-InstallDirectory", self.root,
               "-ReleaseDirectory", self.root / self.previous["release"], "-StateDirectory", self.state])
        settings_before = self.settings_path.read_bytes()
        launcher_before = d.digest(self.launcher)
        # Enrollment copied launch.ps1 once; activation brings an older copy to the release's.
        (self.root / "launch.ps1").write_text("# launch.ps1 from an earlier release\n")
        # Records of bridges ended by force: a starting bridge removes those untouched for
        # ten minutes and leaves a fresh one, whose bridge may still be running.
        records = self.t3 / "processes"
        records.mkdir(exist_ok=True)
        for name in ("4000001.json", "4000002.json.tmp", "4000003.json"):
            (records / name).write_text("{}")
        for name in ("4000001.json", "4000002.json.tmp"):
            os.utime(records / name, (time.time() - 3600, time.time() - 3600))
        proc = subprocess.Popen([self.launcher, "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            self.assertEqual(proc.stdout.readline().decode().strip(), A)
            # Only the seeded names: the bridge's own record is there too, and its PID can begin with 4.
            seeded = ("4000001.json", "4000002.json.tmp", "4000003.json")
            self.assertEqual([name for name in seeded if (records / name).exists()], ["4000003.json"])
            self.assertEqual(d.update(self.root, self.github)["state"], "current")
            self.assertEqual(self.t3_probe(), B)
            self.assertEqual((self.root / "launch.ps1").read_bytes(), (self.root / "releases" / B / "delivery/launch.ps1").read_bytes())
            self.assertEqual(list(self.root.glob("launch.ps1.*.new")), [])
            proc.stdin.write(b"still working\n"); proc.stdin.flush()
            self.assertEqual(proc.stdout.readline().decode().strip(), A)
            components = json.loads(d.invoke_adapter(self.config, self.root / "releases" / B, "components", self.root))
            self.assertEqual(components[0]["state"], "restart-pending")
            self.assertEqual(components[0]["runningShas"], [A])
            self.assertEqual(components[0]["nextLaunchSha"], B)
            self.assertEqual(self.settings_path.read_bytes(), settings_before)
            self.assertEqual(d.digest(self.launcher), launcher_before)
            self.assertEqual((self.shared / "auth.json").read_text(), 'synthetic-auth-sentinel')
        finally:
            proc.communicate(b"quit\n", timeout=15)
        self.assertEqual(proc.returncode, 0)

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_legacy_migration_and_failed_health_roll_back_with_old_adapter(self):
        self.t3_fixture()
        self.make_t3_package(B, broken=True)
        self.assertEqual(d.update(self.root, self.github)["state"], "error")
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)
        # New bootstrap remains safe even though old recover cannot undo it.
        self.assertTrue(d.read(self.bridge_config).get("deliveryRoot"))
        self.assertEqual(self.t3_probe(), A)
        # Tried again until it has failed three times, then held back until main moves.
        self.assertEqual([d.update(self.root, self.github)["state"] for _ in range(3)], ["error", "error", "pending"])
        self.assertEqual(self.t3_probe(), A)

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_interrupted_activation_recovers_and_tamper_fails_closed(self):
        self.t3_fixture()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": {"sha": B}})
        self.assertEqual(d.update(self.root, self.github)["state"], "pending")
        self.assertEqual(self.t3_probe(), A)
        (self.root / "releases" / A / "src/codex-route.ps1").write_text("tampered")
        with self.assertRaises(d.DeliveryError): self.t3_probe()

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_unreadable_receipt_blocks_false_readiness(self):
        self.t3_fixture()
        (self.t3 / "receipt.json").write_text("{broken")
        self.assertEqual(d.update(self.root, self.github)["state"], "error")
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_missing_registered_component_is_not_current(self):
        self.t3_fixture()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        self.assertTrue(self.t3.resolve().is_relative_to(Path(self.tmp.name).resolve()))
        shutil.rmtree(self.t3)
        self.assertEqual(d.update(self.root, self.github)["state"], "error")
        self.assertEqual(d.read(self.root / "current.json")["sha"], B)

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_provider_label_is_not_ownership_but_other_edits_still_stop_delivery(self):
        # T3, or its owner, can give a managed provider a label (displayName) after
        # setup recorded the entry. The label is how the picker names it, not which
        # program T3 starts: delivery stays current and leaves the label alone.
        self.t3_fixture()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        settings = d.read(self.settings_path)
        settings["providerInstances"]["hotpl8-codex"]["displayName"] = "Codex"
        d.write(self.settings_path, settings)
        before = self.settings_path.read_bytes()
        status = d.update(self.root, self.github)
        self.assertEqual((status["state"], status.get("reason")), ("current", None))
        self.assertEqual(self.settings_path.read_bytes(), before)
        # A label changed again, then a new release: it is still delivered.
        settings["providerInstances"]["hotpl8-codex"]["displayName"] = "My Codex"
        d.write(self.settings_path, settings)
        self.make_t3_package(C)
        self.github.sha = C
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        self.assertEqual(self.t3_probe(), C)
        # Any other edit to the entry is still the owner's to reconcile.
        settings["providerInstances"]["hotpl8-codex"]["config"]["launchArgs"] = "--fixture"
        d.write(self.settings_path, settings)
        status = d.update(self.root, self.github)
        self.assertEqual(status["state"], "error")
        self.assertIn("ownership changed", status["reason"])

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_ownership_refusal_identifies_only_an_isolated_usage_permission_change(self):
        self.t3_fixture()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        settings = d.read(self.settings_path)
        receipt_path = self.t3 / "receipt.json"
        receipt = d.read(receipt_path)
        original = receipt["installedInstance"]
        permission = {"usageAccess": "fixture-private"}
        specific = "T3 provider ownership changed (usageAccess only). Reconcile before delivery."
        generic = "T3 provider ownership changed; reconcile before delivery."
        for case, recorded, actual, reason in (
            ("added", original, {**original, "displayName": "Fixture", **permission}, specific),
            ("removed", {**original, **permission}, original, specific),
            ("changed", {**original, **permission}, {**original, "usageAccess": False}, specific),
            ("also edited", original, {**original, **permission, "privateKeyName": "fixture"}, generic),
            ("reordered", {**original, **permission}, {**permission, **original}, generic),
        ):
            with self.subTest(case=case):
                d.write(receipt_path, {**receipt, "installedInstance": recorded})
                settings["providerInstances"]["hotpl8-codex"] = actual
                d.write(self.settings_path, settings)
                before = self.settings_path.read_bytes(), receipt_path.read_bytes()
                self.assertEqual(d.update(self.root, self.github)["state"], "error")
                self.assertEqual(d.read(self.root / "delivery-status.json")["reason"], reason)
                self.assertEqual((self.settings_path.read_bytes(), receipt_path.read_bytes()), before)

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_removed_provider_does_not_get_reinstalled(self):
        self.t3_fixture()
        settings = d.read(self.settings_path)
        settings["providerInstances"] = {}
        d.write(self.settings_path, settings)
        before = self.bridge_config.read_bytes()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        self.assertEqual(self.bridge_config.read_bytes(), before)
        self.assertEqual(json.loads(d.invoke_adapter(self.config, self.root / "releases" / B, "components", self.root)), [])

    @unittest.skipUnless(os.name == "nt", "Windows T3 delivery")
    def test_t3_gradual_transition_delivers_both_receipts_and_preserves_retained_alias(self):
        self.t3_fixture()
        ordinary = self.root / "integrations" / "t3-codex-ordinary"
        ordinary.mkdir()
        launcher = ordinary / "hotpl8-codex.exe"
        shutil.copyfile(self.launcher, launcher)
        config = d.read(self.bridge_config)
        d.write(ordinary / "bridge-config.json", config)
        settings = d.read(self.settings_path)
        instance = {"driver": "codex", "displayName": "Codex", "config": {"binaryPath": str(launcher)}}
        settings["providerInstances"]["codex"] = instance
        d.write(self.settings_path, settings)
        d.write(ordinary / "receipt.json", {"settingsPath": str(self.settings_path), "targetProviderId": "codex",
                                          "installedInstance": instance, "sourceCommit": A, "phase": "installed"})
        before = self.settings_path.read_bytes()
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        self.assertEqual(d.run([launcher, "--version"]).decode().strip(), B)
        self.assertEqual(self.t3_probe(), B)
        components = json.loads(d.invoke_adapter(self.config, self.root / "releases" / B, "components", self.root))
        self.assertEqual({row["providerId"] for row in components}, {"codex", "hotpl8-codex"})
        self.assertEqual(self.settings_path.read_bytes(), before)
        # Interrupted release activation rolls both launch paths back, never settings.
        d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": {"sha": B}})
        self.assertEqual(d.update(self.root, self.github)["state"], "pending")
        self.assertEqual(d.run([launcher, "--version"]).decode().strip(), A)
        self.assertEqual(self.t3_probe(), A)
        # Ordinary integration removal is an explicit settings restoration. Delivery
        # neither resurrects it nor removes/renames the retained alias.
        settings["providerInstances"]["codex"]["config"]["binaryPath"] = "codex"
        d.write(self.settings_path, settings)
        self.make_t3_package(C)
        self.github.sha = C
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        components = json.loads(d.invoke_adapter(self.config, self.root / "releases" / C, "components", self.root))
        self.assertEqual([row["providerId"] for row in components], ["hotpl8-codex"])
        self.assertEqual(d.read(self.settings_path)["providerInstances"]["codex"]["config"]["binaryPath"], "codex")
        self.assertEqual(self.t3_probe(), C)

    def test_adapter_reason_reaches_status_but_other_child_output_never_does(self):
        def child(*stderr):
            code = "import sys\n" + "".join("print(%r, file=sys.stderr)\n" % line for line in stderr) + "raise SystemExit(1)\n"
            return [sys.executable, "-c", code]
        with self.assertRaises(d.Deferred) as caught:
            d.run(child("D:/HotPl8 state/policy.json", "delivery-deferred: Collector is busy"), reasons=True)
        self.assertEqual(str(caught.exception), "Collector is busy")
        with self.assertRaises(d.DeliveryError) as caught:
            d.run(child("delivery-error: Candidate policy/readiness validation failed."), reasons=True)
        self.assertNotIsInstance(caught.exception, d.Deferred)
        self.assertEqual(str(caught.exception), "Candidate policy/readiness validation failed.")
        # Only the adapter's own last line counts, and only when the caller opts in.
        for stderr, reasons in ((("delivery-error: early", "token=secret"), True),
                                (("delivery-error: ok",), False),
                                (("delivery-error: caf\u00e9",), True),
                                (("delivery-error: " + "x" * 241,), True),
                                (("delivery-later: unknown kind",), True)):
            with self.subTest(stderr=stderr, reasons=reasons):
                with self.assertRaises(d.DeliveryError) as caught:
                    d.run(child(*stderr), reasons=reasons)
                self.assertNotIsInstance(caught.exception, d.Deferred)
                self.assertTrue(str(caught.exception).startswith("Command failed: "))

    def test_adapter_refusal_is_reported_with_its_reason(self):
        def refuse(config, release, operation, root):
            raise d.DeliveryError("Candidate policy/readiness validation failed.")
        status = d.update(self.root, self.github, refuse)
        self.assertEqual((status["state"], status["reason"]), ("error", "Candidate policy/readiness validation failed."))
        self.assertEqual(d.read(self.root / "current.json"), self.previous)

    @unittest.skipUnless(os.name == "nt", "Windows PowerShell adapter")
    def test_real_adapters_name_their_own_refusal_and_nothing_else(self):
        # Until 2026-10 every refusal read only "Command failed: powershell.exe".
        source = Path(__file__).resolve().parents[1]
        release = self.root / "releases" / B
        release.mkdir(parents=True)
        for name in ("src", "delivery"):
            shutil.copytree(source / name, release / name, ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copyfile(source / "hotpl8.ps1", release / "hotpl8.ps1")
        shutil.copyfile(source / "policy.example.json", self.state / "policy.json")
        config = dict(self.config, adapter="delivery/hotpl8-adapter.ps1")
        # A release without its compiled reader is refused by a literal throw.
        with self.assertRaises(d.DeliveryError) as caught:
            d.invoke_adapter(config, release, "preflight", self.root)
        self.assertTrue(str(caught.exception).startswith("This copy has no compiled reader it can start"))
        # An error PowerShell raises itself names the private path, so it stays generic.
        missing = self.root / "releases" / C
        shutil.copytree(release, missing)
        (missing / "src" / "common.ps1").unlink()
        with self.assertRaises(d.DeliveryError) as caught:
            d.invoke_adapter(config, missing, "preflight", self.root)
        self.assertEqual(str(caught.exception), "Command failed: powershell.exe")
        # So does a literal throw whose text holds a path, even one without a drive.
        planted = self.root / "releases" / ("d" * 40)
        shutil.copytree(release, planted)
        (planted / "src" / "config.ps1").write_text("throw 'Cannot read private\\policy.json'\n", encoding="utf-8")
        with self.assertRaises(d.DeliveryError) as caught:
            d.invoke_adapter(config, planted, "preflight", self.root)
        self.assertEqual(str(caught.exception), "Command failed: powershell.exe")
        macos = dict(config, platform="macos", adapter="delivery/macos.py", python=sys.executable)
        with self.assertRaises(d.DeliveryError) as caught:
            d.invoke_adapter(macos, release, "preflight", self.root)
        self.assertEqual(str(caught.exception), "This operation requires macOS")

    @unittest.skipUnless(os.name == "nt", "Windows PowerShell adapter")
    def test_adapter_builds_its_own_module_path_when_started_from_powershell_7(self):
        # PowerShell 7 puts its own module folders first in PSModulePath. Windows PowerShell
        # 5.1 started with that path finds 7's Microsoft.PowerShell.Utility before its own,
        # cannot load it, and loses Get-FileHash: `hotpl8 delivery` typed in a PowerShell 7
        # window answered only "Command failed: powershell.exe". A stand-in module that
        # 5.1 refuses in the same way plays PowerShell 7's here.
        modules = Path(self.tmp.name) / "pwsh7 modules"
        utility = modules / "Microsoft.PowerShell.Utility"
        utility.mkdir(parents=True)
        (utility / "Microsoft.PowerShell.Utility.psd1").write_text(
            "@{ ModuleVersion = '7.0.0.0'; PowerShellVersion = '7.0'; CmdletsToExport = @('Get-FileHash') }\n", encoding="utf-8")
        release = self.root / "releases" / B
        release.mkdir(parents=True)
        (release / "adapter.ps1").write_text(
            "param($Operation, $InstallDirectory, $ReleaseDirectory, $StateDirectory)\n"
            "$ErrorActionPreference = 'Stop'\n"
            "(Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.Length\n", encoding="utf-8")
        inherited = str(modules) + os.pathsep + str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/Modules")
        with patch.dict(os.environ, {"PSModulePath": inherited}):
            self.assertEqual(d.invoke_adapter(self.config, release, "components", self.root).strip(), b"64")
            self.assertEqual(os.environ["PSModulePath"], inherited)

    def test_failed_ci_never_changes_pointer(self):
        self.github.fail = True
        self.assertEqual(self.update()["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.calls, [])

    def test_rewritten_main_never_automatically_downgrades(self):
        self.github.is_forward = lambda previous, candidate: False
        self.assertEqual(self.update()["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.github.downloads, 0)

    def test_busy_writer_defers_without_activation(self):
        with d.lock(self.state / "tick.lock"):
            self.assertEqual(self.update()["state"], "pending")
        self.assertNotIn("activate", self.calls)
        self.assertEqual(d.read(self.root / "current.json"), self.previous)

    def test_concurrent_updater_cannot_enter(self):
        with d.lock(self.root / "update.lock"):
            with self.assertRaises(d.Deferred):
                self.update()

    def test_health_failure_restores_code_not_new_state(self):
        def adapter(config, release, operation, root):
            if operation == "health":
                (self.state / "ledger.json").write_text('{"request":43}')
                raise d.DeliveryError("bad health")
        result = d.update(self.root, self.github, adapter)
        self.assertEqual(result["state"], "error")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(d.read(self.state / "ledger.json"), {"request": 43})
        # The same revision is tried again, from its staged copy, until it has failed three times.
        self.assertEqual([d.update(self.root, self.github, adapter)["state"] for _ in range(2)], ["error", "error"])
        self.assertEqual(d.read(self.root / "rejected.json")["attempts"], 3)
        self.assertIn("bad health", d.read(self.root / "rejected.json")["reason"])
        result = self.update()
        self.assertEqual(result["state"], "pending")
        self.assertIn("failed activation 3 times (Activation failed: bad health)", result["reason"])
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.github.downloads, 1)

    def test_a_failed_first_activation_is_counted_once_with_its_own_reason(self):
        (self.root / "current.json").unlink()
        def adapter(config, release, operation, root):
            if operation == "drain":
                raise d.DeliveryError("boom at drain")
        self.assertEqual([d.update(self.root, self.github, adapter)["state"] for _ in range(4)], ["error", "error", "error", "pending"])
        rejected = d.read(self.root / "rejected.json")
        self.assertEqual((rejected["attempts"], rejected["reason"]), (3, "Activation failed: boom at drain"))
        self.assertFalse((self.root / "transaction.json").exists())
        self.assertFalse((self.root / "current.json").exists())

    def test_a_revision_that_failed_activation_once_is_installed_when_it_next_succeeds(self):
        d.write(self.root / "rejected.json", {"sha": B, "at": d.now(), "reason": "Interrupted activation"})
        result = self.update()
        self.assertEqual(result["state"], "current")
        self.assertEqual(d.read(self.root / "current.json")["sha"], B)
        self.assertFalse((self.root / "rejected.json").exists())

    def test_interrupted_activation_restores_previous_then_tries_again(self):
        d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": {"sha": B}})
        d.write(self.root / "current.json", {"sha": B, "release": "releases/" + B})
        result = self.update()
        self.assertEqual(result["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.calls, ["preflight", "recover"])
        # An activation cut off part way is routine (a restart, a sleep, a time limit): the
        # next update activates the same revision again.
        result = self.update()
        self.assertEqual(result["state"], "current")
        self.assertEqual(d.read(self.root / "current.json")["sha"], B)
        self.assertEqual(d.read(self.root / "previous.json"), self.previous)
        self.assertFalse((self.root / "rejected.json").exists())

    def test_a_third_interrupted_activation_holds_the_revision_back(self):
        d.write(self.root / "rejected.json", {"sha": B, "at": d.now(), "reason": "Interrupted activation", "attempts": 2})
        d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": {"sha": B}})
        d.write(self.root / "current.json", {"sha": B, "release": "releases/" + B})
        self.assertEqual(self.update()["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.calls, ["preflight", "recover"])
        result = self.update()
        self.assertEqual(result["state"], "pending")
        self.assertIn("failed activation 3 times (Interrupted activation)", result["reason"])
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(self.github.downloads, 0)

    def old_releases(self, count):
        """Staged releases other than A, oldest first, each a minute older than the next."""
        shas = [format(n, "x") * 40 for n in range(3, 3 + count)]
        for age, sha in enumerate(reversed(shas)):
            folder = self.root / "releases" / sha
            folder.mkdir(parents=True)
            (folder / "file.txt").write_text(sha)
            stamp = time.time() - 3600 - 60 * age
            os.utime(folder, (stamp, stamp))
        (self.root / "releases" / A).mkdir(parents=True, exist_ok=True)
        return shas

    def pruning_adapter(self, answer):
        def adapter(config, release, operation, root):
            self.calls.append(operation)
            if operation == "inuse":
                if isinstance(answer, Exception):
                    raise answer
                return json.dumps(answer(root) if callable(answer) else answer).encode()
        return adapter

    def test_activation_prunes_releases_nothing_needs(self):
        shas = self.old_releases(7)
        rejected, held = shas[0], shas[1]
        d.write(self.root / "rejected.json", {"sha": rejected})
        (self.root / "releases" / (".prune-" + shas[2] + "-left")).mkdir()
        adapter = self.pruning_adapter(lambda root: {"refuse": False, "paths": [str(root / "releases" / held)]})
        result = d.update(self.root, self.github, adapter)
        self.assertEqual(result["state"], "current")
        self.assertIsNone(result["pruneError"])
        left = sorted(p.name for p in (self.root / "releases").iterdir())
        # Current, previous, rejected, the release a process holds and the three newest others.
        self.assertEqual(left, sorted([B, A, rejected, held, *shas[-3:]]))
        self.assertEqual(self.calls[-1], "inuse")

    def test_unknown_use_removes_nothing(self):
        shas = self.old_releases(6)
        for answer, error in (({"refuse": True, "paths": []}, "InUseUnknown"), ({}, "InUseUnknown"),
                              (d.DeliveryError("Command failed: powershell.exe"), "DeliveryError")):
            result = d.update(self.root, self.github, self.pruning_adapter(answer))
            self.assertEqual(result["state"], "current")
            self.assertEqual(result["pruneError"], error)
            self.assertEqual(len([p for p in (self.root / "releases").iterdir()]), len(shas) + 2)
            d.write(self.root / "current.json", self.previous)

    def test_a_release_that_cannot_be_moved_aside_is_kept_whole(self):
        shas = self.old_releases(5)
        real = os.rename
        def rename(source, target):
            if Path(source).name == shas[0]:
                raise PermissionError("in use")
            return real(source, target)
        with patch.object(d.os, "rename", rename):
            result = d.update(self.root, self.github, self.pruning_adapter({"refuse": False, "paths": []}))
        self.assertIsNone(result["pruneError"])
        self.assertEqual((self.root / "releases" / shas[0] / "file.txt").read_text(), shas[0])
        self.assertFalse((self.root / "releases" / shas[1]).exists())
        self.assertFalse([p for p in (self.root / "releases").iterdir() if p.name.startswith(".prune-")])

    def test_activation_prunes_old_previews(self):
        old = time.time() - 15 * 86400
        folders = {name: self.root / "previews" / name for name in
                   ("pr-1/" + A, "pr-2/" + A, "pr-2/" + B, "pr-3/" + C, "baseline-" + A, "baseline-" + B,
                    ".baseline-x", "baseline-" + C)}
        for name, folder in folders.items():
            folder.mkdir(parents=True)
            (folder / "preview.json").write_text("{}")
            if name not in ("pr-2/" + B, "baseline-" + B):
                os.utime(folder, (old, old))
        held = str(folders["pr-3/" + C])
        held_baseline = str(folders["baseline-" + C])
        result = d.update(self.root, self.github, self.pruning_adapter({"refuse": False, "paths": [held, held_baseline]}))
        self.assertIsNone(result["pruneError"])
        self.assertFalse((self.root / "previews" / "pr-1").exists())
        self.assertFalse(folders["pr-2/" + A].exists())
        self.assertTrue(folders["pr-2/" + B].exists() and folders["pr-3/" + C].exists())
        # Observe baselines go the same way, and a half-unpacked one too.
        self.assertFalse(folders["baseline-" + A].exists() or folders[".baseline-x"].exists())
        self.assertTrue(folders["baseline-" + B].exists() and folders["baseline-" + C].exists())

    def test_failed_activation_refuses_incompatible_rollback_before_pointer_or_recover(self):
        calls = []
        policy_path = self.state / "policy.json"
        d.write(policy_path, {"schemaVersion": 2})
        advanced = {"schemaVersion": 3, "providers": {"fixture": {"enabled": True}}}
        captured = {}
        side_effect = self.state / "previous-recover-ran"

        def adapter(config, release, operation, root):
            calls.append((release.name, operation, d.read(root / "current.json")["sha"]))
            if release.name == A and operation == "preflight":
                if d.read(policy_path)["schemaVersion"] == 3:
                    raise d.DeliveryError("Previous reader cannot read policy version 3")
            if release.name == B and operation == "activate":
                # Model state changed after the new code became current. Reverting
                # a pointer cannot revert that state or make the old reader safe.
                d.write(policy_path, advanced)
            if release.name == B and operation == "health":
                captured["pointer"] = (root / "current.json").read_bytes()
                captured["transaction"] = (root / "transaction.json").read_bytes()
                raise d.DeliveryError("Candidate health failed")
            if release.name == A and operation == "recover":
                side_effect.write_text("must not run before compatibility is established")

        result = d.update(self.root, self.github, adapter)
        self.assertEqual(result["state"], "error")
        self.assertEqual(result["installedSha"], B)
        self.assertEqual((self.root / "current.json").read_bytes(), captured["pointer"])
        self.assertEqual((self.root / "transaction.json").read_bytes(), captured["transaction"])
        self.assertEqual(d.read(policy_path), advanced)
        self.assertIn((A, "preflight", B), calls)
        self.assertFalse(any(release == A and operation == "recover" for release, operation, _ in calls))
        self.assertFalse(side_effect.exists())

    def test_interrupted_recovery_refuses_incompatible_reader_before_pointer_or_recover(self):
        candidate = {"protocol": 1, "sha": B, "release": "releases/" + B}
        transaction = {"previous": self.previous, "candidate": candidate}
        d.write(self.root / "current.json", candidate)
        d.write(self.root / "transaction.json", transaction)
        advanced = {"schemaVersion": 3, "providers": {"fixture": {"enabled": True}}}
        d.write(self.state / "policy.json", advanced)
        pointer_before = (self.root / "current.json").read_bytes()
        transaction_before = (self.root / "transaction.json").read_bytes()
        calls = []
        side_effect = self.state / "previous-recover-ran"

        def adapter(config, release, operation, root):
            calls.append((release.name, operation, d.read(root / "current.json")["sha"]))
            if release.name == A and operation == "preflight":
                raise d.DeliveryError("Previous reader cannot read policy version 3")
            if operation == "recover":
                side_effect.write_text("must not run before compatibility is established")

        result = d.update(self.root, self.github, adapter)
        self.assertEqual(result["state"], "error")
        self.assertEqual(result["installedSha"], B)
        self.assertEqual((self.root / "current.json").read_bytes(), pointer_before)
        self.assertEqual((self.root / "transaction.json").read_bytes(), transaction_before)
        self.assertEqual(d.read(self.state / "policy.json"), advanced)
        self.assertEqual(calls, [(A, "preflight", B)])
        self.assertFalse(side_effect.exists())
        self.assertEqual(self.github.downloads, 0)

    def test_superseded_candidate_never_activates(self):
        def adapter(config, release, operation, root):
            if operation == "preflight":
                self.github.sha = C
        self.assertEqual(d.update(self.root, self.github, adapter)["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)

    def test_staged_tamper_is_detected_on_retry(self):
        with d.lock(self.state / "tick.lock"):
            self.update()
        (self.root / "releases" / B / "data.json").write_text("tampered")
        self.assertEqual(self.update()["state"], "error")
        self.assertEqual(d.read(self.root / "current.json"), self.previous)

    def test_wrong_source_and_state_version_rejected(self):
        for key, value in (("product", "other"), ("repository", "other/repo"), ("stateCompatibility", 9)):
            with self.subTest(key=key):
                config = {**self.config, key: value}
                with self.assertRaises(d.DeliveryError):
                    d.unpack(self.archive, self.root / "bad", config, B)
        with self.assertRaises(d.DeliveryError):
            d.unpack(self.archive, self.root / "bad", self.config, A)

    def test_paths_and_hashes_are_checked_before_extraction(self):
        for name in ("../escape", "C:/escape", "a/../../b", "x\\b", "CON", "foo.", "DATA.json"):
            with self.subTest(name=name):
                archive = Path(self.tmp.name) / "bad.zip"
                shutil.copyfile(self.archive, archive)
                with zipfile.ZipFile(archive, "a") as z:
                    z.writestr(name, "bad")
                destination = self.root / "bad"
                with self.assertRaises(d.DeliveryError):
                    d.unpack(archive, destination, self.config, B)
                self.assertFalse(destination.exists())

    def test_reproducible_package(self):
        other = Path(self.tmp.name) / "other.zip"
        package(self.source, other, "hotpl8", "example/hotpl8", B)
        self.assertEqual(d.digest(other), d.digest(self.archive))

    @unittest.skipUnless(os.name == "nt", "Windows launcher qualification")
    def test_real_launcher_enrollment_and_argument_forwarding(self):
        def launch(arguments):
            # This bounds hangs, not product latency. The hosted run exceeded
            # the original 20-second bound for the nested PowerShell fixture.
            # Record elapsed time to distinguish slow startup from a real hang.
            # Keep the exit/output/state assertions and record the startup time.
            # Raised again once the suites began running concurrently: the same
            # nested cold start measured 1.5-2.4s on a 16-CPU machine and 75s on
            # a 4-vCPU hosted runner sharing it with every other suite.
            started = time.monotonic()
            try:
                return subprocess.run(arguments, capture_output=True, timeout=180)
            finally:
                print("fixture launcher elapsed: %.1fs" % (time.monotonic() - started), flush=True)
        import setup
        source = Path(__file__).resolve().parents[1]
        release = self.root / "releases" / B
        release.mkdir(parents=True)
        shutil.copytree(source / "delivery", release / "delivery", ignore=shutil.ignore_patterns("__pycache__"))
        native = source / "bin/windows/hotpl8-native.exe"
        self.assertTrue(native.is_file(), "Build the native reader first: scripts/build-native.ps1")
        (release / "bin/windows").mkdir(parents=True)
        shutil.copyfile(native, release / "bin/windows/hotpl8-native.exe")
        # A fixture executable entry records the actual arguments and state
        # routing without contacting providers or touching the real scheduler.
        (release / "hotpl8.ps1").write_text("param([string]$Command,[switch]$AsJson)\n@{command=$Command;json=[bool]$AsJson;state=$env:HOTPL8_STATE_DIRECTORY}|ConvertTo-Json\n")
        (release / "tick.ps1").write_text("param([switch]$Scheduled)\nif(-not $Scheduled){exit 9}\nexit 0\n")
        d.write(self.root / "current.json", {"sha": B, "release": "releases/" + B})
        d.write(self.root / "installation.json", {"product": "hotpl8", "stateDirectory": str(self.state)})
        (self.root / "app").mkdir()
        (self.root / "app" / "original.txt").write_text("retained")
        (self.root / "delivery.json").unlink()
        found = str(self.root / "tools" / "gh.exe")
        with patch.object(setup, "update", return_value={"state": "current"}), patch.object(setup, "find_program", return_value=found):
            setup.setup(self.root, register=False)
            setup.setup(self.root, register=False)
        # The updater starts gh from wherever it runs, so the registration names it whole.
        self.assertEqual(d.read(self.root / "delivery.json")["gh"], found)
        # hotpl8 is one line that hands over to launch2.cmd, which asks the reader beside it
        # and starts PowerShell with whatever the reader leaves to it.
        for name, shipped in (("hotpl8.cmd", "delivery/hotpl8.cmd"), ("launch2.cmd", "delivery/launch2.cmd"), ("hotpl8-native.exe", "bin/windows/hotpl8-native.exe")):
            self.assertEqual((self.root / name).read_bytes(), (release / shipped).read_bytes(), name)
        self.assertFalse((self.root / "launch.cmd").exists())
        result = launch([os.environ["ComSpec"], "/d", "/c", str(self.root / "hotpl8.cmd"), "refresh", "-AsJson"])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertEqual(json.loads(result.stdout), {"command": "refresh", "json": True, "state": str(self.state)})
        ps = str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
        result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(self.root / "app/hotpl8.ps1"), "status", "-AsJson"])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertEqual(json.loads(result.stdout), {"command": "status", "json": True, "state": str(self.state)})
        result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(self.root / "app/tick.ps1"), "-Scheduled"])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        legacy = self.root / "legacy.ps1"
        legacy.write_text("$parameters=@{Scheduled=$true}\n& (Join-Path $PSScriptRoot 'app/tick.ps1') @parameters\nexit $LASTEXITCODE\n")
        result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(legacy)])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        legacy.write_text("$parameters=@{Command='status';AsJson=$true}\n& (Join-Path $PSScriptRoot 'app/hotpl8.ps1') @parameters\nexit $LASTEXITCODE\n")
        result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(legacy)])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertEqual(json.loads(result.stdout)["command"], "status")
        backups = list(self.root.glob("legacy-app-*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "original.txt").read_text(), "retained")
        self.assertEqual(d.read(self.state / "ledger.json"), {"request": 42})
        # Auto, like a native session, can run during maintenance. A provider's
        # exit 75 must reach the caller without a second attempt.
        (release / "hotpl8.ps1").write_text(
            "$seen=Join-Path $env:HOTPL8_STATE_DIRECTORY 'started'\n"
            "if(Test-Path -LiteralPath $seen){exit 9}\n"
            "[IO.File]::WriteAllText($seen,'once')\nexit 75\n")
        with d.lock(self.root / "runtime.lock"):
            result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(self.root / "app/hotpl8.ps1"), "auto"])
        self.assertEqual(result.returncode, 75, result.stderr.decode(errors="replace"))
        # A display exits with 75 after a generation change. The stable launcher
        # must hand off in the same console, retaining the requested command.
        next_release = self.root / "releases" / C
        next_release.mkdir()
        (next_release / "hotpl8.ps1").write_text("param([string]$Command)\nWrite-Output ('new:'+ $Command)\n")
        (release / "hotpl8.ps1").write_text(
            "@{sha='" + C + "';release='releases/" + C + "'}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $env:HOTPL8_INSTALL_DIRECTORY 'current.json')\nexit 75\n")
        result = launch([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(self.root / "app/hotpl8.ps1"), "watch"])
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertEqual(result.stdout.strip(), b"new:watch")

    @unittest.skipUnless(os.name == "nt", "Windows updater launcher qualification")
    def test_updater_launcher_survives_quoting_and_reaches_the_updater(self):
        # Nothing else executes the VBS the updater task launches, and its Python path
        # is quoted by hand. Plan the registration -- which writes the launcher and
        # creates no task -- then run that launcher and check what it invoked.
        source = Path(__file__).resolve().parents[1]
        # A unique product cannot collide with a real LocalDelivery task on this machine.
        product = "hotpl8-fixture-" + uuid.uuid4().hex
        d.write(self.root / "delivery.json", dict(self.config, product=product))
        # A space in the interpreter path is the case the hand-written quoting exists for.
        stub = Path(sys.executable)
        (self.root / 'delivery.py').write_text(
            'import json, sys\nfrom pathlib import Path\n'
            'Path(__file__).with_name("invoked.txt").write_text(json.dumps(sys.argv))\n'
            'raise SystemExit(7)\n')
        ps = str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
        result = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                                 str(source / "delivery/register.ps1"), "-InstallDirectory", str(self.root),
                                 "-Python", str(stub), "-PlanOnly"], capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        plan = json.loads(result.stdout)
        self.assertEqual(plan["name"], "LocalDelivery-" + product)
        self.assertEqual(plan["description"], "Local Delivery owned installation " + str(self.root))
        self.assertTrue(Path(plan['execute']).is_file())
        result = subprocess.run('"' + plan['execute'] + '" ' + plan['arguments'], capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 7, result.stderr.decode(errors="replace"))
        invoked = json.loads((self.root / "invoked.txt").read_text())
        # A dropped quote would truncate either path at its first space.
        self.assertEqual(invoked[0].strip().strip('"'), str(self.root / "delivery.py"))
        self.assertEqual(invoked[1].strip(), "update")
        receipts = list((self.root / 'job-runs/updater').glob('*/run.json'))
        self.assertEqual(len(receipts), 1)
        receipt = json.loads(receipts[0].read_text())
        self.assertEqual(receipt['exitCode'], 7)
        self.assertEqual(receipt['status'], 'failed')

    @unittest.skipUnless(os.name == "nt", "Windows product adapter")
    def test_first_upgrade_owner_gate_protects_old_bootstrap_recovery(self):
        """An older recovery algorithm must never receive a sanctioned v3 write."""
        source = Path(__file__).resolve().parents[1]
        self.config["adapter"] = "delivery/hotpl8-adapter.ps1"
        d.write(self.root / "delivery.json", self.config)
        d.write(self.root / "installation.json", {"product": "hotpl8", "id": "012345abcdef", "stateDirectory": str(self.state)})
        self.previous["protocol"] = 1
        d.write(self.root / "current.json", self.previous)
        shutil.copyfile(source / "policy.example.json", self.state / "policy.json")
        with zipfile.ZipFile(self.source, "w") as z:
            for name in product_files(source):
                z.write(source / name, name)
        package(self.source, self.archive, "hotpl8", "example/hotpl8", B)
        candidate = self.root / "releases" / B
        d.unpack(self.archive, candidate, self.config, B)
        old = self.root / "releases" / A
        (old / "delivery").mkdir(parents=True)
        # Model the predecessor's exact dangerous ordering: restore its pointer,
        # then recover components, with no preflight before pointer restoration.
        (old / "delivery/runner.py").write_text('''import json, sys
from pathlib import Path
root=Path(sys.argv[2])
txn=json.loads((root/'transaction.json').read_text())
(root/'current.json').write_text(json.dumps(txn['previous']))
state=Path(json.loads((root/'delivery.json').read_text())['stateDirectory'])
version=json.loads((state/'policy.json').read_text(encoding='utf-8-sig'))['schemaVersion']
if version > 2: raise SystemExit('old reader received incompatible policy')
(root/'old-recovery.json').write_text(json.dumps({'schemaVersion':version}))
(root/'transaction.json').unlink()
''')
        shutil.copyfile(source / "delivery/bootstrap.py", self.root / "delivery.py")
        selected = {"protocol": 1, "sha": B, "release": "releases/" + B}
        with d.drained(self.root, self.config):
            d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": selected})
            d.invoke_adapter(self.config, candidate, "drain", self.root)
            self.assertEqual(d.read(self.root / "current.json")["sha"], A)
            self.assertEqual(d.read(self.state / "delivery-owner.json")["installationId"], "012345abcdef")
            d.write(self.root / "current.json", selected)
        # Simulate a crash here: locks are gone, candidate is selected, and the
        # bootstrap will still run A. A new source CLI must refuse migration.
        ps = str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
        script = Path(self.tmp.name) / "save-policy.ps1"
        script.write_text('''param($Release,$State)
$ErrorActionPreference='Stop'
foreach($name in @('common','config','provider-actions','management')){. (Join-Path $Release ('src/'+$name+'.ps1'))}
$policy=ConvertTo-Hotpl8PolicyV3 (Read-Hotpl8Json (Join-Path $State 'policy.json'))
try{Save-Hotpl8Policy $State $policy;exit 0}catch{[Console]::Error.WriteLine($_.Exception.Message);exit 2}
''')
        env = dict(os.environ, HOTPL8_INSTALL_DIRECTORY="", LOCALAPPDATA=str(Path(self.tmp.name) / "unused-default"))
        before = (self.state / "policy.json").read_bytes()
        result = subprocess.run([ps, "-NoProfile", "-File", str(script), str(candidate), str(self.state)], env=env, capture_output=True)
        self.assertEqual(result.returncode, 2, result.stderr.decode(errors="replace"))
        self.assertIn(b"unfinished", result.stderr)
        self.assertEqual((self.state / "policy.json").read_bytes(), before)
        self.assertFalse((self.state / "policy.previous.json").exists())
        self.assertEqual(d.read(self.root / "current.json")["sha"], B)
        d.run([sys.executable, self.root / "delivery.py", "update"])
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)
        self.assertEqual(d.read(self.root / "old-recovery.json"), {"schemaVersion": 2})
        self.assertTrue((self.state / "delivery-owner.json").exists())
        # Only a completed, compatible current release can accept the migration.
        d.write(self.root / "current.json", selected)
        result = subprocess.run([ps, "-NoProfile", "-File", str(script), str(candidate), str(self.state)], env=env, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertEqual(d.read(self.state / "policy.json")["schemaVersion"], 3)

    @unittest.skipUnless(os.name == "nt", "Windows product adapter")
    def test_real_product_package_preflight_and_readiness(self):
        source = Path(__file__).resolve().parents[1]
        inventory = product_files(source)
        with zipfile.ZipFile(self.source, "w") as z:
            for name in inventory:
                z.write(source / name, name)
        package(self.source, self.archive, "hotpl8", "example/hotpl8", B)
        config = {**self.config, "adapter": "delivery/hotpl8-adapter.ps1"}
        destination = self.root / "candidate"
        d.unpack(self.archive, destination, config, B)
        shutil.copyfile(source / "policy.example.json", self.state / "policy.json")
        before = d.digest(self.state / "policy.json")
        d.invoke_adapter(config, destination, "preflight", self.root)
        d.invoke_adapter(config, destination, "health", self.root)
        self.assertEqual(d.digest(self.state / "policy.json"), before)
        self.assertEqual(d.read(self.state / "ledger.json"), {"request": 42})

    @unittest.skipUnless(os.name == "nt", "Windows native reader delivery")
    def test_native_reader_is_delivered_required_and_rolled_back(self):
        source = Path(__file__).resolve().parents[1]
        relative = "bin/windows/hotpl8-native.exe"
        native = source / relative
        self.assertTrue(native.is_file(), "Build the native reader first: scripts/build-native.ps1")
        identity = subprocess.run([str(native), "self-check"], capture_output=True, timeout=30).stdout.decode()
        self.assertRegex(identity, r"\Ahotpl8-native sha=([a-f0-9]{40}|unknown)\n\Z")
        version = (source / "VERSION").read_text().strip()
        ps = str(Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe")
        self.config["adapter"] = "delivery/hotpl8-adapter.ps1"
        d.write(self.root / "delivery.json", self.config)
        d.write(self.root / "installation.json", {"product": "hotpl8", "id": "012345abcdef", "version": "fixture", "stateDirectory": str(self.state)})
        self.previous["protocol"] = 1
        d.write(self.root / "current.json", self.previous)
        shutil.copyfile(source / "policy.example.json", self.state / "policy.json")

        def build(sha, reader=native.read_bytes()):
            with zipfile.ZipFile(self.source, "w") as z:
                for name in d.read(source / "release-files.json")["files"]:
                    z.write(source / name, name)
                if reader is not None:
                    z.writestr(relative, reader)
            package(self.source, self.archive, "hotpl8", "example/hotpl8", sha)

        # An installation enrolled before the reader has a launcher that starts PowerShell
        # for every command; one enrolled since has a reader beside it, here an older build.
        (self.root / "hotpl8.cmd").write_bytes(
            b'@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0launch.ps1" -Entry hotpl8 %*\r\nexit /b %errorlevel%\r\n')
        (self.root / "hotpl8-native.exe").write_bytes(b"an older reader")
        # A stand-in before the PowerShell on PATH, which the launcher of before started, and
        # a Windows directory that holds none, which is where today's looks: an answer that
        # arrives with both in place came from a reader alone.
        stub = self.root / "stub"
        stub.mkdir()
        (stub / "powershell.cmd").write_bytes(b"@exit /b 99\r\n")
        alone = dict(os.environ, PATH=str(stub) + os.pathsep + os.environ["PATH"], SYSTEMROOT=str(stub))

        def ask(*arguments, environment=None):
            # What a user types.
            return subprocess.run([os.environ["ComSpec"], "/d", "/c", str(self.root / "hotpl8.cmd"), "version", *arguments],
                                  capture_output=True, timeout=180, env=environment)

        def answer(*arguments, environment=None):
            result = ask(*arguments, environment=environment)
            self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
            return result.stdout.decode().replace("\r\n", "\n")

        build(A)
        old = self.root / "releases" / A
        d.unpack(self.archive, old, self.config, A)
        d.write(self.root / "receipts" / (A + ".json"), {"manifestDigest": d.digest(old / "delivery-manifest.json")})
        shutil.copyfile(old / "delivery/launch.ps1", self.root / "launch.ps1")
        self.assertEqual(answer(), version + " main " + A[:12] + "\n")
        # A release whose reader is missing, or is not a program, is refused before it is selected.
        for sha, reader in ((B, None), (C, b"not a program")):
            build(sha, reader)
            self.github.sha = sha
            self.assertEqual(d.update(self.root, self.github)["state"], "error")
            self.assertEqual(d.read(self.root / "current.json")["sha"], A)
            self.assertEqual(answer(), version + " main " + A[:12] + "\n")
        new = "d" * 40
        build(new)
        self.github.sha = new
        self.assertEqual(d.update(self.root, self.github)["state"], "current")
        self.assertEqual(d.read(self.root / "current.json")["sha"], new)
        installed = self.root / "releases" / new / relative
        self.assertEqual(d.digest(installed), d.digest(native))
        # Activation gives the installation the launcher that asks a reader first, and the
        # reader of the release it activated. The one in use is moved aside, not written over.
        self.assertEqual((self.root / "hotpl8.cmd").read_bytes(), (source / "delivery/hotpl8.cmd").read_bytes())
        self.assertEqual((self.root / "launch2.cmd").read_bytes(), (source / "delivery/launch2.cmd").read_bytes())
        self.assertFalse((self.root / "launch.cmd").exists())
        self.assertEqual(d.digest(self.root / "hotpl8-native.exe"), d.digest(native))
        self.assertEqual([path.read_bytes() for path in self.root.glob("hotpl8-native.*.old")], [b"an older reader"])
        # It reads the registration and the pointer as the runner and the adapter wrote them.
        self.assertEqual(answer(environment=alone), version + " main " + new[:12] + "\n")
        self.assertEqual(json.loads(answer("-AsJson", environment=alone)), {"version": version, "build": {
            "protocol": 1, "product": "hotpl8", "repository": "example/hotpl8", "sha": new, "channel": "main"}})
        # Damage after installation is said plainly: nothing else answers these commands.
        installed.write_bytes(b"not a program")
        result = ask()
        self.assertEqual((result.returncode, result.stdout), (1, b""))
        self.assertIn(b"HotPl8: This copy has no compiled reader it can start", result.stderr)
        # An installation enrolled since the reader has the hand-off to launch.cmd, which
        # starts PowerShell by a bare name. The hand-off is given the line that names
        # launch2.cmd; launch.cmd is left as it is for the sessions still running from it.
        (self.root / "hotpl8.cmd").write_bytes(b'@"%~dp0launch.cmd" %*\r\n')
        shutil.copyfile(source / "delivery/launch.cmd", self.root / "launch.cmd")
        (self.root / "launch2.cmd").unlink()
        # Pointer rollback selects the previous release, and its own reader answers.
        d.write(self.root / "transaction.json", {"previous": self.previous, "candidate": {"sha": new}})
        self.assertEqual(d.update(self.root, self.github)["state"], "pending")
        self.assertEqual(d.read(self.root / "current.json")["sha"], A)
        self.assertEqual((self.root / "hotpl8.cmd").read_bytes(), (source / "delivery/hotpl8.cmd").read_bytes())
        self.assertEqual((self.root / "launch2.cmd").read_bytes(), (source / "delivery/launch2.cmd").read_bytes())
        self.assertEqual((self.root / "launch.cmd").read_bytes(), (source / "delivery/launch.cmd").read_bytes())
        self.assertEqual(answer(environment=alone), version + " main " + A[:12] + "\n")
        self.assertEqual(list(self.root.glob("hotpl8-native.*.old")), [])

    def test_preview_is_repeatable_and_never_selects_production(self):
        self.config["previewWorkflow"] = "ci.yml"
        d.write(self.root / "delivery.json", self.config)
        gh = d.GitHub("example/hotpl8", "fixture-gh")
        def api(endpoint):
            if endpoint.startswith("pulls/"):
                return {"head": {"sha": B}}
            if endpoint.startswith("actions/workflows/"):
                return {"workflow_runs": [{"id": 12, "head_sha": B, "event": "pull_request", "status": "completed", "conclusion": "success", "pull_requests": [{"number": 7}]}]}
            return {"artifacts": [{"id": 13, "name": "preview-images", "expired": False}]}
        gh.api = api
        def download(arguments, **kwargs):
            self.assertEqual(arguments[-1], "repos/example/hotpl8/actions/artifacts/13/zip")
            with zipfile.ZipFile(kwargs["stdout"], "w") as archive:
                archive.writestr("dashboard.png", b"\x89PNG\r\n\x1a\nfixture")
            return subprocess.CompletedProcess(arguments, 0)
        with patch.object(d.subprocess, "run", side_effect=download):
            first = d.preview(self.root, 7, gh)
            second = d.preview(self.root, 7, gh)
        self.assertEqual(first, second)
        self.assertEqual(first["sha"], B)
        self.assertEqual(first["mode"], "CI-rendered fictional data")
        self.assertEqual(len(first["images"]), 1)
        self.assertTrue(Path(first["images"][0]).is_file())
        self.assertEqual(d.read(self.root / "current.json"), self.previous)
        self.assertEqual(d.read(self.state / "ledger.json"), {"request": 42})

    def test_preview_rejects_entire_unsafe_archive_before_writing_images(self):
        self.config["previewWorkflow"] = "ci.yml"
        d.write(self.root / "delivery.json", self.config)
        gh = d.GitHub("example/hotpl8", "fixture-gh")
        def api(endpoint):
            if endpoint.startswith("pulls/"):
                return {"head": {"sha": B}}
            if endpoint.startswith("actions/workflows/"):
                return {"workflow_runs": [{"id": 12, "head_sha": B, "event": "pull_request", "status": "completed", "conclusion": "success", "pull_requests": [{"number": 7}]}]}
            return {"artifacts": [{"id": 13, "name": "preview-images", "expired": False}]}
        gh.api = api
        for unsafe in ("../escape.png", "script.ps1", "DASHBOARD.png"):
            with self.subTest(name=unsafe):
                def download(arguments, **kwargs):
                    with zipfile.ZipFile(kwargs["stdout"], "w") as archive:
                        archive.writestr("dashboard.png", b"\x89PNG\r\n\x1a\nfixture")
                        archive.writestr(unsafe, b"\x89PNG\r\n\x1a\nfixture")
                    return subprocess.CompletedProcess(arguments, 0)
                with patch.object(d.subprocess, "run", side_effect=download):
                    with self.assertRaises(d.DeliveryError):
                        d.preview(self.root, 7, gh)
                self.assertFalse((self.root / "previews").exists())
                self.assertEqual(d.read(self.root / "current.json"), self.previous)
                self.assertEqual(d.read(self.state / "ledger.json"), {"request": 42})

    def test_merged_preview_retains_exact_source_binding_without_pr_association(self):
        self.config["previewWorkflow"] = "ci.yml"
        d.write(self.root / "delivery.json", self.config)
        gh = d.GitHub("example/hotpl8", "fixture-gh")
        pr = {"merged": True, "head": {"sha": B, "ref": "feature", "repo": {"id": 9}}}
        workflow = {"id": 12, "head_sha": B, "head_branch": "feature", "head_repository": {"id": 9},
                    "event": "pull_request", "status": "completed", "conclusion": "success", "pull_requests": []}
        def api(endpoint):
            if endpoint.startswith("pulls/"): return pr
            if endpoint.startswith("actions/workflows/"): return {"workflow_runs": [workflow]}
            return {"artifacts": [{"id": 13, "name": "preview-images", "expired": False}]}
        gh.api = api
        def download(arguments, **kwargs):
            with zipfile.ZipFile(kwargs["stdout"], "w") as archive:
                archive.writestr("dashboard.png", b"\x89PNG\r\n\x1a\nfixture")
            return subprocess.CompletedProcess(arguments, 0)
        with patch.object(d.subprocess, "run", side_effect=download) as command:
            self.assertEqual(d.preview(self.root, 7, gh)["sha"], B)
            for key, value in (("head_sha", A), ("head_branch", "other"), ("head_repository", {"id": 99}), ("event", "push"), ("status", "in_progress")):
                with self.subTest(key=key):
                    previous = workflow[key]
                    workflow[key] = value
                    with self.assertRaises(d.Deferred): d.preview(self.root, 7, gh)
                    workflow[key] = previous
            pr["merged"] = False
            with self.assertRaises(d.Deferred): d.preview(self.root, 7, gh)
            self.assertEqual(command.call_count, 1)
        self.assertEqual(d.read(self.root / "current.json"), self.previous)

    def test_github_checks_exact_main_workflow_and_digest(self):
        gh = d.GitHub("example/hotpl8")
        release = {"tag_name": "main-" + B, "id": 2, "draft": False,
                   "assets": [{"id": 3, "name": "hotpl8-main.zip", "digest": "sha256:" + "d" * 64}]}
        workflow = {"id": 4, "head_sha": B, "head_branch": "main", "event": "push", "status": "completed",
                    "conclusion": "success", "head_repository": {"full_name": "example/hotpl8"}}
        def api(endpoint):
            if endpoint.startswith("releases/"): return release
            if endpoint.startswith("commits/"): return {"sha": B}
            return {"workflow_runs": [workflow]}
        gh.api = api
        self.assertEqual(gh.candidate(B, self.config)["sha"], B)
        for key, value in (("head_sha", A), ("head_branch", "feature"), ("event", "pull_request"), ("conclusion", "failure")):
            with self.subTest(key=key):
                old = workflow[key]
                workflow[key] = value
                with self.assertRaises(d.Deferred): gh.candidate(B, self.config)
                workflow[key] = old
        release["assets"][0]["digest"] = None
        with self.assertRaises(d.DeliveryError): gh.candidate(B, self.config)

    def test_a_program_is_started_by_its_whole_path_never_from_the_current_directory(self):
        # Windows looks for a bare name in the current directory before PATH, and so does
        # shutil.which. The updater runs from whatever directory it was started in.
        name = "hotpl8-fixture-tool"
        file = name + (".cmd" if os.name == "nt" else "")
        here, tools = self.root / "here", self.root / "tools"
        for folder in (here, tools):
            folder.mkdir()
        (here / file).write_text("@exit /b 66\r\n" if os.name == "nt" else "#!/bin/sh\nexit 66\n")
        (here / file).chmod(0o755)
        before = Path.cwd()
        os.chdir(here)
        try:
            removed = {key: os.environ.pop(key) for key in list(os.environ) if key.upper() == "NODEFAULTCURRENTDIRECTORYINEXEPATH"}
            try:
                # Not on PATH at all, as a relative entry of PATH, and as an empty one.
                for path in (str(self.root / "elsewhere"), ".", "", os.pathsep.join(["", ".", "here", str(self.root / "elsewhere")])):
                    with self.subTest(path=path), patch.dict(os.environ, {"PATH": path}):
                        self.assertIsNone(d.find_program(name))
                        with self.assertRaises(d.DeliveryError):
                            d.program(None, name)
                        # A registration written before this check holds the bare name.
                        with self.assertRaises(d.DeliveryError):
                            d.program(name, name)
                        with self.assertRaises(d.DeliveryError):
                            d.program(os.path.join(".", file), name)
                if os.name == "nt":
                    # What was asked before: the file in the current directory.
                    with patch.dict(os.environ, {"PATH": str(self.root / "elsewhere")}):
                        self.assertEqual(Path(shutil.which(name)).resolve(), (here / file).resolve())
                shutil.copyfile(here / file, tools / file)
                (tools / file).chmod(0o755)
                with patch.dict(os.environ, {"PATH": os.pathsep.join([".", str(self.root / "elsewhere"), '"' + str(tools) + '"'])}):
                    self.assertEqual(Path(d.find_program(name)), tools / file)
                    self.assertEqual(Path(d.program(name, name)), tools / file)
                    self.assertEqual(Path(d.program(None, name)), tools / file)
                # A whole path in the registration is used as it stands.
                self.assertEqual(d.program(str(tools / "other.exe"), name), str(tools / "other.exe"))
            finally:
                os.environ.update(removed)
        finally:
            os.chdir(before)


if __name__ == "__main__":
    unittest.main()


class InstallationRootTests(unittest.TestCase):
    """A link in an installation path can redirect writes and deletions."""

    def test_user_created_link_is_refused(self):
        with tempfile.TemporaryDirectory() as temp:
            real = Path(temp) / "real"
            real.mkdir()
            link = Path(temp) / "link"
            try:
                link.symlink_to(real, target_is_directory=True)
            except OSError as error:
                self.skipTest(f"Cannot create a link here: {error}")
            with self.assertRaisesRegex(d.DeliveryError, "cannot traverse links"):
                d.safe_root(link / "install")

    @unittest.skipIf(os.name == "nt" or not Path("/var").is_symlink(), "needs a root-owned system link such as macOS /var")
    def test_root_owned_system_link_is_trusted(self):
        self.assertEqual(d.safe_root(Path("/var/example/install")), Path("/var/example/install"))

    @unittest.skipIf(os.name == "nt", "POSIX ownership")
    def test_link_owned_by_a_user_is_not_a_system_link(self):
        with tempfile.TemporaryDirectory() as temp:
            link = Path(temp) / "link"
            link.symlink_to(temp, target_is_directory=True)
            self.assertFalse(d._system_link(link))
