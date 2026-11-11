# iOS Settings and Function Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 对照 macOS 设置页，先补齐 iOS 端缺失但技术上可实现的真实功能，再把设置 UI 做成同一套可审计的分类入口。设置项只能绑定到已经存在且被键盘/应用运行时消费的能力；真正受 iOS 或键盘扩展边界限制的项目必须保留在对应分类中并明确说明原因，不伪造可用开关。

**Scope change:** 这不是只改 UIKit 页面。macOS 与 iOS 的差异中，统计、学习控制、L1 输入选项、Cloud/AI provider、iOS 主 App 语音宿主等属于“功能尚未对齐”，不能直接做成 disabled UI；它们必须先有运行时 owner 和测试，再接入设置。只有平台确实不给能力时才进入 disabled/explanation 状态。

**Architecture:**

- 继续以 App Group `config.json` 作为 macOS/iOS 共享配置边界，不引入 Keychain 或第二套配置存储；未知 JSON 字段必须保留。
- Rust `core` 继续不联网、不调系统 API。L1、统计、学习和 AI/voice 状态机使用已有 C ABI；Swift 负责 UIKit、App Group、资源、网络 provider、音频/系统权限。
- iOS 键盘扩展读取保存后的配置快照，在下一次激活时创建 Rust host；设置页不得声称正在运行的 host 已热更新。Track A 仍必须不等待 AI、网络或设置 UI。
- AI 使用现有 `core/crates/ai` 与 `core/crates/ffi` 的 scheduler/AI/voice ABI；Swift 实现 provider 和宿主适配，不在 Rust 增加网络或 Apple API。
- 先实现功能 owner，再实现 Settings category。任何 UI 控件都必须能指出实际消费者、持久化字段和测试。

**Tech Stack:** Swift 6.4, UIKit, Swift Testing, existing App Group store, existing C ABI (`LxHostConfig`, statistics, Track B/C AI, voice), URLSession only in Swift provider layer, no new third-party dependency.

**Spec:** `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`, cross-platform boundary/privacy rules in `CLAUDE.md`, and the existing AI/voice ABI contracts in `core/crates/ffi/include/lingxi_track_b_ai.h`, `core/crates/ffi/include/lingxi_voice_ffi.h`, and `core/crates/ffi/include/lingxi_track_a.h`.

## Global Constraints

- API key/token remains plaintext `cloudApiKey` in `config.json`; never use `Security.framework`, Keychain APIs, or Keychain test doubles.
- Cloud requests require the existing endpoint/consent/privacy/generation gates. Password and secure-input contexts must never enter the AI path; redaction happens before sending. Authorization headers and API keys never enter logs, tests, or repository files.
- Rust remains offline and platform-neutral. Swift owns URLSession, AVFoundation/Speech, UIKit, App Group storage, model downloads, and permission UI.
- L1 must work with AI disabled, offline, Full Access disabled, or a failed setting save. AI failure only drops the current asynchronous operation.
- Normalize and validate unknown data once at the configuration boundary. Corrupt/newer schemas fail closed without overwriting the original bytes. Failed saves leave the effective in-memory configuration unchanged.
- iOS keyboard resources remain bundle/App Group owned. Do not copy macOS path/window semantics into the extension; implement an iOS-equivalent function only where the owner is real.
- New behavior needs Swift Testing coverage plus integration coverage at each C ABI/provider boundary. Keep functions under 50 lines where practical and settings files below 800 lines.
- Do not claim the macOS package passes while `/Volumes/TBU/Workspace/Lingxi/.claude/worktrees/ios-settings-parity/core/target/release/libffi.a` is absent; preserve and report that baseline limitation.

## macOS/iOS Difference Table — function-first classification

