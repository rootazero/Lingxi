# Task 1 agent output: English and Emoji supplemental resources

## Result

Implemented independent optional English and Emoji resource resolution, validation, manifest handling, staging, acquisition, and canonical NSH packaging.

Required Chinese resources remain strict `PathBuf` resources. Each supplemental resource is represented by `OptionalResourcePath { pub path: Option<PathBuf>, pub error: String }`; a missing, malformed, oversized, invalid UTF-8, or manifest/hash-invalid supplemental resource degrades independently while the other supplemental resource and strict Chinese resources remain usable.

## Changed files

- `platform-only/windows/src/resources.rs`: optional resource types, independent resolution, parser-contract validation, manifest/hash checks, sanitized failure reasons.
- `platform-only/windows/src/lib.rs`: export `OptionalResourcePath`.
- `platform-only/windows/src/desktop.rs`: explicit constructor supplies unavailable optional resources.
- `platform-only/windows/tests/resources.rs`: missing/corrupt/malformed supplemental coverage, including version/header, column count, UTF-8, and size limits.
- `platform-only/windows/tests/host_l1.rs`: additive optional fields in existing test resource literals.
- `nsh/desktop/scripts/prepare-supplemental-resources.ps1`: pinned acquisition and existing corpus generator invocation; records source hashes and generated counts/bytes/hashes.
- `nsh/desktop/scripts/stage-resources.ps1`: stages English, Emoji, and notices and writes optional manifest entries atomically.
- `nsh/desktop/scripts/build-windows.ps1`: checks supplemental files, notices, and manifest after packaging.
- `nsh/desktop/App.tsx`: imports English/Emoji resources and both notices with `?url` so NSH's canonical asset graph packages the files.
- Generated formal outputs are ignored by repository policy; staged notice files are present under `nsh/desktop/resources/` for the package build.

## Formal acquisition and provenance

`prepare-supplemental-resources.ps1` acquired the existing pinned inputs and ran the repository's existing generator. Git sources were checked out at:

- ESDB `https://github.com/en-wl/wordlist.git`, revision `1e5b7d3a72f47a71da5d28686c1dd4b397178485`, MIT.
- typos `https://github.com/crate-ci/typos.git`, revision `b41eb62e9a8096c9ba6636e2365d3f56018a203c`, MIT.
- CSpell software terms raw commit `65f28f9681c3ad24947357769e7f593aea3bec12`, five pinned SHA-256 files, MIT.
- Unicode CLDR release-47 `cldr-zh.xml` and `cldr-en.xml`, and Unicode Emoji 15.1 `emoji-test.txt`, all pinned by the existing SHA-256 values. Emoji notice includes the Unicode license text and source hashes.

The initial typos git fetch hit a transient Schannel TLS failure; the script was corrected to retry via the immutable GitHub commit archive. The final run used the normal pinned git checkout successfully.

Generated resources:

| Resource | Entries | Bytes | SHA-256 |
| --- | ---: | ---: | --- |
| `core/data/out/english-words.tsv` | 187093 | 10464985 | `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540` |
| `core/data/out/emoji-annotations.tsv` | 8794 | 133838 | `5b8ff2f5431d5cce174680ff888b335eabf3e4be4309517ed3bc6ff9ad575845` |
| `core/data/out/NOTICE-english.txt` | — | 7687 | `3106c22080b524bd4402074d41a96ad802f081bf7867228fa862537c21c6a447` |
| `core/data/out/NOTICE-emoji.txt` | — | 2528 | `2fa5cbf6ee1f5231138ac4eee2bb821d80466535ed0cff7732e86742a95d1a1f` |

## Validation

- Genuine RED was run before the implementation and is recorded at `C:/Temp/lingxi-nsh-english-emoji-20261114/task1-red-resources.log`; it failed on the missing optional fields as expected.
- `cargo fmt --manifest-path platform-only/windows/Cargo.toml --all -- --check`: passed.
- `cd platform-only/windows && cargo test --test resources`: passed, 10 tests.
- `cd platform-only/windows && cargo test --all-targets`: passed, 2 + 11 + 21 + 10 + 0 tests; 0 failures.
- `pwsh -NoProfile -File nsh/desktop/scripts/prepare-supplemental-resources.ps1`: passed; final log `C:/Temp/lingxi-nsh-english-emoji-20261114/task1-prepare-final2.log`.
- `pwsh -NoProfile -File nsh/desktop/scripts/stage-resources.ps1`: passed; final log `C:/Temp/lingxi-nsh-english-emoji-20261114/task1-stage-final2.log`.
- `pwsh -NoProfile -File nsh/desktop/scripts/build-windows.ps1`: passed; final log `C:/Temp/lingxi-nsh-english-emoji-20261114/task1-build-windows-final2.log`.
- Final packaged files were present at `nsh/desktop/.nsh/out/lingxi-desktop/nsh/assets/resources/`: both dictionaries and both notices. The ZIP also contained all four supplemental files. Each packaged supplemental file's SHA-256 matched its generated/staged source byte-for-byte.

## Scope ruling

The parent approved a narrow Task 1 ownership adjustment for `nsh/desktop/App.tsx`: real English/Emoji/NOTICE `?url` imports are required to keep the canonical NSH asset graph live. No host constructor, UI, contract version, input routing, core source, public C ABI, or dependency changes were made.

## Open risk

The package validation exercised the Windows package path and asset identity. No claim is made here about later Tasks 2–4, macOS/iOS behavior, or AI/TSF integration.
