#!/usr/bin/env python3
"""授权后才启动唯一 Swift 入口；标准库、离线、无自动构建/授权/重试。"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
FILTER = "NativeQualityMeasurementTests.testAuthorizedPhase"
COMMAND = ["swift", "test", "--package-path", "apple/macos", "--filter", FILTER]
PHASES = {"frozen-baseline", "dev-baseline", "dev-candidate", "frozen-final"}
SHA_KEYS = ["frozen_raw_SHA", "frozen_canonical_SHA", "dev_raw_SHA", "dev_canonical_SHA", "policySHA",
            "requestsnapshotSHA", "candidateSHA", "archiveSHA", "headerSHA", "fixture_header_SHA", "prompt_hash"]
MANIFEST_KEYS = {"schema", "run_id", "phase", "revision", "identity", "modelavailability", "authorized_run_ref",
                 "generation_settings", "runnerMode", "deviceRef", "language", "window_start", "window_end",
                 "target", "filter", "command"}
AUTHORIZATION_FILE = ".superpowers/sdd/2026-10-14-fm-continuation-quality/native-authorizations.json"


class Blocked(Exception):
    """只返回固定 blocker code，不回显输入/机器路径/完整底层错误。"""


def sha(data):
    return hashlib.sha256(data).hexdigest()


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def read_json(path):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result: raise Blocked("duplicate-key")
            result[key] = value
        return result
    return json.loads(Path(path).read_bytes(), object_pairs_hook=unique)


def no_symlink(path):
    path = Path(path)
    if not path.is_absolute() or ".." in path.parts: raise Blocked("path")
    for component in [path] + list(path.parents):
        try:
            if stat.S_ISLNK(component.lstat().st_mode): raise Blocked("symlink")
        except FileNotFoundError:
            raise Blocked("missing-path") from None
    return path


def regular(path):
    path = no_symlink(path)
    if not stat.S_ISREG(path.lstat().st_mode): raise Blocked("regular-file")
    return path


def private_root(path):
    path = no_symlink(path)
    mode = path.lstat()
    if not stat.S_ISDIR(mode.st_mode) or stat.S_IMODE(mode.st_mode) != 0o700 or mode.st_uid != os.getuid():
        raise Blocked("private-root")
    return path


def reject_existing_run(root, run_id):
    """kill 后清理仅受控常规 raw；保留目录标记并阻断同 runID 重跑。"""
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try: mode = os.stat(run_id, dir_fd=root_fd, follow_symlinks=False)
        except FileNotFoundError: return
        if not stat.S_ISDIR(mode.st_mode) or mode.st_uid != os.getuid() or stat.S_IMODE(mode.st_mode) != 0o700:
            raise Blocked("old-run-unsafe")
        fd = os.open(run_id, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root_fd)
        try:
            for name in os.listdir(fd):
                if name.endswith(".raw"):
                    info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                    if not re.fullmatch(r"[A-Za-z0-9_-]+-[1-9][0-9]*\.raw", name) or not stat.S_ISREG(info.st_mode):
                        raise Blocked("cleanup-blocked")
                    try: os.unlink(name, dir_fd=fd)
                    except OSError: raise Blocked("cleanup-blocked") from None
        finally: os.close(fd)
        raise Blocked("old-run")
    finally: os.close(root_fd)


def collect_identity_files(root):
    exp = root / "core/tools/experiments"
    fm = exp / "fm_quality"
    frozen = regular(exp / "track_b_cases.json").read_bytes()
    dev = regular(fm / "dev_cases.json").read_bytes()
    policy = regular(fm / "selection_policy.json").read_bytes()
    candidates = regular(fm / "prompt_candidates.json").read_bytes()
    records = regular(fm / "original_requests.json").read_bytes()
    dev_pins = read_json(fm / "dev_pins.json")
    request_pins = read_json(fm / "original_requests.pin.json")
    document = json.loads(frozen)
    frozen_body = {key: document[key] for key in ("schema", "continuation_threshold", "cases", "criteria_vectors")}
    identity = dict(frozen_raw_SHA=sha(frozen), frozen_canonical_SHA=sha(canonical(frozen_body)),
                    dev_raw_SHA=sha(dev), dev_canonical_SHA=sha(canonical(json.loads(dev))), policySHA=sha(policy),
                    candidateSHA=sha(candidates), requestsnapshotSHA=sha(canonical(json.loads(records))))
    if identity["frozen_raw_SHA"] != "3d323704d60c08e74b8f25c7768926d1aa94cb3f1d097db1a5b80df85cd0eeea" or \
       identity["frozen_canonical_SHA"] != "2a8786530a2fc1081fe133ec766c069197ffab2535e157d1327e54e5730b91e9":
        raise Blocked("frozen-pins")
    for actual, pinned in [("dev_raw_SHA", "devRawSHA256"), ("dev_canonical_SHA", "devCanonicalSHA256"),
                           ("policySHA", "policyRawSHA256"), ("candidateSHA", "candidateDefinitionSHA256")]:
        if identity[actual] != dev_pins[pinned]: raise Blocked("dev-pins")
    if identity["requestsnapshotSHA"] != request_pins["requestSnapshotSHA"] or sha(records) != request_pins["recordsSHA"]:
        raise Blocked("request-pins")
    if [sha(canonical([item])) for item in json.loads(records)] != request_pins["requestDigests"]:
        raise Blocked("request-digests")
    headers = [root / "core/crates/ffi/include" / name for name in
               ["lingxi_track_a.h", "lingxi_track_b_ai.h"]]
    # ABI projection 的全部实际头也纳入身份；缺头直接 blocked。
    bridge = root / "apple/macos/Sources/CLingxiTrackA/include/lingxi_track_a_bridge.h"
    identity["fixture_header_SHA"] = sha(canonical([sha(regular(p).read_bytes()) for p in headers + [bridge]]))
    return identity


def probe_actual(args, root):
    result = subprocess.run(args, cwd=root, capture_output=True, text=True, check=False)
    if result.returncode: raise Blocked("provenance-probe")
    return result.stdout.strip()


def timestamp(value):
    try:
        if not isinstance(value, str) or not value.endswith("Z"): raise ValueError()
        return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except (TypeError, ValueError): raise Blocked("time-window") from None


def verify(manifest, *, phase, manifest_path, output_root, root=ROOT, environment=None, probe=None,
           approval_records=None, identity_files=None, buildrecord=None, header=None, now=None):
    """测试可注入只读事实；CLI 始终从实际系统/固定 ledger 采集，环境不能提供身份。"""
    environment = dict(os.environ if environment is None else environment)
    probe = probe or (lambda args: probe_actual(args, root))
    if set(manifest) != MANIFEST_KEYS or manifest["schema"] != "fm-quality-run-v1": raise Blocked("manifest-schema")
    if phase not in PHASES or phase != manifest["phase"]: raise Blocked("phase")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", manifest["run_id"]): raise Blocked("run-id")
    if manifest["revision"] not in {"original", "continuation-prefix-v1", "continuation-columns-v1"}: raise Blocked("revision")
    if phase in {"frozen-baseline", "dev-baseline"} and manifest["revision"] != "original": raise Blocked("baseline-override")
    if phase == "dev-candidate" and manifest["revision"] == "original": raise Blocked("candidate-revision")
    # T5 的 selection lock/三轮尚未实现，final 必须 fail closed，不能提前测一轮冒充 final。
    if phase == "frozen-final": raise Blocked("final-requires-task5")
    if manifest["generation_settings"] != "default" or manifest["runnerMode"] != "provider-only-serial": raise Blocked("settings")
    if manifest["modelavailability"] is not True: raise Blocked("unavailable")
    if manifest["language"] != "zh-CN" or not re.fullmatch(r"device-[A-Za-z0-9_-]+", manifest["deviceRef"]): raise Blocked("device-ref")
    if manifest["target"] != "TrackBTests" or manifest["filter"] != FILTER or manifest["command"] != COMMAND: raise Blocked("command")
    supplied = manifest["identity"]
    required = set(SHA_KEYS + ["source_commit", "buildcommit", "os", "os_build", "sdk", "model_id"])
    if not isinstance(supplied, dict) or set(supplied) != required: raise Blocked("identity-fields")
    if any(not re.fullmatch(r"[0-9a-f]{64}", supplied[key]) for key in SHA_KEYS): raise Blocked("sha")
    if any(not re.fullmatch(r"[0-9a-f]{40}", supplied[key]) for key in ["source_commit", "buildcommit"]): raise Blocked("commit")
    if supplied["model_id"] != "unknown": raise Blocked("unobservable-model-id")
    clean = probe(["git", "status", "--porcelain", "--untracked-files=normal"]) == ""
    if not clean: raise Blocked("dirty-source")
    actual = dict(identity_files if identity_files is not None else collect_identity_files(root))
    actual.update(source_commit=probe(["git", "rev-parse", "HEAD"]), sdk=probe(["xcrun", "--show-sdk-version"]),
                  os=probe(["sw_vers", "-productVersion"]), os_build=probe(["sw_vers", "-buildVersion"]), model_id="unknown")
    record_path = regular(buildrecord or root / "ignored.local/buildrecord.txt")
    record = dict(line.split("=", 1) for line in record_path.read_text().splitlines() if "=" in line)
    archive = regular(Path(environment.get("LINGXI_FFI_ARCHIVE", "")))
    actual_header = regular(header or root / "core/crates/ffi/include/lingxi_track_a.h")
    actual.update(archiveSHA=sha(archive.read_bytes()), headerSHA=sha(actual_header.read_bytes()), buildcommit=record.get("source_commit", ""))
    matches = record.get("source_commit_clean") == "true" and record.get("archive_path") == str(archive) and \
        record.get("archive_sha256") == actual["archiveSHA"] and record.get("header_path") == str(actual_header) and \
        record.get("header_sha256") == actual["headerSHA"]
    if not matches: raise Blocked("build-record")
    if actual["buildcommit"] != actual["source_commit"]:
        if probe(["git", "diff", actual["buildcommit"], actual["source_commit"], "--", "core/Cargo.toml", "core/Cargo.lock", "core/crates"]):
            raise Blocked("build-source-changed")
    if identity_files is None:
        if phase == "dev-candidate":
            configs = read_json(root / "core/tools/experiments/fm_quality/prompt_candidates.json")
            selected = [c for c in configs if c["revision"] == manifest["revision"]]
            if len(selected) != 1 or selected[0]["sdkSettings"] != "default": raise Blocked("candidate")
            actual["prompt_hash"] = sha(canonical(selected[0]))
        else:
            actual["prompt_hash"] = sha(regular(root / "apple/macos/Sources/AIProvider/AIProviderPrompt.swift").read_bytes())
    if actual != supplied: raise Blocked("identity-mismatch")
    output_root = private_root(output_root)
    if approval_records is None:
        # 此文件必须由实际用户批准后独立提供；本 runner 永不创建或补写授权。
        ledger = regular(root / AUTHORIZATION_FILE)
        approval_records = read_json(ledger)
    ref = manifest["authorized_run_ref"]
    if not isinstance(ref, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}", ref): raise Blocked("authorization-ref")
    approvals = [r for r in approval_records if r.get("ref") == ref]
    if len(approvals) != 1: raise Blocked("authorization-scope")
    approval = approvals[0]
    for key, value in dict(run_id=manifest["run_id"], phase=phase, revision=manifest["revision"], source_commit=actual["source_commit"],
                           output_root=str(output_root), window_start=manifest["window_start"], window_end=manifest["window_end"]).items():
        if approval.get(key) != value: raise Blocked("authorization-scope")
    if approval.get("approved_by") != "user" or not approval.get("evidence_ref", "").strip(): raise Blocked("authorization-evidence")
    clock = timestamp(now or datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z"))
    if not timestamp(manifest["window_start"]) <= clock <= timestamp(manifest["window_end"]): raise Blocked("time-window")
    for key, expected in {"LINGXI_FM_PHASE": phase, "LINGXI_FM_MANIFEST": str(manifest_path), "LINGXI_FM_OUTPUT_DIR": str(output_root)}.items():
        if key in environment and environment[key] != expected: raise Blocked("environment-conflict")
    if environment.get("LINGXI_NATIVE_FM_QUALITY", "0") not in {"0", "1"}: raise Blocked("environment-conflict")
    reject_existing_run(output_root, manifest["run_id"])
    return dict(identity=actual, clean=clean, buildRecordMatches=matches, approval=approval,
                outputRoot=str(output_root), manifestPath=str(manifest_path), verifiedAt=clock.isoformat(timespec="microseconds").replace("+00:00", "Z"))


def launch(manifest, verified, manifest_path, output_root, *, root=ROOT, environment=None, launcher=None):
    # 只能接收 verify 的 scope；不重用或修改 caller 的环境字典。
    if not verified.get("clean") or not verified.get("approval") or verified["identity"] != manifest["identity"]:
        raise Blocked("unverified-launch")
    child = dict(os.environ if environment is None else environment)
    child.update(LINGXI_NATIVE_FM_QUALITY="1", LINGXI_FM_PHASE=manifest["phase"],
                 LINGXI_FM_MANIFEST=str(manifest_path), LINGXI_FM_OUTPUT_DIR=str(output_root))
    if launcher is not None: return launcher(COMMAND.copy(), cwd=root, env=child)
    return subprocess.run(COMMAND, cwd=root, env=child, check=False).returncode


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--phase", required=True, choices=sorted(PHASES))
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--verify-only", action="store_true", help="Swift 入口重新读取实际 provenance；不启动测试")
    args = parser.parse_args(argv)
    try:
        path = regular(args.manifest)
        manifest = read_json(path)
        verified = verify(manifest, phase=args.phase, manifest_path=path, output_root=args.output_dir)
        if args.verify_only:
            print(json.dumps(verified, ensure_ascii=False, sort_keys=True))
            return 0
        return launch(manifest, verified, path, args.output_dir)
    except (Blocked, OSError, ValueError, KeyError, TypeError):
        print("blocked: authorization/provenance/artifact guard", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
