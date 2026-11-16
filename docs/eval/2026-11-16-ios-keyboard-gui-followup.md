# iOS keyboard GUI follow-up — 2026-11-16

This follow-up records Release Simulator evidence from the real Files host after the targeted key rendering rollback. It does not close the full acceptance because the natural-code double-spell host path, ordinary Return, VoiceOver gesture, and complete same-device geometry matrix remain open.

## Build and host

- Worktree: `/Volumes/TBU/Workspace/Lingxi-gui-acceptance`, branch `gui-acceptance`.
- Device: iPhone 18 Pro Simulator, iOS 27.2, UDID `CE492DAC-44A0-4953-A567-795F4AA405FF`.
- DeviceHub window: desktop `(140,46)`, size `1042x800`; observed phone display group `(632,126)`, size `297x647`.
- Simulator screenshots: `1206x2622`.
- Release simulator build completed with the existing Rust receipt and was installed as `com.lingxi.app` with keyboard extension `com.lingxi.app.keyboard`.
- GUI actions used foreground CoreGraphics mouse down/up through `/tmp/lingxi-cg-tap`; each action was followed by a stable screenshot. `agent-browser` was unavailable in this environment, so DeviceHub/System Events and simulator screenshots were used.

## Confirmed rendering fix

The user supplied same-host native/Lingxi screenshots showing hard-coded white keys and dark outlines in the recent Lingxi build. Git history identified the regression in `76c8cfd0`, which replaced the earlier system colors and ordinary five-point radius from `86b7df32`.

The source changes in this worktree are `/Volumes/TBU/Workspace/Lingxi-gui-acceptance/apple/ios/LingxiKeyboard/KeyboardKeyView.swift` and `/Volumes/TBU/Workspace/Lingxi-gui-acceptance/apple/ios/LingxiKeyboard/KeyboardRootView.swift`:

- ordinary keys use radius `5`; nine-key keys retain radius `11`;
- ordinary key fill uses `.systemBackground`;
- disabled return keeps `.tertiarySystemFill`;
- text uses `.label` / `.tertiaryLabel`, with white only for the search key;
- the manual dark high-contrast outline was removed because it remained visible in the normal same-host comparison.

The post-fix capture `assets/2026-11-16-keyboard-gui-followup/palette-postfix-system-background.png` has white key centers and the same keyboard background family as the native reference; the heavy outline is gone. This fix preserves the current interaction and nine-key behavior.

## Real Files evidence

### Full pinyin: passed for the tested path

The following sequence was completed in Files on the Release build:

1. Enter `n`, `i` and capture marked `ni` with candidates.
2. Enter the numeric layer; marked `ni` remains.
3. Enter `1`; Files shows marked `ni1` and candidate `你1`.
4. Select the first candidate; host text becomes `你1`.
5. Enter the local emoji panel and insert the first emoji; host text becomes `你1❤️`.
6. Delete twice; emoji and then the numeric literal are removed, leaving `你`.
7. Re-enter the numeric layer and `1`; the reinput captures are present.

Evidence files include `fullpinyin-ni-postfix.png`, `fullpinyin-ni-numeric-postfix.png`, `fullpinyin-ni1-postfix.png`, `fullpinyin-candidate-commit-postfix.png`, `fullpinyin-emoji-panel-postfix.png`, `fullpinyin-emoji-inserted-postfix.png`, `fullpinyin-delete-emoji-postfix.png`, `fullpinyin-delete-number-postfix.png`, and `fullpinyin-reinput-one-postfix.png`.

### Natural-code double pinyin: failed at the installed host boundary

Settings were changed through the app UI to 双拼 → 自然码, and the keyboard displayed the double-scheme label. In a fresh Files replay:

1. `n` + `i` produced marked `ni` and Chinese candidates.
2. Entering 123 preserved marked `ni` on the double-specific numeric layout.
3. Entering `1` produced raw host text `ni1`; the marked range and candidate row disappeared.
4. Tapping the candidate location did not commit a Chinese candidate.
5. Entering emoji opened the local panel.

This is reproducible evidence in `natural-double-ni-postfix.png`, `natural-double-ni-numeric-postfix.png`, `natural-double-ni1-postfix.png`, `natural-double-candidate-postfix.png`, and `natural-double-emoji-postfix.png`. The later `natural-double-ni1-try570.png` is invalid setup evidence and is excluded.

The synthetic production test `numericPanelDigitExtendsMarkedCompositionAndEmojiCommitsIt(_ scheme: IOSInputScheme)` passes all schemes, including natural-code double pinyin, and the rendered layout emits the expected `.literal("1", raw: true)` action. Therefore the current evidence isolates a difference between the installed system-host replay and the synthetic fixture, but does not yet identify a safe code-level fix. No speculative Rust or router change was made.

### Numeric and symbol visual comparison

The current numeric and `#+=` captures match the supplied same-host native layouts closely:

- `numeric-postfix-current.png` / `numeric-current-try2.png`
- `symbol-postfix-current.png`

The native numeric reference supplied by the user is `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.09.04 PM.png`; the native `#+=` reference is `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.10.06 PM.png`.

### Emoji panel boundary

