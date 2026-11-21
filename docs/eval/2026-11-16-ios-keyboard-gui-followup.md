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

### Emoji panel organization

The native reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.29.53 PM.png` shows a `Search Emoji` pill, one category title, a 7-column × 4-row grid of 28 emoji, and an unboxed category footer. The local panel now follows that structure inside the extension:

- the header remains `Search Emoji`;
- the active category title is left-aligned below the header;
- the iPhone layout presents 28 values as four rows of seven, with vertical swipe advancing or reversing the 28-item page;
- the footer exposes `拼音`, `^_^` (颜文字), recently used, `Smileys & People`, `Animals & Nature`, `Food & Drink`, `Travel & Places`, `Activities`, `Objects`, `Symbols`, `Flags`, and delete through local buttons; the 颜文字 button is immediately to the right of `拼音` and enters the existing emoticon layer;
- selecting a category resets to its first page, updates the title, changes the grid, and highlights the selected footer icon;
- local emoji are rendered as unboxed color glyphs, while `拼音` and delete remain available for returning to Lingxi and editing;
- category buttons participate in the extension’s accessibility elements and activate through the same router path as touch.

The catalog is generated from Unicode Emoji 18.0 `emoji-test.txt` (`https://www.unicode.org/Public/emoji/latest/emoji-test.txt`, dated 2026-04-30) using fully-qualified sequences. Unicode’s `Smileys & Emotion` and `People & Body` groups are presented together as the native-style `Smileys & People` category. The source contains 3,963 fully-qualified sequences; 19 `E18.0` sequences were removed from the static catalog after the iOS 27.2 simulator rendered at least one as a missing-glyph box. The compatibility filter keeps the extension offline and avoids shipping visibly unsupported glyphs on the validated runtime.

The real Files captures `emoji-native-7x4-frequency.png`, `emoji-native-7x4-smileys.png`, and `emoji-native-7x4-smileys-page2.png` validate the first page, category selection, selected footer state, and vertical paging. The fresh `emoji-height-after.png` capture validates the adjusted height and bottom spacing against the native reference; `emoticons-from-emoji.png` confirms the `^_^` footer entry opens the existing 颜文字 panel. Native search/history semantics and Apple’s exact frequently-used ordering remain outside this local catalog. The header is a native-style presentation affordance; it is not a network-backed emoji search field.
## Geometry and tool limits

Fresh host geometry was recorded for this run as the DeviceHub display group `(632,126)` / `297x647` against `1206x2622` simulator pixels. The 402pt native and Lingxi Emoji screenshots were compared on the same resolution: the previous local footer dark-pixel band was approximately `y=2274–2336`, while the adjusted panel is `y=2304–2366` and the native reference is `y=2310–2363`; the system globe/microphone band remains `y=2458–2540`. The adjusted footer therefore closes the observed gap while preserving the 7×4 grid. The 440pt device was unavailable, so this is not a complete cross-device geometry matrix.

The simulator reported `VoiceOverTouchEnabled = 0` during this pass. DeviceHub exposed the remote simulator view but did not provide a verifiable normal VoiceOver gesture route in the current setup; no direct `accessibilityActivate()` call was used. VoiceOver activation remains unverified.

An ordinary Return replay in Files was not completed: Files search exposes a search return action, and Messages did not bring up a keyboard through the attempted remote composer taps. The synthetic test `returnUsesRawKeysThroughRenderedActionNotDisplay(_ sample: (IOSInputScheme, String))` covers the raw Return contract, but it is not system-host E2E evidence.

## Validation status

Passed:

- Release simulator build and installation with the expected existing Rust receipt.
- Swift package tests before the visual rollback.
- Same-host palette correction for ordinary keys and removal of the heavy outline.
- Full-pinyin Files mixed numeric, candidate, emoji, delete, and reinput path.
- Files numeric and `#+=` panel visual comparison.
- Native-like local emoji layout in real Files: 7×4 grid, category selection, footer state, vertical page swipe, adjusted height/bottom spacing, and 颜文字 entry immediately beside `拼音`.
- Settings selection and live activation of natural-code double scheme.

Open or blocked:

- Natural-code double mixed-literal behavior in the installed Files host.
- Exact native emoji search/history behavior and Apple’s frequently-used ordering; the local 7×4 categorized panel is validated within its offline boundary.
- Ordinary Return system-host replay.
- Genuine VoiceOver gesture activation.
- Complete fresh geometry matrix, especially 440pt and fresh 402pt native 26-key comparison.