| macOS category / source | macOS capability | iOS state before this work | Required treatment | Classification / evidence |
| --- | --- | --- | --- | --- |
| General | `pageSize`, privacy mode, pause learning | No model/UI/runtime fields | Implement config, host wiring, and behavior first; then expose controls. `privacyMode` must gate cloud/AI and learning, while `learningPaused` disables learning only. | **Implement.** macOS `apple/macos/Sources/InputController/PreferencesCategories.swift:12-20`, `PreferencesWindowController.swift:967-1015`; iOS `apple/ios/LingxiApp/SettingsModel.swift:4-34`; existing host setters in `core/crates/ffi/include/lingxi_track_a.h:183-203`. |
| General / privacy | Per-app AI, learning, and history disabled Bundle ID lists | iOS extension has no reliable host Bundle ID API | Do not provide a misleading editable Bundle ID list. Keep a visible explanation and use global privacy/learning controls that iOS can enforce. | **Platform exception.** macOS config `apple/macos/Sources/HostSupport/LingxiConfiguration.swift:131-148`; iOS keyboard boundary in `LingxiKeyboardViewController.swift:92-115`. |
| General / learning | Clear learning statistics and context | No iOS action/bridge | Implement through existing `lx_host_clear_learning_statistics` and persistence lifecycle, then add confirmation and status. Preserve user words according to the ABI contract. | **Implement.** `apple/macos/Sources/InputController/PreferencesWindowController.swift:879-905,2142-2199`; `core/crates/ffi/include/lingxi_track_b_ai.h:375-384`; Rust implementation `core/crates/ffi/src/host.rs:2226-2342`. |
| Candidate window | Show pinyin; candidate page size | Candidate strip always renders current panel echo; page size is hard-coded | Implement host page-size wiring and make pinyin visibility affect only candidate presentation/accessibility, never commit text. | **Implement.** macOS `PreferencesCategories.swift:29-32`; iOS `LingxiKeyboard/CandidateStripView.swift:50-69`, `LingxiKeyboardViewController.swift:243-265`; iOS bridge `RustFFIEngine.swift:21-32`. |
| Candidate window | macOS floating-window theme/layout | iOS uses a keyboard-extension canvas, not an AppKit floating window | Implement an iOS-owned candidate layout/theme subset if it changes the canvas; keep floating-window-only controls as explanatory read-only rows. | **Mixed: implement equivalent, platform-exception remainder.** iOS layout owner `Sources/LingxiIOSLayout` and `CandidateStripView.swift`. |
| Chinese input | 8 schemes: quanpin/xiaohe/ziranma/microsoft/sogou/abc/jiajia/ziguang | Only quanpin/xiaohe persist; Rust ABI already maps codes 0...7 | Implement all eight in shared schema, picker, keyboard activation, and host config; test every raw code. | **Implement.** macOS `LingxiConfiguration.swift:318-339`; Rust `core/crates/ffi/src/host.rs:942-966`; iOS `IOSInputScheme.swift:1-4`. |
| Chinese input | Punctuation modes, smart punctuation, jianpin, English/Emoji candidates | Jianpin is hard-coded on; English/Emoji hard-coded off; punctuation settings absent | Implement shared settings and runtime behavior. Candidate flags must fail closed when optional resources are absent; an enabled flag cannot manufacture a resource. | **Implement.** macOS `LingxiConfiguration.swift:100-111`; iOS `RustFFIEngine.swift:27-32`, `KeyboardInputState.swift:2-66`, `KeyboardLiteralPolicy.swift:5-17`. |
| Chinese input | Mode-switch key and key mapping | iOS has touch/shift routing, but no macOS physical-key mapping surface | Implement settings that map to an existing iOS router only if the event source is available; otherwise retain an explicit physical-key limitation row. | **Mixed.** iOS `KeyboardInteractionRouter.swift:23-165`; macOS category `PreferencesCategories.swift:48-91`. |
| Fuzzy | 11 fuzzy rules and runtime mask | No iOS mask; new host is zero-initialized | Implement the exact macOS/Rust bit order and apply the mask at host creation. | **Implement.** macOS `LingxiConfiguration.swift:23-66`; ABI `core/crates/ffi/include/lingxi_track_a.h:198-203`; iOS `IOSRustEngine.swift:23-66`. |
| Cloud / AI | AI master, L2/L3, provider, response speed, tail slots, endpoint/model/key, consent gates | No iOS provider/scheduler adapter; only reserved `cloudApiKey` | Implement iOS adapter using existing `core` AI ABI and Swift provider layer. Cloud is not a platform exception: iOS can use URLSession. Local provider is enabled only when a real iOS model provider exists; otherwise that provider option states the concrete model/OS limitation. | **Implement first; provider-specific exception only when proven.** macOS `Sources/AIProvider`, `Sources/CloudAI`, `InputController/PredictionCoordinator+Cloud.swift`; core `crates/ai`, `crates/ffi/src/ai_host`, `lingxi_track_b_ai.h`. |
| Voice | Enable/hotkey/delay/locale/model/download/refinement/route/privacy/permissions | No iOS Lingxi voice host; keyboard extension cannot own macOS microphone flow | Implement a real iOS main-App voice host and provider where iOS APIs allow it. The keyboard extension must show the system-dictation/platform boundary and must not claim to record audio. | **Implement main-App owner; platform exception inside extension.** macOS `Sources/LingxiVoiceHost`; Rust ABI `lingxi_voice_ffi.h`; project voice boundary `CLAUDE.md:9`. |
| Dictionary | Bundled/downloaded sources, resource path and management | iOS discovers bundled `base.lx`/`domain.lx`; no management UI | Implement resource diagnostics and any App Group-owned user dictionary/learning management with a real owner. Mark bundle path replacement/import semantics unavailable when they would require modifying signed extension resources. | **Mixed.** iOS `AppGroupStore.swift:114-183`; macOS category `PreferencesCategories.swift:122-130`; platform boundary `docs/architecture/platform-boundary.md`. |
| Statistics | Usage, vocabulary, CEFR, local-data footprint, clear actions | No iOS statistics projection | Implement a typed iOS statistics bridge over existing `lx_host_statistics`/`lx_host_learning_statistics`, with injected statistics day and a real host/storage lifecycle; then build the read-only statistics page. | **Implement.** macOS `StatisticsPageView.swift:4-110`; macOS bridge `RustFFIBackend.swift:203-242`; ABI `lingxi_track_a.h:1208-1215,1625-1630,1773-1775`. |
| Advanced | Open config file/directory and tuning | No iOS page or owner | Implement iOS-safe config inspection/export/share and real diagnostics if they have a consumer. Keep macOS file URL/window actions and tuning without an iOS owner explicitly unavailable. | **Mixed.** macOS `PreferencesWindowController.swift:577-595,1060-1112`; iOS storage `AppGroupStore.swift:13-105`. |
| About | Version/license/update | No About category | Implement version/build/license/notice display. Use the App Store/update-settings explanation instead of a no-op updater button. | **Implement display; update action is platform exception.** macOS `PreferencesCategories.swift:177-208`; iOS `LingxiAppDelegate.swift:6-15`. |

