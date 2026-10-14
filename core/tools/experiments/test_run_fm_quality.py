"""Task3 离线测试：所有探针/launcher 注入，不执行 native。"""
import copy
import hashlib
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import run_fm_quality as runner


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.output = self.root / "private"
        self.output.mkdir(mode=0o700)
        self.archive = self.root / "libffi.a"
        self.archive.write_bytes(b"fixture archive")
        self.header = self.root / "header.h"
        self.header.write_bytes(b"fixture header")
        self.record = self.root / "buildrecord.txt"
        self.commit = "a" * 40
        self.record.write_text("source_commit=" + self.commit + "\nsource_commit_clean=true\narchive_path=" + str(self.archive)
                               + "\narchive_sha256=" + runner.sha(self.archive.read_bytes()) + "\nheader_path=" + str(self.header)
                               + "\nheader_sha256=" + runner.sha(self.header.read_bytes()) + "\n")
        self.manifest_path = self.root / "manifest.json"
        identity = runner.collect_identity_files(runner.ROOT)
        identity.update(model_id="unknown", prompt_hash="b" * 64)
        identity.update(source_commit=self.commit, buildcommit=self.commit, os="26.0", os_build="fixture-build", sdk="26.0",
                        archiveSHA=runner.sha(self.archive.read_bytes()), headerSHA=runner.sha(self.header.read_bytes()))
        self.manifest = dict(schema="fm-quality-run-v1", run_id="fixture-run-1", phase="frozen-baseline", revision="original",
                             identity=identity, modelavailability=True, authorized_run_ref="user-approval-fixture",
                             generation_settings="default", runnerMode="provider-only-serial", deviceRef="device-fixture",
                             language="zh-CN", window_start="2026-10-14T00:00:00Z", window_end="2026-10-14T01:00:00Z",
                             target="TrackBTests", filter=runner.FILTER, command=runner.COMMAND)
        self.approval = dict(ref=self.manifest["authorized_run_ref"], run_id=self.manifest["run_id"], phase=self.manifest["phase"],
                             revision="original", source_commit=self.commit, output_root=str(self.output),
                             window_start=self.manifest["window_start"], window_end=self.manifest["window_end"],
                             evidence_ref="user-message-fixture", approved_by="user")
        self.env = {"LINGXI_FFI_ARCHIVE": str(self.archive), "LINGXI_NATIVE_FM_QUALITY": "0"}
        self.launched = []

    def probe(self, args):
        return {("xcrun", "--show-sdk-version"): "26.0", ("sw_vers", "-productVersion"): "26.0",
                ("sw_vers", "-buildVersion"): "fixture-build", ("git", "rev-parse", "HEAD"): self.commit,
                ("git", "status", "--porcelain", "--untracked-files=normal"): ""}[tuple(args)]

    def verify(self, manifest=None, approvals=None, probe=None, now="2026-10-14T00:30:00Z"):
        return runner.verify(manifest or self.manifest, phase="frozen-baseline", manifest_path=self.manifest_path,
                             output_root=self.output, root=self.root, environment=self.env, probe=probe or self.probe,
                             approval_records=[self.approval] if approvals is None else approvals,
                             identity_files=self.manifest["identity"], buildrecord=self.record, header=self.header,
                             now=now)

    def testActualDefaultClockEmitsExplicitUTCFullPrecision(self):
        real_datetime = runner.datetime.datetime
        for micros in [0, 123456]:
            clock_value = real_datetime(2026, 10, 14, 0, 30, 0, micros, tzinfo=runner.datetime.timezone.utc)
            with patch.object(runner.datetime, "datetime", wraps=real_datetime) as clock:
                clock.now.return_value = clock_value
                verified = self.verify(now=None)
                clock.now.assert_called_once_with(runner.datetime.timezone.utc)
            self.assertEqual(verified["verifiedAt"], f"2026-10-14T00:30:00.{micros:06d}Z")
            self.assertEqual(runner.timestamp(verified["verifiedAt"]), clock_value)

    def testAuthorizationRejectsBeforeLaunch(self):
        for changed in [dict(authorized_run_ref=""), dict(phase="bad"), dict(modelavailability=False)]:
            bad = copy.deepcopy(self.manifest); bad.update(changed)
            with self.assertRaises(runner.Blocked): self.verify(bad)
        with self.assertRaises(runner.Blocked): self.verify(approvals=[])
        self.assertEqual(self.launched, [])

    def testMetadataCannotBeClaimedByEnvironment(self):
        for key in runner.SHA_KEYS + ["source_commit", "sdk", "os", "os_build", "buildcommit"]:
            bad = copy.deepcopy(self.manifest); bad["identity"][key] = "unknown"
            self.env[key] = self.manifest["identity"][key]
            with self.assertRaises(runner.Blocked, msg=key): self.verify(bad)
        def dirty(args):
            if args[:2] == ["git", "status"]: return " M tracked-file"
            return self.probe(args)
        with self.assertRaises(runner.Blocked): self.verify(probe=dirty)
        self.record.write_text(self.record.read_text().replace("archive_sha256=", "archive_sha256=bad"))
        with self.assertRaises(runner.Blocked): self.verify()

    def testGuardsThenInjectedLaunchSetsExactEnvironment(self):
        verified = self.verify()
        runner.launch(self.manifest, verified, self.manifest_path, self.output, root=self.root, environment=self.env,
                      launcher=lambda command, **kwargs: self.launched.append((command, kwargs)) or 0)
        self.assertEqual(len(self.launched), 1)
        command, args = self.launched[0]
        self.assertEqual(command, runner.COMMAND)
        self.assertEqual(args["cwd"], self.root)
        env = args["env"]
        self.assertEqual(env["LINGXI_NATIVE_FM_QUALITY"], "1")
        self.assertEqual(env["LINGXI_FM_PHASE"], "frozen-baseline")
        self.assertEqual(env["LINGXI_FM_MANIFEST"], str(self.manifest_path))
        self.assertEqual(env["LINGXI_FM_OUTPUT_DIR"], str(self.output))
        self.assertEqual(self.env["LINGXI_NATIVE_FM_QUALITY"], "0")

    def testScopeAndFreshRunDirectoryRejectSymlinkOrOldRun(self):
        wrong = dict(self.approval, output_root=str(self.root))
        with self.assertRaises(runner.Blocked): self.verify(approvals=[wrong])
        run_dir = self.output / self.manifest["run_id"]
        run_dir.mkdir(mode=0o700)
        raw = run_dir / "C01-1.raw"; raw.write_text("stubraw")
        with self.assertRaises(runner.Blocked): self.verify()
        self.assertFalse(raw.exists())
        raw.symlink_to(self.archive)
        with self.assertRaises(runner.Blocked): self.verify()
        self.assertTrue(self.archive.exists())
        self.assertTrue(raw.is_symlink())

    def testExpiryAndCandidateRestrictions(self):
        expired = dict(self.approval, window_end="2026-10-13T00:00:00Z")
        with self.assertRaises(runner.Blocked): self.verify(approvals=[expired])
        bad = dict(self.manifest, revision="continuation-prefix-v1")
        with self.assertRaises(runner.Blocked): self.verify(bad)
        bad = dict(self.manifest, generation_settings="temperature")
        with self.assertRaises(runner.Blocked): self.verify(bad)

    def testCleanupFailureIsExplicitAndLauncherNeverRuns(self):
        run_dir = self.output / self.manifest["run_id"]
        run_dir.mkdir(mode=0o700)
        raw = run_dir / "C01-1.raw"; raw.write_text("stubraw")
        with patch.object(runner.os, "unlink", side_effect=PermissionError("fixture")):
            with self.assertRaisesRegex(runner.Blocked, "cleanup-blocked"):
                self.verify()
        self.assertTrue(raw.exists())
        self.assertEqual(self.launched, [])

    def testMissingSHAUnsafeRootAndCommandAreRejected(self):
        bad = copy.deepcopy(self.manifest); del bad["identity"]["dev_raw_SHA"]
        with self.assertRaises(runner.Blocked): self.verify(bad)
        bad = dict(self.manifest, command=["swift", "test"])
        with self.assertRaises(runner.Blocked): self.verify(bad)
        self.output.chmod(0o755)
        with self.assertRaises(runner.Blocked): self.verify()
        self.output.chmod(0o700)
        alias = self.root / "alias"; alias.symlink_to(self.output, target_is_directory=True)
        with self.assertRaises(runner.Blocked): runner.private_root(alias)
        self.assertEqual(self.launched, [])

    def testPinsAreActualIndependentFiles(self):
        identity = runner.collect_identity_files(runner.ROOT)
        self.assertEqual(identity["frozen_raw_SHA"], "3d323704d60c08e74b8f25c7768926d1aa94cb3f1d097db1a5b80df85cd0eeea")
        self.assertEqual(identity["frozen_canonical_SHA"], "2a8786530a2fc1081fe133ec766c069197ffab2535e157d1327e54e5730b91e9")
        self.assertTrue(all(len(identity[key]) == 64 for key in runner.SHA_KEYS if key in identity))


if __name__ == "__main__":
    unittest.main()
