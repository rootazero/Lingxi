# iOS independent dictionary validation — 2026-11-13

Implementation is in the dictionary-updates worktree. This report describes local validation, not a published channel or released app.

- Full Apple shared package: 34 tests passed (10 voice, 15 dictionary, 9 AI). Dictionary coverage uses real loopback HTTP and real files, including corruption, 304/cache, cancellation, throttling, rollback, ignored reminders and offline configuration-directory relocation.
- Full pure iOS package: 262 tests passed (test products: 92, 67, 35, 32 and 36 tests). New tests cover App Group host/keyboard resolution without a bundled dictionary, incomplete staging, unavailable learning storage, official auxiliary provenance and legacy auxiliary migration.
- Rebuilt the current Rust FFI archive for aarch64-apple-ios-sim through the project Cargo guard; no stale archive used.
- Unsigned arm64 simulator build of the real host app and keyboard extension: `xcodebuild ... -scheme LingxiIOS -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build` succeeded. This compiles the new UIKit update controls and native resource validator.
- Generated the tracked sample FFI fixture with `apple/ios/Scripts/prepare-ios-ffi-tests.sh`. Real simulator tests: `-only-testing:LingxiIOSAppTests -only-testing:LingxiKeyboardTests/KeyboardLifecycleTests` passed: 66 host/settings tests and 27 keyboard lifecycle tests.
- Adding the new update row changed the stable settings registry count from 81 to 82; the corresponding assertions were updated after the simulator run exposed the two failures.

The keyboard extension does not instantiate the downloader. Host foreground activation checks for updates and activates complete validated releases in the App Group. Keyboard activation resolves that completed record and rebuilds its engine; hiding the keyboard deactivates and destroys its prior engine. No hashing or network operation was added to key handling.

Not validated: physical iOS device, signing/distribution, a live production channel, OS background transfer/suspension behavior, full simulator UI/voice/FFI suites beyond the selected host and lifecycle suites. No perpetual iOS background update discovery is claimed. Linux and Android do not have clients in this repository; their standard configuration-directory contract is documented, not presented as implemented apps.
