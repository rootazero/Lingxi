"""Preserves Task1 gate tests; fixture tools/locks exist ONLY in isolated copies."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[2] / "Scripts"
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

    def run_gate(self, fixture: str, *command: str) -> subprocess.CompletedProcess[str]:
        env = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}",
               "LINGXI_VM_FIXTURE": fixture, "TEST_EVENTS": str(self.events)}
        return subprocess.run(["bash", str(self.root / "cargo-guarded.sh"), *command],
                              env=env, text=True, capture_output=True, timeout=15)

    def test_exact_four_gib_formula_and_command_status(self) -> None:
        result = self.run_gate(HIGH, '/bin/sh', '-c', 'exit 37')
        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertFalse(self.events.exists())

    def test_malformed_memory_fails_closed(self) -> None:
        for fixture in ['bad vm_stat output', HIGH.replace('Pages inactive:', 'Pages active:')]:
            result = self.run_gate(fixture, '/bin/sh', '-c', 'exit 37')
            self.assertNotIn(result.returncode, [0, 37])
            self.assertIn('memory', result.stderr.lower())
        self.assertFalse(self.events.exists())

    def test_low_memory_only_tries_noninteractive_purge_then_refuses(self) -> None:
        result = self.run_gate(LOW, '/bin/sh', '-c', 'exit 37')
        self.assertNotIn(result.returncode, [0, 37])
        self.assertIn('4 GiB', result.stderr)
        self.assertEqual(self.events.read_text().splitlines(), ['purge', 'sudo -n purge'])

    def test_recheck_after_purge_can_admit_command(self) -> None:
        (self.tools / 'vm_stat').write_text('#!/bin/sh\nif [ -f "$TEST_EVENTS" ]; then\n'
                                           'printf "%s\\n" "' + HIGH + '"\nelse\n'
                                           'printf "%s\\n" "$LINGXI_VM_FIXTURE"\nfi\n')
        result = self.run_gate(LOW, '/bin/sh', '-c', 'exit 37')
        self.assertEqual(result.returncode, 37, result.stderr)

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
        text = (SCRIPTS / 'cargo-guarded.sh').read_text()
        self.assertLess(text.index("'/tmp/lingxi-cargo.lock'"), text.index("'/tmp/lingxi-cargo-build.lock'"))


if __name__ == '__main__':
    unittest.main(verbosity=2)
