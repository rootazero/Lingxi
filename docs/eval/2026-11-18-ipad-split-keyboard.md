# iPad split keyboard implementation evidence

Date: 2026-11-18

## Implementation

- Configuration: `IOSKeyboardForm.full` / `.split`, persisted as `ipad_keyboard_form`; legacy and missing values fall back to `.full`.
- Layout mode: `KeyboardLayoutMode.iPadSplitPortrait`.
- Geometry: `IPadSplitGeometry` creates two weighted side segments with a real center gap; `KeyboardGeometry.place` derives visual, hit, and accessibility frames from the same segments.
- Settings: Chinese input exposes `iPad 键盘形态` with `全宽` and `分离`; the detail states that it controls Lingxi's custom keyboard and does not read private system keyboard state.
- Existing full iPad geometry remains the default path.

## Automated verification

Environment: Xcode 27.2 (27B52), Swift package tests from `/Volumes/TBU/Workspace/Lingxi/apple/ios`.

- `swift test`: passed.
- `python3 -m pytest Tests/Tooling`: `88 passed`.
- `xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS -sdk iphonesimulator -configuration Release -derivedDataPath apple/ios/.build/ios-simulator-derived build`: `BUILD SUCCEEDED`.
- Split layout tests cover 756×340, 834×340, and 1032×403 profiles, all panel layers, center-gap presence, bounds, hit/accessibility containment, distinct identifiers, footer semantics, and full-form fallback.

## DeviceHub evidence

Device: iPad mini (A20 Pro), iPadOS 27.2, UDID `F3ECEDBD-96D4-4089-BC81-BED6C649F564`.

- Native reference: `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/safari-after-location3.png`.
- Custom split experiment: `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/lingxi-split-device.png`.
- DeviceHub crop showing the custom split keyboard: `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/lingxi-split-keyboard-after-wait.png`.
- The final signed Release build was reinstalled after the experiment; extension executable SHA-256: `70e796cada01ec40162808294e15faa1773c1b1dd26fd9883ac29b29032db6fe`.
- The final source default is `.full`; the experimental `.split` default was not retained.

The custom screenshot visibly exercises two independent left/right key groups, a non-interactive center gap, and split footer distribution. It is runtime evidence of the implemented form, not evidence of Apple's private system split state.

## Pillow comparison

The comparator was run at original resolution with identical `1512×1136` crops:

- Self comparison of the custom screenshot: `fractionPixelsDifferent=0.0`, `meanAbsoluteChannelDifference=0.0`, `maxChannelDifference=0`.
- Custom split versus the available native contiguous keyboard reference: `fractionPixelsDifferent=0.6317558126537`, `meanAbsoluteChannelDifference=16.276331212584147`, `maxChannelDifference=255`.
- Outputs: `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/compare-custom-self/` and `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/compare-custom-vs-native/`.

The second comparison is intentionally a diagnostic, not a parity score: the native reference is contiguous rather than split and the two keyboard envelopes are vertically different. It confirms that the comparator catches the expected structural difference; it cannot establish pixel parity for a native split form.

## Height-alignment evidence

The user-provided iPad mini references are:

- Lingxi before: `/Users/zouguojun/Desktop/Screenshot iPad mini (A20 Pro) 11-18-2026 at 5.41.16 PM.png`.
- Native: `/Users/zouguojun/Desktop/Screenshot iPad mini (A20 Pro) 11-18-2026 at 5.41.25 PM.png`.

The original Lingxi screenshot's first visible white key row began at y=1722, while the native screenshot began at y=1762. The compact iPad hosted height was reduced from 340pt to 265pt, the compact mode envelope was lowered to accept the resulting hosted canvas, and compact rows were offset only for the reduced runtime envelope so existing 340pt layout tests remain stable. iPad diagnostic/status text is suppressed in the candidate strip while real candidates remain drawable.

The final rebuilt screenshot is `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/final-height-aligned2.png`. It was captured after installing the Release build, provisioning dictionary release `2026.11.17.1`, launching Safari, and selecting `灵犀键盘 — 灵犀中文` in DeviceHub.

Python comparison used the original-resolution keyboard crop `(x=0, y=1450, width=1512, height=866)` with no resampling:

- Lingxi first visible white key row: y=1762.
- Native first visible white key row: y=1762.
- `fractionPixelsDifferent=0.06836913620978285`.
- `meanAbsoluteChannelDifference=4.315550525231049`.
- `maxChannelDifference=255`.
- Difference bounding box within the crop: `(12, 312, 1500, 864)`; the toolbar/envelope above the first key row is aligned.

The final comparison output is `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/final-height-compare/`; overlay is `/Volumes/TBU/Workspace/Lingxi/apple/ios/.build/split-keyboard-recon/final-height-overlay2.png`. The remaining nonzero pixels are inside key labels, symbol glyphs, and footer icon rasterization; the height, toolbar, key-body positions, and text baselines are aligned.


## Evidence limitation

The iPad mini native keyboard showed the normal contiguous keyboard. Long-press attempts on the native bottom-right keyboard control did not expose a split menu. No supported UIKit API or public runtime signal for Apple's split state was found, and private keyboard APIs are forbidden by the project rules. Therefore this change deliberately implements an explicit Lingxi setting instead of claiming automatic synchronization with Apple's system preference. Exact native split measurements and a native split screenshot remain unverified.
