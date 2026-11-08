# Portable Configuration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Make config.json portable across platforms while completing the existing iOS candidate/keyboard regression verification.

**Architecture:** Keep the existing platform adapters and adopt the macOS JSON vocabulary as the single persistent contract. Separate persisted input-scheme strings from effective platform-supported schemes, and merge updates into validated existing JSON without dropping unknown values. No new shared framework, Rust API, networking, or sync service.

**Tech Stack:** Swift, Foundation Codable/JSONSerialization, Swift Testing/XCTest, existing guarded Rust fixture scripts and Xcode simulator targets.

**Spec:** `docs/superpowers/specs/2026-11-08-portable-configuration-design.md`

## Global Constraints

- `version: 1`; `inputScheme` default `quanpin`; `showPinyinInCandidates` default `false`; `cloudApiKey` optional string.
- Old `schemaVersion` / `scheme` are read-only aliases; canonical keys take precedence.
- Preserve unknown JSON values and unsupported persisted inputScheme; only explicit user scheme selection changes it.
- Reject future versions and corrupt known fields without modifying the existing file.
- Preserve config.json credential policy, 0600 file permissions, existing cloud authorization gates and offline L1.
- Work only in `worktree-fix-ios-keyboard-candidates`; no real user config edits, commit, push or automatic migration on read.
- Support iOS / macOS 26+ only; this OS requirement is independent of JSON version 1.

## Review Focus

- Mixed canonical/legacy fields: canonical version and scheme win, even when legacy fields conflict. Task 1/2.
- A macOS-only or future scheme opened on iOS: effective quanpin but saving the switch/key must not overwrite the raw scheme. Task 1/2.
- Unknown nested values and null: both stores preserve them through repeated saves. Task 1/2.
- Clearing API key and removing retired AI keys: merging must not revive removed fields. Task 2.
- Corrupt/future-version files: save fails and original bytes remain untouched. Task 1/2.

---

### Task 1: iOS portable typed view and store

**Files:** Modify `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`, `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`; test `apple/ios/Tests/LingxiIOSSharedTests/IOSConfigurationTests.swift`, `apple/ios/Tests/LingxiIOSSharedTests/AppGroupStoreTests.swift`.

**Interfaces:** Keep `init(scheme: IOSInputScheme = .quanpin, cloudApiKey: String? = nil, showPinyinInCandidates: Bool = false)`, `withScheme(_:) -> Self`, `withCloudApiKey(_:) -> Self`, `withShowPinyinInCandidates(_:) -> Self`, and `AppGroupStore.load()/save(_:)`. Add persisted `inputScheme: String`; make `scheme: IOSInputScheme` the effective local projection.

- [x] Add tests asserting encoded `version == 1`, `inputScheme == "xiaohe"`, no legacy keys; decode `{}` to defaults, legacy keys correctly, mixed keys with canonical priority, future version rejection. Decode `inputScheme: "ziranma"` and arbitrary future string, save a different flag/key, assert original string survives; withScheme explicitly changes it.
- [x] Run `swift test --package-path apple/ios --filter 'IOSConfigurationTests|AppGroupStoreTests'`; capture expected RED failures.
- [x] Implement canonical encode and canonical-first/legacy-fallback decode in IOSConfiguration; copies retain raw string except withScheme. Store saves the encoded canonical fields into existing JSON, removes migration aliases and removes cloudApiKey when nil.
- [x] Re-run same tests; expect PASS including previous private-file and unknown-value tests.

### Task 2: macOS portable store and legacy iOS import

**Files:** Modify `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`; create `apple/macos/Tests/HostSupportTests/PortableConfigurationTests.swift`.

**Interfaces:** Preserve public `LingxiConfiguration.inputScheme: String` runtime behavior and `LingxiConfigurationStore.load() throws -> LingxiConfiguration`, `save(_ config: LingxiConfiguration) throws`. Keep raw persisted scheme privately so runtime fallback does not destroy it. Make CodingKeys iterable for the owned-key set; use existing JSONSerialization for merging.