## 2026-11-11 execution status amendment

The table above preserves the pre-work comparison; it is not a list of current failures. Continue from `.superpowers/sdd/2026-11-09-ios-settings-parity/progress.md` and `task-8-continuation-index.json`, not by reimplementing Tasks 1–7 or the original F1–F10 findings.

- Complete base/domain dictionaries and NOTICE were restored byte-for-byte from main. English, Emoji, CEFR and English licenses are now staged through the existing resource owner, discovered by both real iOS host factories, and validated with the existing Rust loaders. Resource slice and production-gate fixes passed scoped independent review; see `task-8-resource-final-review.json` and `2026-11-11-ios-parity-resource-contract.md`.
- `inputModeSwitchKey`: the actual iOS equivalent is Lingxi's touch **中/英** action, not Globe. The saved macOS hardware modifier preference is preserved but unapplied; hardware event delivery remains unverified, not declared impossible. Reload-only UI now says **重新读取设置**. Four-file slice passed scoped review; see `task-8-mode-review.json` and `2026-11-11-ios-input-mode-presentation-contract.md`.
- Current-tree archive provenance is being repaired with new guarded offline builds and an explicit new receipt lane. Historical `inputs.json` is unchanged and its default verifier must retain its original meaning. See `2026-11-11-ios-current-build-provenance-contract.md`.
- Task 8 remains incomplete until final integrated tests, complete production coverage >=80%, whole-branch review and the requested physical-device/Device Hub validation have final-input evidence. Simulator passes, signed archives, unsigned device compilation and actual installed-device observation are separate evidence.