The native reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.29.53 PM.png` shows `Search Emoji`, frequency and category headings, a large grouped grid, and a full category footer. The current Lingxi double-scheme capture is a compact three-row local grid. This is a structural difference, not a tap-coordinate error.

`/Volumes/TBU/Workspace/Lingxi-gui-acceptance/apple/ios/Sources/LingxiIOSLayout/KeyboardPanelCatalog.swift` explicitly defines a small offline extension-owned catalog with no system emoji database, search, history, or network and only a bounded set of emoji values. Native-like emoji search/history/category parity therefore needs a separate product and implementation decision. It was not silently expanded in this validation fix.

## Geometry and tool limits

Fresh host geometry was recorded for this run as the DeviceHub display group `(632,126)` / `297x647` against `1206x2622` simulator pixels. The keyboard key rows and numeric/symbol placement were re-read from current screenshots before taps. This run does not provide a complete fresh native/Lingxi 26-key and nine-key geometry matrix: the older 6:46 native desktop pair was not present at its referenced path during this pass, the 440pt device was unavailable, and no geometry correction was justified from the available evidence. Existing measurements therefore remain constraints, not a claim of full same-device geometry parity.

The simulator reported `VoiceOverTouchEnabled = 0` during this pass. DeviceHub exposed the remote simulator view but did not provide a verifiable normal VoiceOver gesture route in the current setup; no direct `accessibilityActivate()` call was used. VoiceOver activation remains unverified.

An ordinary Return replay in Files was not completed: Files search exposes a search return action, and Messages did not bring up a keyboard through the attempted remote composer taps. The synthetic test `returnUsesRawKeysThroughRenderedActionNotDisplay(_ sample: (IOSInputScheme, String))` covers the raw Return contract, but it is not system-host E2E evidence.

## Validation status

Passed:

- Release simulator build and installation with the expected existing Rust receipt.
- Swift package tests before the visual rollback.
- Same-host palette correction for ordinary keys and removal of the heavy outline.
- Full-pinyin Files mixed numeric, candidate, emoji, delete, and reinput path.
- Files numeric and `#+=` panel visual comparison.
- Settings selection and live activation of natural-code double scheme.

Open or blocked:

- Natural-code double mixed-literal behavior in the installed Files host.
- Native-like emoji panel parity, which exceeds the current intentional offline catalog boundary.
- Ordinary Return system-host replay.
- Genuine VoiceOver gesture activation.
- Complete fresh geometry matrix, especially 440pt and fresh 402pt native 26-key comparison.

The follow-up asset manifest contains SHA-256 entries for the key evidence files. Invalid replay screenshots are excluded from the evidence set.

## Automated verification

- `cd apple/ios && swift test`: passed, with test runs of 46 tests in 2 suites and 36 tests in 3 suites.
- Full `xcodebuild -project LingxiIOS.xcodeproj -scheme LingxiIOS ... test` after preparing the repository-local FFI fixture: 154 tests in 10 suites passed, `** TEST SUCCEEDED **`.
- Receipt-aware `Scripts/run-ios-gates.sh --simulator` after regenerating a worktree receipt: prerequisites, tooling, package, simulator, results, bundle, and receipt-after passed. Its existing visual comparison step remains failed because `iphone-light-return-idle.json` is missing; this is an evidence-capture prerequisite, not a test assertion failure.
- `git diff --check` passed.

## Additional 123 / #+= / emoji alignment decision

The supplied native 123 reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.09.04 PM.png` and current real Files capture `assets/2026-11-16-keyboard-gui-followup/numeric-current-try2.png` have identical pixels throughout the keyboard region (`y >= 1450`): mean absolute difference `0.0`, with zero pixels above difference 20. The corresponding native `#+=` reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.10.06 PM.png` and `symbol-postfix-current.png` also have keyboard-region mean difference `0.0`. No numeric or symbol layout change is justified.

A custom keyboard extension cannot select Apple’s native emoji keyboard as a targeted destination. Lingxi currently uses `advanceToNextInputMode()` for the Globe/input-mode action, which advances the system input-mode chain and does not expose a public “open native emoji keyboard and return to this extension” operation. Even if the system emoji mode is reachable in a particular keyboard order, its return/input-mode state is owned by UIKit and cannot be bound to Lingxi’s current scheme/session. The native emoji screenshot is therefore a visual reference only; the safe product path is to keep an extension-owned emoji panel and align its layout/data within the extension’s offline boundary, rather than pretending to invoke the system emoji keyboard.

The native emoji reference is `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.29.53 PM.png`. The current local panel remains structurally different because `KeyboardPanelCatalog` intentionally has no system emoji database, search, history, or network. That gap remains open for a separately scoped native-like local panel implementation.

## Native-like local emoji panel implementation

The extension now presents its local emoji catalog with a native-style search header and unboxed color emoji glyphs. `/Volumes/TBU/Workspace/Lingxi-gui-acceptance/apple/ios/LingxiKeyboard/KeyboardRootView.swift` draws `Search Emoji` in the candidate strip when the emoji layer is active, draws local emoji values without the ordinary white key surfaces, and keeps the existing bottom controls, touch bindings, accessibility elements, and offline catalog unchanged. This is a presentation alignment inside Lingxi; it does not invoke or proxy Apple’s emoji keyboard.

The Release build and all 154 Xcode tests passed after this change. A fresh host screenshot after reinstall showed `引擎停用`, so the simulator’s current app-group/dictionary activation state prevented a valid post-change emoji interaction capture. That screenshot is excluded from acceptance evidence; the code is compiled and the behavior remains pending real-host visual verification after resources/full access are restored.
