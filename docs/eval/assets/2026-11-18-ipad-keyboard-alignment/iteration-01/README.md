# Iteration 01 — iPad footer navigation

- Profile: 756pt iPad mini, iOS 27.2, UDID `F3ECEDBD-96D4-4089-BC81-BED6C649F564`
- Host: `com.apple.DocumentsApp`, Search field
- Build: signed simulator build from the current worktree; extension SHA-256 `be011309a6e4fdc24ba2e4a60d6b458c80b2f1928b26d879267b0d05252ee02c`
- Picker evidence: `identity/picker.png`; `灵犀键盘 — 灵犀（中文）` is highlighted.
- Code change: iPad alphabet and panel footers use emoji navigation on the left and numeric navigation on the right; the compact iPad `switchToLatin` rewrite that produced `abc` was removed. UIKit dictation remains enabled through `hasDictationKey = false`; no custom microphone action is drawn.
- Touch evidence: `alpha/actual.png` shows the emoji and `123` footer controls; tapping the right control entered the numeric panel, and tapping the left emoji control entered the emoji panel (`/tmp/lingxi-task2-emoji-navigation.png`).
- Numeric comparison: `numbers/actual.png` compared with `reference/mini/native-numbers.png` using crop `(0, 1480, 1512, 836)`.
- Metrics: `fractionPixelsDifferent=0.5352728411938938`, `meanAbsoluteChannelDifference=17.945080767997435`, `maxChannelDifference=255`.
- Residuals: the native host footer contains system undo/dictation controls and different native material/content; the extension footer has the requested emoji navigation but no custom microphone because public keyboard extensions cannot start dictation. The full difference is retained in `numbers/difference.png` and `numbers/side-by-side.png`; this iteration is evidence, not a pixel-identical pass.