- [x] Add tests for importing legacy iOS xiaohe/visibility settings; defaults and canonical priority; unknown scheme raw string and unknown nested/null values survive save; explicit scheme update replaces raw; nil key clears; retired `continuationEnabled`/`l2_association_enabled` are removed; future/corrupt existing files are not overwritten; file mode is 0600.
- [x] Run `swift test --package-path apple/macos --filter PortableConfigurationTests`; capture RED failures.
- [x] Implement version validation with canonical-first legacy aliases; encode only canonical fields and raw persisted scheme. Save validates current file, removes owned/legacy keys before merging encoded config, atomically writes and sets mode 0600. Do not preserve retired keys as unknown fields.
- [x] Run `swift test --package-path apple/macos --filter 'PortableConfigurationTests|LingxiConfigurationTests|LingxiConfigurationPrivacyTests|SelectionThresholdConfigurationTests'`; expect PASS and no cloud/L3 semantic change.

### Task 3: iOS UI and keyboard regression closure

**Files:** Test `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`, `apple/ios/Tests/LingxiKeyboardTests/KeyboardLifecycleTests.swift`, `apple/ios/Tests/LingxiKeyboardTests/KeyboardSessionTests.swift`; update related stale test expectations only where the contract changed.

**Interfaces:** Real Settings candidate UISwitch → SettingsModel → AppGroupStore; controller render → KeyboardLayout.candidateStrip.panelEchoFrame and root accessibility tree; .go(enabled:) → existing return handling.

- [x] Add settings switch persistence and reload tests; controller rendering/accessibility tests for default hidden and explicit enabled pinyin while markedText remains intact; enabled/disabled Go and composition consumption tests.
- [x] Run targeted Xcode tests (simulator selected from xcodebuild destinations); capture RED if behavior is missing. Fix only demonstrated defects.
- [x] Run `swift test --package-path apple/ios --enable-code-coverage`, relevant macOS tests and targeted Xcode simulator tests after existing guarded Rust/archive/sample-fixture preparation.
- [x] Run `git diff --check`; obtain fresh independent code/security review of persistence changes and report actual test counts, failures, coverage limits and unverified native-host visuals. Do not claim pixel parity without screenshots.
- [x] No commit unless the user separately requests it.

### Final review fix pass (2026-11-09)

- [x] Reproduce real macOS preferences Apply losing an unknown scheme during a 简拼-only change; cover inactive and active controller paths and explicit selection of the displayed fallback. Add optional scheme intent at the existing Apply boundaries, preserving gate/save-before-publish ordering.
- [x] Reproduce hidden candidate-switch errors with corrupt/future-version files and unavailable shared container; display the existing diagnostic as a native section footer and verify restored switch state / unchanged bytes.
- [x] Re-run the full macOS package and iOS package / simulator regressions on the final candidate; record results without another review dispatch.

## Validation and remaining acceptance work (2026-11-09)

- Final regression: macOS XCTest 1,543 registered, 28 intentionally skipped, 0 failures; Swift Testing runner summaries total 437 with the existing disabled selection-preference scenario. iOS package 61 passed; simulator Settings 12, Keyboard 109 and FFI 5 passed.
- Independent final review found no Critical issues. Both Important findings were reproduced and fixed: unrelated 简拼 Apply preserves an unknown scheme, and candidate settings failures are visible without overwriting the file.
- Deferred minor: Go remains functional but does not yet use Search's action-key fill. This work does not establish full native visual parity.
- Real Safari submission, iPhone system bottom-bar ownership and device/pixel-overlay acceptance remain unverified. The later manual simulator session could not show even the system software keyboard, so it supplies no acceptance evidence for Lingxi.
- No automatic synchronization or multi-process save locking; simultaneous writes can still overwrite changes. OS support starts at iOS / macOS 26.

## Research and plan self-review

Repository patterns are already established in AppGroupStore (JSON merge + private atomic replace) and LingxiConfiguration (canonical defaults/legacy migration). GitHub code search found Foundation-based config writers; repository search failed with `EOF`. No third-party code or dependency is adopted. This plan changes only the two storage adapters and their typed views, and pins all five review-focus conditions in their owning tasks. Native execution is recommended: three tightly related tasks reuse existing APIs, and a single independent final review avoids repeated context overhead.
