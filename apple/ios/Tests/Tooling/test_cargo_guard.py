"""Preserves Task1 gate tests; fixture tools/locks exist ONLY in isolated copies."""
import fcntl
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPTS = Path(__file__).resolve().parents[3] / "Scripts"
HIGH = ('Mach Virtual Memory Statistics: (page size of 16384 bytes)\n'
        'Pages free: 1.\nPages inactive: 262142.\nPages speculative: 1.')
LOW = HIGH.replace('262142.', '1.')


class CargoGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="lingxi-cargo-gate-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.tools = self.root / "tools"
        self.tools.mkdir()
        for name in ["cargo-memory-guard.sh", "cargo-guarded.sh"]:
            # Lock path relocation is a TEST COPY edit, never a production override.
            text = (SCRIPTS / name).read_text().replace('/tmp/lingxi-cargo', str(self.root / 'lingxi-cargo'))
            (self.root / name).write_text(text)
        for name, body in {
            "vm_stat": 'printf "%s\\n" "$LINGXI_VM_FIXTURE"',
            "purge": 'printf "purge\\n" >> "$TEST_EVENTS"; exit 1',
            "sudo": 'printf "sudo %s\\n" "$*" >> "$TEST_EVENTS"; exit 1',
        }.items():
            path = self.tools / name
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)
        self.events = self.root / "events"

    def run_gate(self, fixture: str, *command: str, github: str = "") -> subprocess.CompletedProcess[str]:
        env = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}", "GITHUB_ACTIONS": github,
               "LINGXI_VM_FIXTURE": fixture, "TEST_EVENTS": str(self.events)}
        return subprocess.run(["bash", str(self.root / "cargo-guarded.sh"), *command],
                              env=env, text=True, capture_output=True, timeout=15)

    def test_exact_four_gib_formula_and_command_status(self) -> None:
        result = self.run_gate(HIGH, '/bin/sh', '-c', 'exit 37')
        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertFalse(self.events.exists())

    def test_github_runners_need_two_gib(self) -> None:
        two = HIGH.replace('262142.', '131070.')
        below = HIGH.replace('262142.', '131069.')
        for fixture, github, expected in [(two, 'true', 37), (below, 'true', 1), (two, '', 1)]:
            with self.subTest(github=github, fixture=fixture):
                result = self.run_gate(fixture, '/bin/sh', '-c', 'exit 37', github=github)
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_legacy_entries_forward_to_shared_gate(self) -> None:
        shared = self.root / 'apple/Scripts'
        legacy = self.root / 'apple/ios/Scripts'
        shared.mkdir(parents=True)
        legacy.mkdir(parents=True)
        for name in ['cargo-guarded.sh', 'cargo-memory-guard.sh']:
            (shared / name).write_text((self.root / name).read_text())
            (legacy / name).write_text((SCRIPTS.parent / 'ios/Scripts' / name).read_text())
        for name in ['cargo-guarded.sh', 'cargo-memory-guard.sh']:
            for fixture, expected in [(HIGH, 37), (LOW, 1)]:
                with self.subTest(entry=name, memory=fixture):
                    env = {**os.environ, 'PATH': f"{self.tools}:{os.environ['PATH']}",
                           'LINGXI_VM_FIXTURE': fixture, 'TEST_EVENTS': str(self.events)}
                    result = subprocess.run(['bash', str(legacy / name), '/bin/sh', '-c', 'exit 37'],
                                            env=env, text=True, capture_output=True, timeout=15)
                    self.assertEqual(result.returncode, expected, result.stderr)
        self.assertFalse(self.events.exists())

    def test_malformed_memory_fails_closed(self) -> None:
        for fixture in ['bad vm_stat output', HIGH.replace('Pages inactive:', 'Pages active:')]:
            result = self.run_gate(fixture, '/bin/sh', '-c', 'exit 37')
            self.assertNotIn(result.returncode, [0, 37])
            self.assertIn('memory', result.stderr.lower())
        self.assertFalse(self.events.exists())

    def test_low_memory_never_purges_or_runs_command(self) -> None:
        result = self.run_gate(LOW, '/bin/sh', '-c', 'echo COMMAND_RAN; exit 37')
        self.assertNotIn(result.returncode, [0, 37])
        self.assertIn('4 GiB', result.stderr)
        self.assertNotIn('COMMAND_RAN', result.stdout)
        self.assertFalse(self.events.exists())

    def test_low_memory_does_not_reclaim_before_admission(self) -> None:
        (self.tools / 'vm_stat').write_text('#!/bin/sh\nif [ -f "$TEST_EVENTS" ]; then\n'
                                           'printf "%s\\n" "' + HIGH + '"\nelse\n'
                                           'printf "%s\\n" "$LINGXI_VM_FIXTURE"\nfi\n')
        result = self.run_gate(LOW, '/bin/sh', '-c', 'echo COMMAND_RAN; exit 37')
        self.assertNotIn(result.returncode, [0, 37])
        self.assertNotIn('COMMAND_RAN', result.stdout)
        self.assertFalse(self.events.exists())

    def test_both_locks_held_in_command_and_memory_check(self) -> None:
        paths = [str(self.root / ("lingxi-cargo" + suffix)) for suffix in ['.lock', '-build.lock']]
        probe = ('import fcntl,sys\nblocked=0\n'
                 f'for path in {paths!r}:\n'
                 ' with open(path,"a") as handle:\n'
                 '  try: fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)\n'
                 '  except BlockingIOError: blocked+=1\n'
                 'sys.exit(0 if blocked==2 else 9)\n')
        result = self.run_gate(HIGH, sys.executable, '-I', '-c', probe)
        self.assertEqual(result.returncode, 0, result.stderr)
        # Check locks at vm_stat itself as well, not only after admission.
        vm = self.tools / 'vm_stat'
        vm.write_text(f'#!{sys.executable}\n' + probe.replace('sys.exit(0 if blocked==2 else 9)',
                      f'assert blocked==2\nprint({HIGH!r})'))
        result = self.run_gate(HIGH, '/bin/sh', '-c', 'exit 37')
        self.assertEqual(result.returncode, 37, result.stderr)

    def test_lock_order_matches_existing_macos_tooling(self) -> None:
        # Holding the second lock must not stop the wrapper taking the first.
        with open(self.root / 'lingxi-cargo-build.lock', 'a') as second:
            fcntl.flock(second, fcntl.LOCK_EX)
            env = {**os.environ, 'PATH': f"{self.tools}:{os.environ['PATH']}",
                   'LINGXI_VM_FIXTURE': HIGH, 'TEST_EVENTS': str(self.events)}
            process = subprocess.Popen(['bash', str(self.root / 'cargo-guarded.sh'),
                                        '/bin/sh', '-c', 'exit 37'], env=env,
                                       text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 5
                with open(self.root / 'lingxi-cargo.lock', 'a') as first:
                    while True:
                        try:
                            fcntl.flock(first, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        except BlockingIOError:
                            break
                        fcntl.flock(first, fcntl.LOCK_UN)
                        self.assertIsNone(process.poll(), 'wrapper exited before taking first lock')
                        self.assertLess(time.monotonic(), deadline, 'wrapper did not take first lock')
                        time.sleep(0.01)
                fcntl.flock(second, fcntl.LOCK_UN)
                _, stderr = process.communicate(timeout=5)
                self.assertEqual(process.returncode, 37, stderr)
            finally:
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=5)


if __name__ == '__main__':
    unittest.main(verbosity=2)