## Review Focus

- No settings control may be added before its function has a typed owner and a runtime/test path.
- Schema migration must preserve schema-1 files, unknown fields, `cloudApiKey`, and fail closed on schema 99/newer without changing original bytes.
- Every scheme code 0...7 and every fuzzy bit must reach the ABI without truncation or fallback.
- Statistics and learning-clear actions must use real C ABI results and must not report success when the host/storage operation failed.
- Cloud requests must be rejected before network activity when provider, consent, endpoint, privacy, secure-input, generation, or redaction gates fail; no fake local/cloud result may be shown.
- Voice extension UI must never request or imply microphone capture; the iOS main app must own any AVAudio/Speech permission and model/download path.
- Changes made while the keyboard host is active must say whether they apply on next activation; no fake hot reload.
- Every table row must end as one of: implemented and runtime-consumed, implemented as a truthful iOS equivalent/read-only projection, or disabled with a concrete platform-owner explanation.

---

### Task 1: Freeze the function inventory and shared contracts

**Files:**
- Modify: `docs/superpowers/plans/2026-11-09-ios-settings-parity.md`
- Inspect/possibly modify only when an existing contract is incomplete: `core/crates/ffi/include/lingxi_track_a.h`, `core/crates/ffi/include/lingxi_track_b_ai.h`, `core/crates/ffi/include/lingxi_voice_ffi.h`
- Test inventory: existing Rust FFI tests and iOS package/Xcode tests

- [ ] Confirm each table row has a real owner, a persistence field, a runtime consumer, and a test boundary.
- [ ] Reuse existing ABI contracts wherever possible; if a required field is absent, write the smallest contract/spec amendment before implementation rather than hiding the gap in UI.
- [ ] Record any genuine platform exception and its exact API limitation; do not classify “not yet wired” as unavailable.
- [ ] Verify no Rust networking/system API is needed for the iOS feature path.

