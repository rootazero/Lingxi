# iPad Split Keyboard Design

**Date:** 2026-11-18
**Status:** Approved implementation direction; native geometry remains evidence-driven during implementation

## Goal

Add a real iPad split keyboard form to Lingxi without changing the existing contiguous iPad keyboard. Split mode must render, hit-test, and expose accessibility targets from the same left/right geometry, preserve all existing L1/L2 behavior, and be selectable without private UIKit keyboard APIs.

## Non-goals

- Do not call private keyboard APIs, inspect private UIKit keyboard state, or copy Apple keyboard data.
- Do not replace the custom canvas with a second UIKit key hierarchy.
- Do not change iPhone geometry or the existing iPad compact/full contiguous profiles.
- Do not make AI or network work part of layout selection.

## Architecture

`KeyboardLayoutMode.iPadSplitPortrait` is a distinct mode. `IPadSplitGeometry` owns split rows and panel rows; `KeyboardGeometry.place` remains the only code that converts rows into visual, hit, and accessibility frames. The center gap is represented by two independent row segments, not by invisible keys or overlapping hit regions.

The public UIKit keyboard-extension surface does not provide a supported “system keyboard is split” signal. Therefore the product exposes an explicit persisted iPad form setting (`full` or `split`) and passes it through `KeyboardTraits`. This is intentionally not inferred from private state or guessed from one incidental view size. The default remains `full` for backward compatibility; selecting `split` is the supported activation path.

## State and interfaces

### Shared configuration

Add `IOSKeyboardForm: String, Codable, CaseIterable, Sendable` with `.full` and `.split`, display names `全宽` and `分离`. Add `iPadKeyboardForm` to `IOSConfiguration`, defaulting to `.full`, decode it as optional with `.full` fallback, and encode it as `ipad_keyboard_form` without bumping schema version 3. Add `withIPadKeyboardForm(_:)`.

### Traits and mode selection

Add `iPadKeyboardForm` to `KeyboardTraits` with a default `.full` initializer value so existing call sites remain source-compatible. `KeyboardGeometry.mode` returns `.iPadSplitPortrait` only for iPad portrait support envelopes when `traits.iPadKeyboardForm == .split`; all other iPad cases retain `.iPadCompactPortrait` or `.iPadFullPortrait`.

`LingxiKeyboardViewController.refreshKeyboard()` passes `effectiveConfiguration.iPadKeyboardForm` into `KeyboardTraits`. Height selection remains the existing 340pt compact / 403pt full profile; split is a form of the same canvas, not a new height.

### Split geometry

Create `IPadSplitGeometry.swift` with:

```swift
static func rows(width: Double, action: KeyboardReturnAction,
                 state: KeyboardInputState,
                 policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row]
```

The function supports alphabet, numeric, symbols, emoji, and emoticons. Alphabet and numeric/symbol rows use two side-by-side row segments separated by a measured, non-interactive center gap. The footer is also composed of left and right segments. No key may straddle the gap. `KeyboardGeometry.Row` is extended only if necessary to express multiple independent segments without changing existing row callers; prefer returning flattened rows with explicit left/right bounds and per-key gaps when that preserves the current placement pipeline.

Split key labels/actions are the same actions used by the contiguous iPad form. Only positions, widths, and footer grouping change. Panel row counts and glyph ordering remain sourced from the existing `IPadPanelGeometry` content definitions so split mode cannot drift semantically from full mode.

The first implementation must use the native iPad mini iOS 27.2 screenshot as the geometry source. Record the reference crop and measured values in `docs/eval/2026-11-18-ipad-split-keyboard.md`. If the runtime cannot expose split mode through supported Device Hub interaction, record that limitation explicitly and use the documented conservative profile; never present an unobserved Apple measurement as fact.

## Interaction and accessibility invariants

- The center gap contains no `KeyboardKeyLayout`, no accessibility element, and no touch target.
- Every rendered split key has `hitFrame.contains(visualFrame)` and `accessibilityFrame == hitFrame`.
- Left and right target rectangles never overlap each other or the center gap.
- The existing `KeyboardRootView` drawing, touch routing, and accessibility traversal continue to consume `KeyboardLayout.keys`; no alternate hit-test path is allowed.
- Switching between full and split form is a configuration change consumed on the next keyboard activation, matching the existing configuration lifecycle.

## Settings surface

Add `iPadKeyboardForm` to the Chinese input settings category. Render a two-segment control in `SettingsCategoryViewController`, persist through `SettingsModel.updateIPadKeyboardForm(_:)`, and add the descriptor/title/disposition registry entries. Explain that this controls Lingxi's iPad form and is not a private-system-state mirror.

## Verification evidence

1. Swift layout tests cover mode selection, split row counts/order, center-gap exclusion, bounds, hit/accessibility equality, and full-mode regression.
2. Configuration tests cover default, round-trip encoding, and schema-3 files missing the new field.
3. iOS settings tests cover the segmented control persistence path.
4. Build and package tests run from `apple/ios`, never repository root.
5. Device Hub captures full and split Lingxi screenshots at the same iPad mini profile. `apple/ios/Scripts/compare-ipad-panels.py` compares reference and candidate crops without resampling and records `metrics.json`, overlay, difference, and side-by-side output. Report P50/P95/P99 only when measured; do not claim parity from a visual inspection alone.

## Trade-offs

An explicit form setting adds a small persistent setting and does not automatically follow the user's Apple keyboard split preference. This is the honest public-API boundary and avoids private API dependence. A future supported host signal can replace the setting's source without changing `IPadSplitGeometry` or the layout/accessibility pipeline.
