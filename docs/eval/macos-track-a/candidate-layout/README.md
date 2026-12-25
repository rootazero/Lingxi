# Track A candidate layout evidence

> Revised 2026-12-25: the desktop screenshots named below were removed before the repository was made public, because they showed personal file names and other app windows. The written observations are unchanged.

- Captured: 2026-10-07 local time 07:47–07:52 (menu bar time in the PNGs)
- macOS: 27.0.1, build 26A434
- Hardware: Apple M3 Max; built-in Color LCD, 3024×1964 Retina
- Application: TextEdit, real installed `~/Library/Input Methods/Lingxi.app`
- Input source confirmed after target activation: `com.lingxi.inputmethod.TrackA.Hans`
- Vocabulary opened by host: local `~/Library/Application Support/Lingxi/dict/base.lx`, 54,856,656 bytes
- Bundle fallback: `Contents/Resources/seed.lx`, 6,814,344 bytes; `base.lx` absent from bundle
- The PNGs were 3024×1964 RGBA Retina captures from the real desktop. The Safari and lock-screen captures from failed attempts are intentionally excluded.

## Confirmed in TextEdit

| Evidence | Actual observation |
|---|---|
| `textedit-zhongguo-collapsed.png` | `zhongguo` marked text; default horizontal one-row panel; six candidates fit by measured text width |
| `textedit-zhongguo-expanded.png` | Right bracket key code 30 expands the horizontal panel to four rows with 26 visible candidates |
| `textedit-zhongguo-collapsed-after-expand.png` | Left bracket key code 33 returns the panel to one row |
| `textedit-number2-commit.png` | Numeric key code 19 commits candidate 2, `中过` |
| `textedit-space-commit.png` | Space commits the highlighted candidate, `你好` |
| `textedit-tab-highlight.png` | Tab moves highlight from candidate 1 to 2 while `zhongguo` remains marked; no commit |
| `textedit-backspace.png` | Backspace changes marked `zhongguo` to `zhonggu` and refreshes candidates |
| `textedit-escape.png` | Escape clears marked text and hides the candidate panel |

## Current acceptance status

- Passed with real evidence: bundle resource provisioning, local Rime-derived `base.lx` precedence, TextEdit marked text, horizontal dynamic packing, collapse/expand, numeric selection, Space, Tab, Backspace and Escape.
- Not yet accepted: Enter commit, Terminal, Xcode, browser, arrows/page navigation, full-screen Space, multiple Spaces, multiple displays/scaling, dark/light appearance, secure input, vertical orientation, AX/click selection.
- An Enter attempt before the session became unavailable hid the candidate panel while leaving italic marked `nihao`; this is recorded as an unresolved runtime concern and is not marked passed.
- A later attempt to refresh the TextEdit document and reselect the input source caused macOS to switch to ABC and then show the lock screen. No screenshot from that attempt is evidence, and no password or unlock bypass was attempted. The remaining matrix is externally blocked until the real user session is unlocked and the target app can be reselected explicitly.

Task 5 remains `in_progress`.