The follow-up asset manifest contains SHA-256 entries for the key evidence files. Invalid replay screenshots are excluded from the evidence set.

## Automated verification

- `cd apple/ios && swift test`: passed after the 7×4 geometry, footer, and compatibility-filter changes, with test runs of 46 tests in 2 suites and 36 tests in 3 suites.
- Full `xcodebuild -project LingxiIOS.xcodeproj -scheme LingxiIOS ... test` after preparing the repository-local FFI fixture: 154 tests in 10 suites passed, `** TEST SUCCEEDED **`.
- Receipt-aware `Scripts/run-ios-gates.sh --simulator` after regenerating a worktree receipt: prerequisites, tooling, package, simulator, results, bundle, and receipt-after passed. Its existing visual comparison step remains failed because `iphone-light-return-idle.json` is missing; this is an evidence-capture prerequisite, not a test assertion failure.
- `git diff --check` passed.

## Additional 123 / #+= / emoji alignment decision

The supplied native 123 reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.09.04 PM.png` and current real Files capture `assets/2026-11-16-keyboard-gui-followup/numeric-current-try2.png` have identical pixels throughout the keyboard region (`y >= 1450`): mean absolute difference `0.0`, with zero pixels above difference 20. The corresponding native `#+=` reference `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.10.06 PM.png` and `symbol-postfix-current.png` also have keyboard-region mean difference `0.0`. No numeric or symbol layout change is justified.

A custom keyboard extension cannot select Apple’s native emoji keyboard as a targeted destination. Lingxi currently uses `advanceToNextInputMode()` for the Globe/input-mode action, which advances the system input-mode chain and does not expose a public “open native emoji keyboard and return to this extension” operation. Even if the system emoji mode is reachable in a particular keyboard order, its return/input-mode state is owned by UIKit and cannot be bound to Lingxi’s current scheme/session. The native emoji screenshot is therefore a visual reference only; the safe product path is to keep an extension-owned emoji panel and align its layout/data within the extension’s offline boundary, rather than pretending to invoke the system emoji keyboard.

The native emoji reference is `/Users/zouguojun/Desktop/Screenshot iPhone 18 Pro 11-16-2026 at 7.29.53 PM.png`. The current local panel now matches its validated structure—Search Emoji header, 7×4 grid, category footer, category selection, and paging—while remaining extension-owned. It intentionally does not provide Apple’s native search database, history synchronization, or exact frequently-used ordering.

## Native-like local emoji panel implementation

The extension now presents its local emoji catalog with a native-style search header and unboxed color emoji glyphs. `/Volumes/TBU/Workspace/Lingxi-gui-acceptance/apple/ios/LingxiKeyboard/KeyboardRootView.swift` draws `Search Emoji` in the candidate strip when the emoji layer is active, draws local emoji values without the ordinary white key surfaces, draws the `^_^` footer entry beside `拼音`, and keeps the existing bottom category touch bindings and accessibility elements. The Emoji content envelope is taller on the 402pt phone so the footer sits at the native measured position. This is a presentation alignment inside Lingxi; it does not invoke or proxy Apple’s emoji keyboard.

## Live resource initialization used for validation

The first post-merge install correctly contained no bundled dictionaries, but the simulator had no active App Group release and therefore displayed `引擎停用`. This is the expected independent-distribution failure state, not an emoji rendering failure. For the live check, the existing development-only channel `/Volumes/TBU/Workspace/Lingxi/distribution/dev_local_channel.py` was served locally, the Release app was rebuilt with its loopback channel URL, and the host App checked and activated release `2026.11.16.1`. The App Group then contained verified `base.lx`, `domain.lx`, `english-words.tsv`, and `emoji-annotations.tsv`; the Settings page reported `词库已就绪` and Files reloaded an engine-enabled Lingxi keyboard.

The valid post-initialization screenshot is `assets/2026-11-16-keyboard-gui-followup/local-emoji-panel-engine-ready.png`. It shows the local `Search Emoji` header, color emoji glyphs without ordinary white key surfaces, and the bottom controls that return to Lingxi. The first tap at the old coordinate opened Files search and is excluded; the second tap was recalibrated from the current screenshot and produced this valid panel capture. The loopback channel was used only for simulator validation and is not a production configuration.

The Release build and all 154 Xcode tests passed after this change. This validates the new panel in the real Files host with locally initialized dictionaries. Native emoji database/search/history parity, ordinary Return, natural-code double mixed-literal behavior, VoiceOver activation, and the complete geometry matrix remain open.