### Task 2: Portable iOS configuration schema and settings catalog

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`
- Create: `apple/ios/Sources/LingxiIOSShared/IOSSettingsCatalog.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSConfigurationTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/AppGroupStoreTests.swift`

- [ ] Add all eight schemes, eleven fuzzy rules, page size, privacy/learning, candidate flags, punctuation, smart punctuation, AI/L2/L3/provider/consent fields needed by the real owners, and voice settings that are portable.
- [ ] Move to schema v2 only if the existing decoder can accept schema 1 with behavior-preserving defaults; otherwise document the smallest compatible versioning change.
- [ ] Keep `cloudApiKey` in `config.json` and preserve unrelated JSON fields.
- [ ] Write failing tests first for stable scheme/rule codes, schema migration, normalization, unknown-field retention, and corrupt/newer-schema no-overwrite behavior.

### Task 3: Make all L1 settings functional in the iOS Rust host

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSRustBridge/IOSRustEngine.swift`
- Modify: `apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- Modify: `apple/ios/LingxiKeyboard/CandidateStripView.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardInputState.swift`
- Modify: `apple/ios/LingxiKeyboard/KeyboardInteractionRouter.swift`
- Test: `apple/ios/Tests/LingxiIOSRustBridgeTests/*`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/*` and keyboard activation tests

- [ ] Add typed host fields for page size, eight schemes, jianpin, fuzzy mask, learning enabled, candidate flags, pinyin visibility, punctuation policy, and smart punctuation.
- [ ] Fill existing `LxHostConfig` fields and call existing setters; do not invent a duplicate Rust configuration path.
- [ ] Preserve normal Chinese input when optional English/Emoji resources are unavailable.
- [ ] Make candidate display preferences presentation-only; commit and marked text must remain unchanged.
- [ ] Test all schemes, fuzzy masks, page-size normalization, punctuation behavior, learning pause, and next-activation semantics.

### Task 4: Implement learning, statistics, dictionary diagnostics, and iOS-safe advanced actions

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`
- Create/modify: typed iOS statistics projection beside `LingxiIOSRustBridge`
- Modify: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Test: iOS Rust bridge/shared/app tests

- [ ] Wrap existing `lx_host_statistics`, `lx_host_learning_statistics`, `lx_host_set_statistics_day`, and `lx_host_clear_learning_statistics` with owned Swift snapshots and explicit errors.
- [ ] Ensure the statistics day is supplied by the host and that the same host/storage lifecycle used by the extension is represented; no fabricated values or “keyboard statistics unavailable” shortcut.
- [ ] Implement clear-learning confirmation/status, preserving user words as promised by the ABI.
- [ ] Expose actual bundled dictionary/resource and learning-storage diagnostics.
- [ ] Implement only real iOS equivalents for advanced config inspection/export/share; keep macOS-only file URL/window actions explanatory and non-interactive.

### Task 5: Implement the iOS AI/provider function before Cloud settings UI

**Files:**
- Create/modify iOS Swift provider/transport target using the existing `core` AI wire contracts
- Modify: `apple/ios/Sources/CLingxiTrackA/include/*` only if the existing headers are not already copied completely
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift` and host adapter for Track B/C delivery
- Test: provider codec/privacy/gate tests and iOS AI integration tests

- [ ] Build the iOS adapter around existing `lx_host_ai_process`, `lx_host_ai_deliver`, `lx_host_ai_snapshot`, and candidate-selection ABI; do not bypass the scheduler with one task per keystroke.
- [ ] Implement the Swift `LanguageModelProvider` seam for any locally available iOS model and the cloud OpenAI-compatible transport using the existing endpoint/consent/redaction rules.
- [ ] Cloud settings must validate HTTPS origin/model/key, use the shared `config.json` field, refuse unapproved hosts before reading/sending the key, bound request/response size and time, reject redirects, and cancel stale generations.
- [ ] Keep L1 independent: provider failure, timeout, missing Full Access, offline mode, or disabled AI must drop only the async AI result.
- [ ] Add tests for privacy/secure-input gates, redaction, endpoint validation, stale generation, cancellation, malformed provider output, and no-network-on-rejection.
- [ ] If a particular local provider cannot run on the target OS/device, record that provider-specific limitation and leave cloud/other real providers functional rather than disabling the entire Cloud category.

#### Task 5 recovery slices (2026-11-09 execution amendment)

The first whole-task implementation was withdrawn without shipping AI behavior. Keep Task 5 pending until all three slices and their integration review pass; missing archives are build prerequisites, not platform exceptions.

- **5a — executable C ABI boundary:** Add owned Swift AI identity/event/result/effect/batch values beside the existing Rust bridge; import the generated Track B/C header, not handwritten ABI declarations. Extend the same `RustFFIEngine` handle with `processAI`, `deliverAI`, `aiSnapshot`, measured `setFirstRowCount`, and trusted L2 token selection. Copy the process/deliver batch and payloads before any subsequent handle call. Native tests must prove real activation, Rust debounce effects, empty-effect identity snapshots, owned-borrow lifetime, stale selection rejection, destroyed-handle errors, and unaffected L1. No network or UI changes in this slice.
- **5b — bounded provider and wire boundary:** Execute in two reviewable parts. **5b1** mechanically extracts the existing Foundation-only L2 DTO/request/overlay/result codecs and official origin policy into a repository-local `apple/shared` Swift package (`LingxiAIShared`), retaining macOS API compatibility and testing both packages; do not fork the binary protocol in an iOS copy. Keep macOS host-identity delivery wrappers platform-owned. **5b2** implements the iOS Swift provider/URLSession owner and extends the existing configuration with endpoint/model, using that shared protocol/policy. Test actual Rust-produced envelopes, exact consent/gate binding, redaction, final live admission before credential access/start, redirects, byte/time bounds, physical cancellation, and malformed responses. Check the existing FoundationModels backend for a real iOS local provider with truthful availability; a missing model/device capability is not an excuse to disable Cloud. No production request is enabled until 5c connects the real scheduler/publication loop. The shared-code extraction avoids protocol drift but makes macOS regression checks part of iOS implementation; no third-party dependency or platform UI/event sharing is introduced.
- **5c — scheduler to keyboard integration:** **5c1** first implements the platform-neutral iOS coordinator on the same native handle and proves Rust wakes → actual request → provider → validated publication → trusted selection in native tests. **5c2** then wires that reviewed coordinator, actual layout row measurements, display/selection targets and cancellation to KeyboardSession/UIKit and Xcode project consumers. No second host or fake L1 indices for L2 tokens. Connect Rust-produced wakes, measured first-row counts, provider delivery, validated overlay/promotion publication, and trusted selection to the existing session/canvas. Test the full real-FFI loop with an injected provider, generation invalidation/deactivation, failed gates, and L1 independence. Keep automatic L3 replacement unavailable in the iOS keyboard extension because it lacks the required exact-range/readback proof; this does not disable L2 Cloud.

**2026-11-09 Local privacy-revision amendment:** follow `../specs/2026-11-09-ios-l2-privacy-revision-contract.md`. `IOSConfiguration.l2PrivacyRevision` is the single computed mapping used by native config and provider admission: Local uses `max(behaviorRevision, 1)` independently of Cloud consent; Cloud retains the actual consent policy revision or zero/fail-closed. No Rust/wire change or implicit grant.

Native prerequisites are generated with `apple/ios/scripts/cargo-guarded.sh`, `prepare-ios-ffi-tests.sh`, and `build-rust-ios.sh`. For macOS-hosted execution of the iOS bridge tests, explicitly link this worktree's `core/target/release/libffi.a` and set `LINGXI_IOS_TEST_DICTIONARY` to the generated lawful sample fixture; native execution does not substitute for simulator/device acceptance.

### Task 6: Implement iOS main-App voice and the extension boundary

**Files:**
- Create iOS main-App voice host/provider/settings adapter using existing voice types and `lingxi_voice_ffi.h`
- Modify iOS keyboard extension only for system-dictation boundary/status
- Test: voice state-machine/codec/provider tests and permission/error integration tests

- [ ] Implement audio/recognition ownership only in the iOS main app; the keyboard extension must not capture microphone input.
- [ ] Drive the existing Rust voice state machine through `lx_voice_process`/`lx_voice_deliver`; keep generation/session/take validation and cancellation intact.
- [ ] Implement locale, enable, refinement, route/privacy, model status/download, and permission status only when each has a real consumer.
- [ ] Add explicit extension copy explaining that iOS system dictation supplies text and Lingxi voice recording is available only from the main app, if that is the final product boundary.
- [ ] Test permission denial, model unavailable/download, cancellation, stale final text, and privacy/secure-input behavior.

#### Task 6 execution slices (2026-11-09)

- **6a — native privacy boundary:** implement the additive `voice_privacy` event frozen in Task 1 and documented in `../specs/2026-11-09-ios-voice-privacy-contract.md`, with five real C ABI privacy/cancellation test families. Preserve existing envelope/default compatibility and keep Rust offline; Swift integration comes next.
- **6b — portable voice contracts and iOS bridge/config:** reuse existing Foundation voice DTO/wire contracts without importing AppKit UI; expose owned serial Swift voice ABI bridge that successfully closes privacy before startup, and portable voice settings in existing config.json. Keep audio/permissions/platform lifecycle outside Foundation-only shared targets.
- **6b identity clarification (2026-11-09):** follow `../specs/2026-11-09-ios-voice-identity-admission-contract.md`: stage session allocation until native accepts; rejected starts do not evict active ownership. Fresh-start host take generation must exceed the accepted high-watermark, independent of native generation, preventing replay after bounded cache eviction. No ABI/wire change or unbounded history.
- **6c0 — Local refinement/privacy接缝（2026-11-09）:** implement `../specs/2026-11-09-voice-local-refinement-contract.md` after6b gate: allow policy-approved LocalOnly voice requests through the existing scheduler, carry real request privacy in wire/Swift mappings, and guard ALL affected refiner consumers (including macOS) before any possibly off-device call. Update6a's overly broad subsequent-refine assertion to actual privacy-class/zero-cloud proof; update event still emits no request. No allowCloud=true Local workaround or second Swift scheduler.
- **6c — main-App functional host:** use actual iOS Speech/AVFoundation availability, model inventory/download and recognition APIs (existing macOS SpeechTranscriber/AssetInventory implementation is the reuse reference), plus Rust voice state machine, refinement/provider gates, permissions, cancellation and a minimal user-action-owned main-App entry. No microphone capture from extension; only truthful system-dictation boundary there. Test injected audio/permissions/provider states and real native ABI; full category layout remains Task 7.

**Main-App6c实施细化（2026-11-09）:** follow `../specs/2026-11-09-ios-main-app-voice-design.md`.6c1 implements actual on-device Speech/audio/model/permission adapters and same-native-handle main-App host with Local refinement, tested through injected hardware;6c2 adds real bounded Cloud transcript refiner/independent voice scope consent and minimal UIKit entry/output/scene integration. Full settings categories remainTask7. The iOS26 SDK declaration probe is compile-only, not recording/inference evidence.

Each slice gets independent review; Task 6 is not complete merely because settings persist. No real microphone permission acceptance, recording, model downloads or cloud requests are performed unattended. These remain explicit final-acceptance limitations unless separately authorized/exercised.

### Task 7: Build the full iOS settings navigation only after Tasks 2–6

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Replace/modify: `apple/ios/LingxiApp/SettingsViewController.swift`
- Create: `apple/ios/LingxiApp/SettingsCategory.swift`
- Create: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Modify: `apple/ios/LingxiIOS.xcodeproj/project.pbxproj`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`

- [ ] Add stable categories in macOS order: general, candidateWindow, chineseInput, fuzzy, cloud, voice, dictionary, statistics, advanced, about.
- [ ] Bind controls only to the completed functional owners. Every save uses immutable configuration replacement and reports next-activation versus immediate effect accurately.
- [ ] General: page size/privacy/learning/clear-learning; per-app rows explain the Bundle ID limitation.
- [ ] Candidate window: pinyin/page/layout/theme equivalent controls backed by actual iOS canvas behavior; floating-window-only remainder is explanatory.
- [ ] Chinese input: all schemes, punctuation, smart punctuation, jianpin, English/Emoji resource state, and mode-switch behavior.
- [ ] Fuzzy: all eleven switches with stable identifiers and applied-mask summary.
- [ ] Cloud/AI: real provider settings and consent/gate state; no disabled placeholder for a merely unimplemented path.
- [ ] Voice: main-App capability/status and extension boundary; no fake microphone toggle in the keyboard extension.
- [ ] Dictionary/statistics/advanced/about: real resource/status/snapshot/actions, with only platform-limited rows disabled and explained.
- [ ] Preserve existing public test hooks (`schemeControl`, `statusLabel`) or update tests and callers together.

### Task 8: Verification, parity audit, and mandatory review

- [ ] Run focused RED/GREEN tests after each task, then `swift test --package-path apple/ios`.
- [ ] Run iOS Xcode app/keyboard tests on an available simulator/device; report toolchain/signing failures exactly.
- [ ] Build the Rust release artifact if needed for native FFI tests; otherwise keep the known missing `core/target/release/libffi.a` macOS limitation explicit.
- [ ] Run static checks: all ten category IDs, no Keychain/Security.framework usage, no credential logging, no accidental Rust networking, and `git diff --check`.
- [ ] Verify each difference-table row as implemented/runtime-consumed, truthful iOS equivalent/read-only projection, or concrete platform exception; no unexplained “not implemented” row remains.
- [ ] Review the complete diff for privacy gates, config preservation, stale-generation handling, accessibility, error states, and coverage before presenting completion. Do not commit unless separately requested.
