#!/usr/bin/env bash
# 隔离的 shell 集成测试：真实 git / Mach-O / ar / codesign，只替换昂贵的 Cargo/Swift 编译。
# wrapper/guard 从共享 Apple 入口复制到隔离仓库；vm_stat 仅在测试子进程 PATH 中替换。
set -euo pipefail
export LINGXI_TEST_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 - "$@" <<'PY'
import hashlib
import json
import os
import plistlib
from pathlib import Path
import signal
import shutil
import subprocess
import tempfile
import unittest
from xml.etree import ElementTree

# A background shell can inherit ignored SIGINT; install subprocesses must still exercise INT traps.
signal.signal(signal.SIGINT, signal.default_int_handler)

SCRIPTS = Path(os.environ['LINGXI_TEST_SCRIPTS'])
REAL_CODESIGN = shutil.which('codesign')
REAL_CP = shutil.which('cp')
REAL_MV = shutil.which('mv')

class ReleaseGates(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='lingxi-release-test-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.repo = self.root / 'repo'
        self.scripts = self.repo / 'apple/macos/Scripts'
        self.scripts.mkdir(parents=True)
        for src in SCRIPTS.glob('*.sh'):
            if not src.name.startswith('test-'):
                shutil.copy2(src, self.scripts / src.name)
        shutil.copy2(SCRIPTS / 'validate-emoji-resource.py', self.scripts / 'validate-emoji-resource.py')
        shutil.copy2(SCRIPTS / 'verify-voice-metadata.py', self.scripts / 'verify-voice-metadata.py')
        shutil.copy2(SCRIPTS / 'prepare-local-context-model.py', self.scripts / 'prepare-local-context-model.py')
        shutil.copytree(SCRIPTS.parent / 'Resources', self.repo / 'apple/macos/Resources')
        shutil.copytree(SCRIPTS.parents[1] / 'Scripts', self.repo / 'apple/Scripts')
        self.script = self.scripts / 'build-input-method.sh'
        self.verifier = self.scripts / 'verify-navigation-bundle.sh'
        app = self.repo / 'apple/macos/Sources/MacInputMethodApp'
        shutil.copytree(SCRIPTS.parent / 'Sources/MacInputMethodApp/Localization', app / 'Localization')
        shutil.copy2(SCRIPTS.parent / 'Sources/MacInputMethodApp/Info.plist', app / 'Info.plist')
        shutil.copy2(SCRIPTS.parent / 'LingxiHost.entitlements', self.repo / 'apple/macos/LingxiHost.entitlements')
        shutil.copytree(SCRIPTS.parent / 'Sources/MacInputMethodApp/Resources', app / 'Resources')
        shutil.copytree(SCRIPTS.parents[2] / 'design', self.repo / 'design')
        (self.repo / 'apple/macos/Package.swift').write_text('// fixture\n')
        header = self.repo / 'core/crates/ffi/include/lingxi_track_a.h'
        header.parent.mkdir(parents=True)
        header.write_text('int lx_host_query_slice(void);\nint lx_host_set_view(void);\n')
        self.archive = self.repo / 'core/target/release/libffi.a'
        self.archive.parent.mkdir(parents=True)
        out = self.repo / 'core/data/out'
        out.mkdir(parents=True)
        (out / 'seed.lx').write_text('fixture seed\n')
        (out / 'NOTICE-seed.txt').write_text('fixture notice\n')
        (out / 'english-words.tsv').write_text(
            '# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\n'
            'apple\tapple\t-\trank-fallback\tesdb\tesdb-50\n'
            'application\tapplication\t-\trank-fallback\tesdb,cspell-software-terms\tesdb-40,cspell-software-terms\n'
        )
        (out / 'emoji-annotations.tsv').write_text('# lingxi-emoji-resource-v1 word emoji\nhaha\t😄\n')
        (out / 'emoji-search.tsv').write_text('# lingxi-emoji-search-resource-v1 id category zh en aliases text\n1f604\temoji\t笑\tgrinning\txiao\t😄\n')
        (out / 'NOTICE-emoji.txt').write_text('UNICODE LICENSE V3\nUnicode CLDR release-47\n')
        # Authored structural fixture, never a production stroke resource.
        characters = [chr(0x4E00 + index) for index in range(8105)]
        table = ''.join(f'{char}\th\n' for char in characters).encode('utf-8')
        (out / 'aux-strokes.tsv').write_bytes(table)
        (out / 'aux-strokes-manifest.json').write_text(json.dumps({
            'format': 1, 'word_rule': 'stroke', 'synthetic_fixture': True,
            'table_sha256': hashlib.sha256(table).hexdigest(),
            'characters': {char: 'synthetic-packaging-only' for char in characters},
            'regional_differences': {},
            'counts': {'coded': 8105, 'mainland': 8105, 'required_mainland': 8105,
                       'cns_supplement': 0, 'missing_mainland': 0, 'ambiguous_cns_omitted': 0,
                       'regional_overlap': 0, 'regional_sequence_differences': 0,
                       'regional_code_differences': 0},
        }))
        for name in ['NOTICE-auxiliary.txt', 'LICENSE-OFL-1.1.txt']:
            (out / name).write_text('Original synthetic packaging fixture; not official stroke data.\n')
        auxiliary_tools = self.repo / 'core/tools/auxiliary'
        auxiliary_tools.mkdir(parents=True)
        shutil.copy2(SCRIPTS.parent / 'Tests/Fixtures/verify-synthetic-auxiliary.py', auxiliary_tools / 'verify_strokes.py')
        levels = self.repo / 'core/data/levels'
        levels.mkdir(parents=True)
        (levels / 'levels-en.tsv').write_text('A1\tapple\nB2\tstatistics\n')
        (levels / 'NOTICE-levels-en.txt').write_text('CEFR-J 1.5 attribution\nOctanove 1.0 CC BY-SA 4.0\n')
        source = self.root / 'fixture.c'
        source.write_text('int lx_host_query_slice(void){return 0;}\nint lx_host_set_view(void){return 0;}\nint main(void){return 0;}\n')
        self.exe = self.root / 'LingxiHost'
        self.cmd(['clang', str(source), '-o', str(self.exe)])
        self.voice = self.repo / 'apple/macos/.build/voice-helper/LingxiVoiceHelper'
        (self.scripts / 'build-voice-helper.sh').write_text(
            'set -eu\nmkdir -p "$TEST_REPO/apple/macos/.build/voice-helper"\n'
            'cp "$TEST_EXE" "$TEST_REPO/apple/macos/.build/voice-helper/LingxiVoiceHelper"\n')
        obj = self.root / 'fixture.o'
        self.cmd(['clang', '-c', str(source), '-o', str(obj)])
        self.template = self.root / 'libffi.a'
        self.cmd(['ar', 'rcs', str(self.template), str(obj)])
        shutil.copy2(self.template, self.archive)
        self.install = self.root / 'install'
        old = self.install / 'Lingxi.app/Contents'
        old.mkdir(parents=True)
        (old / 'old-marker').write_text('KEEP OLD INSTALL\n')
        (self.repo / '.gitignore').write_text('/core/target/\n/core/data/\n/apple/macos/.build/\n/apple/macos/dist/\n')
        official = SCRIPTS.parents[2] / 'core/crates/engine/src/emoji/official.rs'
        target_official = self.repo / 'core/crates/engine/src/emoji/official.rs'
        target_official.parent.mkdir(parents=True)
        shutil.copy2(official, target_official)
        # Disable detached Git maintenance so fixture metadata stays synchronous at cleanup.
        # Production build/signing commands remain real.
        for args in [['init', '-q'], ['config', 'maintenance.auto', 'false'], ['config', 'gc.auto', '0'], ['config', 'user.name', 'release-test'], ['config', 'user.email', 'release@example.invalid'], ['add', '.'], ['commit', '-qm', 'fixture']]:
            self.git(*args)
        self.tools = self.root / 'tools'
        self.tools.mkdir()
        self.env = os.environ.copy()
        self.env.update(PATH=str(self.tools) + ':' + os.environ['PATH'], LINGXI_INSTALL_ROOT=str(self.install),
                        LINGXI_DICTIONARY_CHANNEL_URL='https://example.org/channels/stable.json',
                        TEST_REPO=str(self.repo), TEST_EXE=str(self.exe), TEST_ARCHIVE=str(self.template),
                        TEST_LOG=str(self.root / 'events'), TEST_CODESIGN=REAL_CODESIGN, TEST_CP=REAL_CP, TEST_MV=REAL_MV)
        self.tool('vm_stat', "printf 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\\nPages free: 1048576.\\nPages inactive: 0.\\nPages speculative: 0.\\n'\n")
        self.tool('cargo', '''echo "cargo $*" >> "$TEST_LOG"
[[ "$*" == "build -p ffi --release --locked --offline --target-dir $TEST_REPO/core/target" ]] || exit 91
[[ "${TEST_CARGO_FAIL:-0}" == 0 ]] || exit 92
cp "$TEST_ARCHIVE" "$TEST_REPO/core/target/release/libffi.a"
''')
        self.tool('swift', '''if [[ "$*" == --version ]]; then echo 'Swift fixture'; exit; fi
if [[ "$*" == *--show-bin-path* ]]; then echo "$TEST_REPO/apple/macos/.build/release"; exit; fi
echo "swift $*" >> "$TEST_LOG"
[[ ! -e "$TEST_REPO/apple/macos/.build/release/LingxiHost" ]] || exit 97
[[ -f "$TEST_REPO/core/target/release/libffi.a" ]] || exit 93
mkdir -p "$TEST_REPO/apple/macos/.build/release"
cp "$TEST_EXE" "$TEST_REPO/apple/macos/.build/release/LingxiHost"
if [[ "${TEST_MUTATE_SOURCE:-0}" == 1 ]]; then echo changed >> "$TEST_REPO/apple/macos/Package.swift"; fi
if [[ "${TEST_MUTATE_ARCHIVE:-0}" == 1 ]]; then echo changed >> "$TEST_REPO/core/target/release/libffi.a"; fi
''')
        self.tool('codesign', '''if [[ "$*" == *--force* && "${TEST_SIGN_FAIL:-0}" == 1 ]]; then exit 98; fi
if [[ "$*" == *--verify* && "$*" == *.staged.* ]]; then
  if [[ "${TEST_STAGE_FAIL:-0}" == 1 ]]; then exit 94; fi
  if [[ "${TEST_STAGE_SIGNAL:-}" != "" ]]; then kill -"$TEST_STAGE_SIGNAL" "$TEST_BUILD_PID"; exit 94; fi
fi
if [[ "$*" == *--verify* && "$*" == *"$LINGXI_INSTALL_ROOT/Lingxi.app"* && "${TEST_POST_FAIL:-0}" == 1 ]]; then exit 95; fi
exec "$TEST_CODESIGN" "$@"
''')
        self.tool('cp', '''if [[ "$*" == *.staged.* && "${TEST_COPY_FAIL:-0}" == 1 ]]; then exit 96; fi
"$TEST_CP" "$@"
if [[ -n "${TEST_FORBIDDEN_RESOURCE:-}" && "${@: -1}" == */Contents/Resources/MenuBarIcon.tiff ]]; then
  printf 'stale generated dictionary sidecar\\n' > "$(dirname "${@: -1}")/${TEST_FORBIDDEN_RESOURCE}"
fi
''')
        self.tool('mv', '''"$TEST_MV" "$@" || exit $?
if [[ "${@: -1}" == *.snapshot.* && "${TEST_SWAP_SIGNAL:-}" != "" ]]; then kill -"$TEST_SWAP_SIGNAL" "$TEST_BUILD_PID"; fi
''')

    def cmd(self, args, **kw):
        return subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True, **kw).stdout

    def app_version(self):
        plist = self.repo / 'apple/macos/Sources/MacInputMethodApp/Info.plist'
        return plistlib.loads(plist.read_bytes())['CFBundleShortVersionString']

    def git(self, *args):
        return self.cmd(['git', '-C', str(self.repo), *args])

    def tool(self, name, body):
        path = self.tools / name
        path.write_text('#!/bin/bash\nset -eu\n' + body)
        path.chmod(0o755)

    def run_build(self, *args, **env):
        e = dict(self.env, **env)
        return subprocess.run(['bash', '-c', 'export TEST_BUILD_PID=$$; exec bash "$@"', 'test', str(self.script), *args],
                              env=e, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)

    @property
    def manifest(self):
        return self.repo / 'apple/macos/dist/Lingxi.app/Contents/Resources/navigation-build.json'

    def good_build(self):
        result = self.run_build('--no-sign')
        self.assertEqual(result.returncode, 0, result.stdout)
        return json.loads(self.manifest.read_text())

    def reuse(self, *args, **env):
        return self.run_build('--no-build', '--bin-dir', str(self.repo / 'apple/macos/.build/release'),
                              '--manifest', str(self.root / 'receipt.json'), *args, **env)

    def save_receipt(self):
        self.good_build()
        shutil.copy2(self.manifest, self.root / 'receipt.json')

    def assert_old(self):
        self.assertEqual((self.install / 'Lingxi.app/Contents/old-marker').read_text(), 'KEEP OLD INSTALL\n')
        self.assertEqual(sorted(p.name for p in self.install.iterdir()), ['Lingxi.app'])

    def test_normal_build_rebuilds_archive_before_swift_and_records_provenance(self):
        self.archive.write_text('stale archive')
        manifest = self.good_build()
        events = (self.root / 'events').read_text().splitlines()
        self.assertTrue(events[0].startswith('cargo build -p ffi --release '), events)
        self.assertTrue(events[1].startswith('swift build '), events)
        gate = manifest['provenance']
        self.assertEqual(gate['rustProfile'], 'release')
        self.assertEqual(gate['cargoCommand'], 'cargo build -p ffi --release --locked --offline --target-dir core/target')
        self.assertEqual(gate['archiveSha256'], hashlib.sha256(self.archive.read_bytes()).hexdigest())
        for field, name in [('wrapperSha256', 'cargo-guarded.sh'), ('guardSha256', 'cargo-memory-guard.sh')]:
            self.assertEqual(gate[field], hashlib.sha256((self.repo / 'apple/Scripts' / name).read_bytes()).hexdigest())
        self.assertEqual(gate['commit'], self.git('rev-parse', 'HEAD').strip())
        self.assertTrue(gate['rustToolchain'])
        # 已有 Swift 产物不能使 SwiftPM 跳过外部 staticlib 的重新链接。
        self.good_build()

    def test_default_build_produces_system_dmg_with_embedded_signed_payload(self):
        dist = self.repo / 'apple/macos/dist'
        dist.mkdir(parents=True)
        (dist / 'Lingxi-old.pkg').write_bytes(b'stale standalone package')
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout)
        images = list((self.repo / 'apple/macos/dist').glob('Lingxi-*.dmg'))
        self.assertEqual(len(images), 1, result.stdout)
        self.assertEqual(list((self.repo / 'apple/macos/dist').glob('Lingxi-*.pkg')), [])
        image = images[0]
        # Match make-installer-dmg.sh. macOS refuses mount points on external volumes.
        mounted = Path(tempfile.mkdtemp(dir='/tmp', prefix='lingxi-test-mount.'))
        attached = False
        try:
            self.cmd(['hdiutil', 'attach', '-readonly', '-nobrowse', '-mountpoint', str(mounted), str(image)])
            attached = True
            self.assertEqual(sorted(p.name for p in mounted.iterdir() if not p.name.startswith('.')),
                             sorted(['README-安装说明.txt', '许可与来源'] + [p.name for p in mounted.glob('*.pkg')]))
            packages = list(mounted.glob('*.pkg'))
            self.assertEqual(len(packages), 1)
            package = packages[0]
            finder_info = bytes.fromhex(self.cmd(['/usr/bin/xattr', '-px', 'com.apple.FinderInfo', str(package)]))
            self.assertTrue(int.from_bytes(finder_info[8:10], 'big') & 0x0400)
            icon_fork = Path(str(package) + '/..namedfork/rsrc').read_bytes()
            self.assertGreater(len(icon_fork), 0)
            volume_attributes = self.cmd(['/usr/bin/GetFileInfo', '-a', str(mounted)]).strip()
            self.assertIn('C', volume_attributes)
            volume_icon = mounted / '.VolumeIcon.icns'
            self.assertEqual(volume_icon.read_bytes(),
                             (self.manifest.parents[2] / 'Contents/Resources/AppIcon.icns').read_bytes())
            expanded = self.root / 'expanded'
            self.cmd(['pkgutil', '--expand-full', str(package), str(expanded)])
            distribution = ElementTree.parse(expanded / 'Distribution').getroot()
            self.assertEqual(distribution.find('domains').attrib, {
                'enable_anywhere': 'false', 'enable_currentUserHome': 'false', 'enable_localSystem': 'true',
            })
            self.assertEqual(distribution.find('allowed-os-versions/os-version').get('min'), '26.0')
            component = expanded / 'Lingxi-component.pkg'
            info = ElementTree.parse(component / 'PackageInfo').getroot()
            self.assertEqual(info.get('identifier'), 'com.lingxi.inputmethod.TrackA.pkg')
            self.assertEqual(info.get('version'), self.app_version())
            self.assertEqual(info.get('install-location'), '/')
            self.assertIsNone(info.find('scripts'))
            self.assertEqual(len(info.findall('bundle')), 1)
            self.assertEqual(info.find('bundle').get('path'), './Library/Input Methods/Lingxi.app')
            # Reinstalling the same version still replaces the whole bundle.
            self.assertEqual(len(info.findall('upgrade-bundle/bundle')), 1)
            self.assertEqual(len(info.findall('strict-identifier/bundle')), 1)
            self.assertEqual(info.get('relocatable'), 'false')
            self.assertEqual(len(info.findall('relocate/bundle')), 0)
            self.assertEqual(len(info.findall('bundle-version/bundle')), 0)
            self.assertEqual(len(info.findall('update-bundle/bundle')), 0)
            payload = component / 'Payload'
            bundled = payload / 'Library/Input Methods/Lingxi.app'
            original = self.manifest.parents[2]
            with (bundled / 'Contents/Info.plist').open('rb') as source:
                metadata = plistlib.load(source)
            self.assertEqual(metadata['CFBundleName'], '灵犀')
            self.assertEqual(metadata['CFBundleDisplayName'], '灵犀')
            for locale in ['en', 'zh-Hans']:
                strings = bundled / f'Contents/Resources/{locale}.lproj/InfoPlist.strings'
                self.assertIn('"CFBundleName" = "灵犀";', strings.read_text())
                self.assertIn('"CFBundleDisplayName" = "灵犀";', strings.read_text())
            self.assertEqual(distribution.findtext('title'), '灵犀')
            actual_files = sorted(str(p.relative_to(payload)) for p in payload.rglob('*') if p.is_file())
            expected_files = sorted('Library/Input Methods/Lingxi.app/' + str(p.relative_to(original))
                                    for p in original.rglob('*') if p.is_file())
            self.assertEqual(actual_files, expected_files)
            for path in original.rglob('*'):
                if path.is_file():
                    self.assertEqual(path.read_bytes(), (bundled / path.relative_to(original)).read_bytes())
            self.cmd([REAL_CODESIGN, '--verify', '--deep', '--strict', str(bundled)])
            notices = sorted(p.relative_to(self.manifest.parent) for p in self.manifest.parent.rglob('*')
                             if p.is_file() and (p.name.startswith(('NOTICE', 'LICENSE')) or p.name == 'ORT-ThirdPartyNotices.txt'))
            self.assertEqual(sorted(p.relative_to(mounted / '许可与来源') for p in (mounted / '许可与来源').rglob('*') if p.is_file()), notices)
            for name in notices:
                self.assertEqual((mounted / '许可与来源' / name).read_bytes(), (self.manifest.parent / name).read_bytes())
            readme = (mounted / 'README-安装说明.txt').read_text()
            self.assertIn(package.name, readme)
            self.assertIn(self.app_version(), readme)
            self.assertIn('macOS 26.0', readme)
            self.assertIn('/Library/Input Methods/Lingxi.app', readme)
            self.assertIn('请求管理员授权', readme)
            self.assertIn(self.git('rev-parse', 'HEAD').strip(), readme)
        finally:
            if attached:
                self.cmd(['hdiutil', 'detach', '-quiet', str(mounted)])
            mounted.rmdir()
        self.assert_old()  # Packaging never installs into the live user directory.

    def test_dictionary_bundling_flags_are_rejected(self):
        result = self.run_build('--full-dictionaries', str(self.repo / 'core/data/out'))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('independent distribution', result.stdout)

    def test_voice_usage_descriptions_reject_missing_empty_and_wrong_types_before_build(self):
        path = self.repo / 'apple/macos/Sources/MacInputMethodApp/Info.plist'
        original = path.read_bytes()
        for key in ['NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription']:
            for value in [None, '', '   ', True, 42]:
                with self.subTest(key=key, value=value):
                    info = plistlib.loads(original)
                    if value is None:
                        info.pop(key)
                    else:
                        info[key] = value
                    path.write_bytes(plistlib.dumps(info))
                    result = self.run_build('--no-sign', '--allow-dirty')
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(key, result.stdout)
                    self.assertFalse((self.root / 'events').exists(), result.stdout)
        path.write_bytes(original)

    def test_voice_entitlements_reject_missing_false_and_wrong_types_before_build(self):
        path = self.repo / 'apple/macos/LingxiHost.entitlements'
        original = path.read_bytes()
        for key in ['com.apple.security.device.audio-input', 'com.apple.security.personal-information.speech-recognition']:
            for value in [None, False, 'true', 1]:
                with self.subTest(key=key, value=value):
                    metadata = plistlib.loads(original)
                    if value is None:
                        metadata.pop(key)
                    else:
                        metadata[key] = value
                    path.write_bytes(plistlib.dumps(metadata))
                    result = self.run_build('--app-only', '--allow-dirty')
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(key, result.stdout)
                    self.assertFalse((self.root / 'events').exists(), result.stdout)
        path.unlink()
        result = self.run_build('--app-only', '--allow-dirty')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('LingxiHost.entitlements', result.stdout)
        self.assertFalse((self.root / 'events').exists(), result.stdout)

    def test_voice_bundle_usage_semantics_reject_fresh_manifest(self):
        self.good_build()
        bundle = self.manifest.parents[2]
        path = bundle / 'Contents/Info.plist'
        original = path.read_bytes()
        for key in ['NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription']:
            for value in [None, '', True]:
                with self.subTest(key=key, value=value):
                    metadata = plistlib.loads(original)
                    if value is None:
                        metadata.pop(key)
                    else:
                        metadata[key] = value
                    path.write_bytes(plistlib.dumps(metadata))
                    fresh = self.root / 'fresh.json'
                    self.cmd(['bash', str(self.verifier), '--emit-manifest', '--bundle', str(bundle),
                              '--manifest', str(fresh), '--repo-root', str(self.repo), '--archive', str(self.archive)])
                    result = subprocess.run(['bash', str(self.verifier), '--bundle', str(bundle),
                                             '--manifest', str(fresh), '--repo-root', str(self.repo),
                                             '--archive', str(self.archive)], text=True,
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(key, result.stdout)
        path.write_bytes(original)

    def test_voice_host_signature_crosses_linkedit_page_and_rejects_tampering(self):
        # Leave less than one entitlement blob of space in the first __LINKEDIT page.
        source = self.root / 'fixture.c'
        source.write_text(source.read_text() + 'int pad' + 'a' * 7500 + ' = 1;\n')
        self.cmd(['clang', '-arch', 'arm64', str(source), '-o', str(self.exe)])
        result = self.run_build('--app-only')
        self.assertEqual(result.returncode, 0, result.stdout)
        bundle = self.manifest.parents[2]
        self.cmd([REAL_CODESIGN, '--verify', '--strict', str(bundle)])
        shutil.copy2(self.manifest, self.root / 'receipt.json')
        reuse = self.reuse('--app-only')
        self.assertEqual(reuse.returncode, 0, reuse.stdout)
        built = self.repo / 'apple/macos/.build/release/LingxiHost'
        data = built.read_bytes()
        self.assertIn(b'pad' + b'a' * 7500, data)
        built.write_bytes(data.replace(b'pad' + b'a' * 7500, b'bad' + b'a' * 7500, 1))
        rejected = self.reuse('--app-only')
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn('executable sha256', rejected.stdout)

    def test_voice_signed_entitlements_are_inspected_even_after_valid_resigning(self):
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout)
        bundle = self.manifest.parents[2]
        source = self.repo / 'apple/macos/LingxiHost.entitlements'
        original = plistlib.loads(source.read_bytes())
        for key in original:
            for value in [None, False, 'true', 1]:
                with self.subTest(key=key, value=value):
                    metadata = dict(original)
                    if value is None:
                        metadata.pop(key)
                    else:
                        metadata[key] = value
                    path = self.root / 'bad.entitlements'
                    path.write_bytes(plistlib.dumps(metadata))
                    self.cmd([REAL_CODESIGN, '--force', '--sign', '-', '--timestamp=none', '--pagesize', '4096',
                              '--entitlements', str(path), str(bundle)])
                    self.cmd([REAL_CODESIGN, '--verify', '--strict', str(bundle)])
                    result = subprocess.run(['bash', str(self.verifier), '--bundle', str(bundle),
                                             '--manifest', str(self.manifest), '--repo-root', str(self.repo),
                                             '--archive', str(self.archive), '--require-signature'], text=True,
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(key, result.stdout)

    def test_external_dictionary_inputs_do_not_gate_app_build(self):
        shutil.rmtree(self.repo / 'core/data/out')
        self.good_build()
        self.assertFalse(list(self.manifest.parent.glob('*.lx')))
        self.assertFalse(list(self.manifest.parent.glob('*.tsv')))

    def test_missing_icon_blocks_build_before_compilation(self):
        resources = self.repo / 'apple/macos/Sources/MacInputMethodApp/Resources'
        for name in ['AppIcon.icns', 'MenuBarIcon.tiff']:
            with self.subTest(icon=name):
                path = resources / name
                original = path.read_bytes()
                path.unlink()
                try:
                    result = self.run_build('--no-sign', '--allow-dirty')
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn('缺少图标资源', result.stdout)
                    self.assertIn(name, result.stdout)
                    self.assertFalse((self.root / 'events').exists(), result.stdout)
                finally:
                    path.write_bytes(original)

    def test_stale_icon_is_rejected_before_compilation(self):
        source = self.repo / 'design/logo-app-icon.svg'
        original = source.read_text()
        # 在图标最上层盖一块全幅红色，模拟「改了 SVG 却没重新生成图标」。
        # 不改具体色标：色标可能落在被圆角裁掉的区域，渲染结果不变，测试就会失效。
        stale = original.replace('</svg>', '<rect width="1024" height="1024" fill="#FF0000"/>\n</svg>')
        self.assertNotEqual(stale, original)
        source.write_text(stale)
        result = self.run_build('--no-sign', '--allow-dirty')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('图标与 SVG 不一致', result.stdout)
        self.assertFalse((self.root / 'events').exists(), result.stdout)

    def test_build_rejects_auxiliary_metadata_and_notices_in_bundle(self):
        for name in ['aux-strokes-manifest.json', 'aux-strokes-metadata.json',
                     'wanxiang-metadata.json', 'moqi-metadata.json', 'NOTICE-wanxiang.txt',
                     'NOTICE-moqi.txt', 'NOTICE-auxiliary.txt', 'manifest.json',
                     'dictionary-manifest.json', 'NOTICE-base.txt']:
            with self.subTest(name=name):
                result = self.run_build('--no-sign', TEST_FORBIDDEN_RESOURCE=name)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn('词库不得编译打包进 App', result.stdout)

    def test_verifier_rejects_dictionary_assets_in_bundle(self):
        self.good_build()
        for name in ['base.lx', 'domain.lx', 'aux-strokes.tsv', 'emoji-search.tsv', 'levels-en.tsv']:
            path = self.manifest.parent / name
            path.write_text('unexpected dictionary')
            result = subprocess.run(['/bin/bash', str(self.verifier), '--bundle', str(self.manifest.parents[2]),
                                     '--manifest', str(self.manifest), '--repo-root', str(self.repo),
                                     '--archive', str(self.archive)], text=True, capture_output=True, timeout=60)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn(name, result.stdout + result.stderr)
            path.unlink()

    def test_search_resource_validator_accepts_optional_metadata_and_rejects_bad_ids(self):
        resource = self.repo / 'core/data/out/emoji-search.tsv'
        resource.write_text('# lingxi-emoji-search-resource-v1 id category zh en aliases text\n1f604\temoji\t\tgrinning\t\t😄\n')
        command = ['python3', str(self.scripts / 'validate-emoji-resource.py'), '--search',
                   '--repo-root', str(self.repo), '--resource', str(resource)]
        result = subprocess.run(command, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        resource.write_text('# lingxi-emoji-search-resource-v1 id category zh en aliases text\n1f604\temoji\t笑\tlaugh\t\t😄\n1f604\temoji\t笑\tlaugh\t\t😄\n')
        result = subprocess.run(command, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('sorted uniquely', result.stderr)

    def test_release_channel_must_be_explicit_https(self):
        for channel in ['', 'http://example.org/stable.json', 'https://user:password@example.org/stable.json']:
            result = self.run_build('--no-sign', LINGXI_DICTIONARY_CHANNEL_URL=channel)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('LINGXI_DICTIONARY_CHANNEL_URL', result.stdout)

    def test_manual_dictionaries_are_limited_to_local_app_builds(self):
        result = self.run_build('--manual-dictionaries', LINGXI_DICTIONARY_CHANNEL_URL='')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('--app-only', result.stdout)
        result = self.run_build('--app-only', '--manual-dictionaries', LINGXI_DICTIONARY_CHANNEL_URL='')
        self.assertEqual(result.returncode, 0, result.stdout)
        with (self.manifest.parents[1] / 'Info.plist').open('rb') as file:
            self.assertNotIn('LingxiDictionaryChannelURL', plistlib.load(file))
        result = subprocess.run(['/bin/bash', str(self.verifier), '--bundle', str(self.manifest.parents[2]),
                                 '--manifest', str(self.manifest), '--repo-root', str(self.repo)],
                                text=True, capture_output=True, timeout=60)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('HTTPS', result.stdout + result.stderr)

    def test_channel_is_present_in_packaged_info(self):
        self.good_build()
        with (self.manifest.parents[1] / 'Info.plist').open('rb') as file:
            self.assertEqual(plistlib.load(file)['LingxiDictionaryChannelURL'],
                             'https://example.org/channels/stable.json')

    def test_validator_rejects_practical_shrunken_limits(self):
        resource = self.repo / 'core/data/out/emoji-annotations.tsv'
        validator = self.scripts / 'validate-emoji-resource.py'
        for option in [
            ['--max-file-bytes', '10'],
            ['--max-rows', '0'],
            ['--max-word-bytes', '2'],
            ['--max-emoji-bytes', '3'],
        ]:
            with self.subTest(option=option):
                result = subprocess.run([
                    'python3', str(validator), '--repo-root', str(self.repo),
                    '--resource', str(resource), *option,
                ], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
                self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_bundle_icon_hash_tampering_is_rejected(self):
        self.good_build()
        bundle = self.manifest.parents[2]
        for name, label in [('AppIcon.icns', 'AppIcon'), ('MenuBarIcon.tiff', 'MenuBarIcon')]:
            with self.subTest(icon=name):
                path = self.manifest.parent / name
                original = path.read_bytes()
                path.write_bytes(original + b'tampered')
                try:
                    result = subprocess.run(['/bin/bash', str(self.verifier), '--bundle', str(bundle),
                                             '--manifest', str(self.manifest), '--repo-root', str(self.repo),
                                             '--archive', str(self.archive)],
                                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(label + ' sha256 不一致', result.stdout)
                finally:
                    path.write_bytes(original)

    def test_receipt_has_no_dictionary_hashes(self):
        receipt = self.good_build()
        for key in ['seedSha256', 'baseSha256', 'englishWordsSha256', 'emojiAnnotationsSha256', 'levelsSha256']:
            self.assertNotIn(key, receipt['generated'])

    def test_cargo_failure_never_links_or_installs(self):
        result = self.run_build('--install', TEST_CARGO_FAIL='1')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn('swift ', (self.root / 'events').read_text())
        self.assert_old()

    def test_voice_helper_is_required_and_bound_to_receipt(self):
        self.save_receipt()
        generated = json.loads(self.manifest.read_text())['generated']
        self.assertIn('voiceHelperUnsignedSha256', generated)
        bundled = self.manifest.parents[1] / 'Helpers/LingxiVoiceHelper'
        self.assertTrue(bundled.is_file())
        for target in [bundled, self.voice]:
            for replacement in [None, '/usr/bin/true']:
                with self.subTest(target=target.name, bundled=target == bundled, replacement=replacement):
                    target.unlink(missing_ok=True)
                    if replacement:
                        shutil.copy(replacement, target)
                    if target == bundled:
                        result = subprocess.run(['bash', str(self.verifier), '--bundle', str(self.manifest.parents[2]),
                                                 '--manifest', str(self.manifest), '--repo-root', str(self.repo),
                                                 '--archive', str(self.archive)], text=True, stdout=subprocess.PIPE,
                                                stderr=subprocess.STDOUT, timeout=60)
                    else:
                        result = self.reuse('--no-sign')
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn('语音 helper', result.stdout)

    def test_no_build_accepts_only_registered_receipt(self):
        self.save_receipt()
        result = self.reuse('--no-sign')
        self.assertEqual(result.returncode, 0, result.stdout)
        # 即便保留 gate 字段，改写 receipt 也无法重新登记。
        original = (self.root / 'receipt.json').read_bytes()
        tampered = json.loads(original)
        tampered['producer']['swift'] = 'tampered'
        (self.root / 'receipt.json').write_text(json.dumps(tampered))
        self.assertNotEqual(self.reuse('--no-sign').returncode, 0)
        (self.root / 'receipt.json').write_bytes(original)
        # 同样磁盘产物现场 emit：不是 gate 事先登记的 receipt。
        forged = self.root / 'forged.json'
        self.cmd(['bash', str(self.verifier), '--emit-manifest', '--bundle', str(self.manifest.parents[2]),
                  '--manifest', str(forged), '--repo-root', str(self.repo), '--archive', str(self.archive)])
        shutil.copy2(forged, self.root / 'receipt.json')
        result = self.reuse('--no-sign')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('receipt', result.stdout)

    def test_receipt_rejects_new_head_archive_header_and_binary(self):
        self.save_receipt()
        for path in [self.archive, self.repo / 'core/crates/ffi/include/lingxi_track_a.h', self.repo / 'apple/macos/.build/release/LingxiHost']:
            original = path.read_bytes()
            path.write_bytes(original + b'\nchanged\n')
            result = self.reuse('--no-sign')
            self.assertNotEqual(result.returncode, 0, result.stdout)
            path.write_bytes(original)
        self.git('commit', '--allow-empty', '-qm', 'new head')
        result = self.reuse('--no-sign')
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_link_rejects_archive_or_source_change(self):
        for flag in ['TEST_MUTATE_SOURCE', 'TEST_MUTATE_ARCHIVE']:
            result = self.run_build('--no-sign', '--allow-dirty', **{flag: '1'})
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.git('checkout', '--', 'apple/macos/Package.swift')

    def test_unsigned_install_is_rejected_before_any_build(self):
        result = self.run_build('--install', '--no-sign')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn('--no-sign', result.stdout)
        self.assert_old()

    def test_clean_tree_covers_scripts_docs_and_untracked_release_files(self):
        for rel in ['apple/macos/Scripts/local.sh', 'docs/spec.md', 'docs/decisions/local.md', 'release-settings']:
            path = self.repo / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('untracked release input')
            result = self.run_build('--install', '--allow-dirty')
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assert_old()
            path.unlink()
        # 已提交的文档和脚本发生 tracked 修改也不得漏检。
        for rel in ['docs/spec.md', 'apple/macos/Scripts/local.sh']:
            path = self.repo / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('committed')
            self.git('add', rel)
            self.git('commit', '-qm', 'release input')
            path.write_text('modified')
            result = self.run_build('--install', '--allow-dirty')
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assert_old()
            self.git('checkout', '--', rel)

    def test_reuse_rechecks_current_dirty_tree(self):
        self.save_receipt()
        (self.repo / 'docs').mkdir()
        (self.repo / 'docs/untracked.md').write_text('dirty')
        result = self.reuse('--install', '--allow-dirty')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assert_old()

    def test_copy_verify_and_signal_failures_preserve_old_install_and_clean_stage(self):
        self.save_receipt()
        for flag in ['TEST_COPY_FAIL', 'TEST_SIGN_FAIL', 'TEST_STAGE_FAIL', 'TEST_POST_FAIL']:
            result = self.reuse('--install', **{flag: '1'})
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assert_old()
        for signal in ['INT', 'TERM']:
            for flag in ['TEST_STAGE_SIGNAL', 'TEST_SWAP_SIGNAL']:
                result = self.reuse('--install', **{flag: signal})
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assert_old()

    def test_dist_cannot_alias_installed_bundle(self):
        result = self.run_build('--install', '--dist', str(self.install))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assert_old()
        alias = self.root / 'alias'
        alias.symlink_to(self.install, target_is_directory=True)
        result = self.run_build('--no-sign', '--dist', str(alias))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assert_old()

    def test_failed_first_install_removes_new_bundle_and_stage(self):
        self.save_receipt()
        shutil.rmtree(self.install / 'Lingxi.app')
        result = self.reuse('--install', TEST_POST_FAIL='1')
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(list(self.install.iterdir()), [])

    def test_signed_install_switches_only_after_verified_stage(self):
        self.save_receipt()
        result = self.reuse('--install')
        self.assertEqual(result.returncode, 0, result.stdout)
        installed = self.install / 'Lingxi.app'
        self.assertFalse((installed / 'Contents/old-marker').exists())
        self.cmd([REAL_CODESIGN, '--verify', '--strict', str(installed)])
        self.assertEqual(sorted(p.name for p in self.install.iterdir()), ['Lingxi.app'])

if __name__ == '__main__':
    unittest.main(verbosity=2)
PY
