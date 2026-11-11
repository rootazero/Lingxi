"""Task1's eight build regressions, retained with repository-local guard paths.
Fake Cargo/wrapper model delegation only; test_cargo_guard covers real locking/memory.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[2] / "Scripts/build-rust-ios.sh"


class CargoBuildTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="lingxi-ios-build-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repository = self.root / "workspace with spaces"
        self.script = self.repository / "apple/ios/Scripts/build-rust-ios.sh"
        self.script.parent.mkdir(parents=True)
        self.script.write_text(SOURCE.read_text())
        (self.repository / "Cargo.toml").touch()
        (self.repository / ".cargo").mkdir()
        (self.repository / ".cargo/config.toml").write_text('[build]\ntarget-dir = "core/target"\n')
        self.controls = self.script.parent
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self.events = self.root / "events.jsonl"
        self.env = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}",
                    "TEST_EVENTS": str(self.events), "TEST_CONTROLS": str(self.controls)}
        self.tool(self.tools / "rustup", """import os
print('aarch64-apple-ios')
if not os.environ.get('TEST_MISSING_TARGET'): print('aarch64-apple-ios-sim')
""")
        self.tool(self.tools / "cargo", """import json, os, sys, time
from pathlib import Path
controls = Path(os.environ['TEST_CONTROLS'])
assert (controls / 'guard-admitted').exists(), 'Cargo ran without guard admission'
with open(os.environ['TEST_EVENTS'], 'a') as log:
    log.write(json.dumps(['cargo-start', *sys.argv[1:]]) + '\\n')
time.sleep(0.05)
code = int(os.environ.get('TEST_CARGO_EXIT', '0'))
if code == 0:
    arguments = sys.argv[1:]
    manifest = Path(arguments[arguments.index('--manifest-path') + 1])
    output = Path(arguments[arguments.index('--target-dir') + 1])
    assert output == manifest.parent / 'core/target'
    target = arguments[arguments.index('--target') + 1]
    archive = output / target / 'release/libffi.a'
    archive.parent.mkdir(parents=True, exist_ok=True)
    archive.write_bytes(b'isolated archive produced by fake Cargo')
with open(os.environ['TEST_EVENTS'], 'a') as log:
    log.write(json.dumps(['cargo-end', *sys.argv[1:]]) + '\\n')
sys.exit(code)
""")
        self.tool(self.controls / "cargo-memory-guard.sh", """import json, os, sys
from pathlib import Path
with open(os.environ['TEST_EVENTS'], 'a') as log: log.write(json.dumps(['guard']) + '\\n')
code = int(os.environ.get('TEST_GUARD_EXIT', '0'))
if code == 0: (Path(os.environ['TEST_CONTROLS']) / 'guard-admitted').touch()
sys.exit(code)
""")
        self.tool(self.controls / "cargo-guarded.sh", """import fcntl, json, os, subprocess, sys
from pathlib import Path
controls = Path(os.environ['TEST_CONTROLS'])
with open(controls / 'fixture.lock', 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    with open(os.environ['TEST_EVENTS'], 'a') as log:
        log.write(json.dumps(['wrapper', *sys.argv[1:]]) + '\\n')
    code = subprocess.call([str(controls / 'cargo-memory-guard.sh')])
    if code == 0: code = subprocess.call(sys.argv[1:])
    (controls / 'guard-admitted').unlink(missing_ok=True)
    sys.exit(code)
""")

    def tool(self, path: Path, body: str) -> None:
        path.write_text(f"#!{sys.executable}\n" + body)
        path.chmod(0o755)

    def run_script(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["bash", str(self.script), *args], env={**self.env, **env},
                              capture_output=True, text=True, timeout=20)

    def read_events(self) -> list[list[str]]:
        return [json.loads(line) for line in self.events.read_text().splitlines()] if self.events.exists() else []

    def test_both_targets_use_wrapper_and_preserve_archive_exports(self) -> None:
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        events = self.read_events()
        self.assertEqual([e[0] for e in events], ["wrapper", "guard", "cargo-start", "cargo-end"] * 2)
        for index, target in [(0, "aarch64-apple-ios"), (4, "aarch64-apple-ios-sim")]:
            args = ["build", "--manifest-path", str(self.repository / "Cargo.toml"),
                    "--package", "ffi", "--release", "--locked", "--offline", "--target-dir", str(self.repository / "core/target"),
                    "--target", target]
            self.assertEqual(events[index], ["wrapper", "cargo", *args])
            self.assertEqual(events[index + 2], ["cargo-start", *args])
        exports = subprocess.run(["bash", "-c", result.stdout + '\nprintf "%s\\n%s\\n" "$LINGXI_IOS_FFI_ARCHIVE" "$LINGXI_IOS_FFI_ARCHIVE_SIMULATOR"'],
                                 capture_output=True, text=True, check=True)
        self.assertEqual(exports.stdout.splitlines(), [str(self.repository / "core/target" / t / "release/libffi.a")
                         for t in ["aarch64-apple-ios", "aarch64-apple-ios-sim"]])

    def test_missing_target_keeps_actionable_error_before_guard_checks(self) -> None:
        (self.controls / "cargo-memory-guard.sh").unlink()
        result = self.run_script(TEST_MISSING_TARGET="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rustup target add aarch64-apple-ios-sim", result.stderr)
        self.assertEqual(self.read_events(), [])

    def test_missing_guard_fails_without_cargo(self) -> None:
        (self.controls / "cargo-memory-guard.sh").unlink()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("guard", result.stderr)
        self.assertEqual(self.read_events(), [])

    def test_missing_wrapper_fails_without_cargo(self) -> None:
        (self.controls / "cargo-guarded.sh").unlink()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("wrapper", result.stderr)
        self.assertEqual(self.read_events(), [])

    def test_guard_failure_stops_before_cargo(self) -> None:
        result = self.run_script(TEST_GUARD_EXIT="37")
        self.assertEqual(result.returncode, 37)
        self.assertEqual([e[0] for e in self.read_events()], ["wrapper", "guard"])
        self.assertNotIn("export LINGXI_IOS_FFI_ARCHIVE=", result.stdout)

    def test_cargo_failure_stops_second_target_and_exports(self) -> None:
        result = self.run_script(TEST_CARGO_EXIT="42")
        self.assertEqual(result.returncode, 42)
        self.assertEqual([e[0] for e in self.read_events()], ["wrapper", "guard", "cargo-start", "cargo-end"])
        self.assertNotIn("export LINGXI_IOS_FFI_ARCHIVE=", result.stdout)

    def test_concurrent_builds_delegate_serialization(self) -> None:
        processes = [subprocess.Popen(["bash", str(self.script)], env=self.env,
                     text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        for process in processes:
            _, error = process.communicate(timeout=20)
            self.assertEqual(process.returncode, 0, error)
        self.assertEqual([e[0] for e in self.read_events()], ["wrapper", "guard", "cargo-start", "cargo-end"] * 4)

    def test_dictionary_path_validation_is_preserved(self) -> None:
        result = self.run_script(str(self.root / "missing.lx"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dictionary is unavailable or not a regular file", result.stderr)
        self.assertEqual(self.read_events(), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
