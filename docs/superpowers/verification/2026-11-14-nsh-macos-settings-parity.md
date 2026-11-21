# Windows NSH macOS settings parity verification

Date: 2026-11-14
Worktree: `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`
Fix-round-3 evidence-integrity update; source package remains `68790bf92a8c8dcb4f85b0f90447bb10e9e02214` (`test(nsh): clarify paged selection descriptions`)
Status: **IN PROGRESS / BLOCKED by one mandatory native Windows keyboard gate**

This record covers the rebuilt Windows package and fresh native evidence after the reviewed Task4A source fixes. Task4A fixed page-local candidate rendering with absolute selection callbacks and removed Workbench key bindings while Preferences is open. No core, ABI, generated, dependency, framework or product changes were made in this fix round. The parent owns the final branch report.

## Package identity and commands

The package was rebuilt from the current worktree with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows.ps1
```

Exit code: 0. Log: `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-postfix-build-windows.log`.

The required NSH commands targeted this worktree explicitly:

```powershell
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop
```

Both exited 0. The check log is `task4-postfix-nsh-check.log`; it reports `checked lingxi-desktop (300ms)` and a successful Rust crate build. The test log is `task4-postfix-nsh-test.log`; its exact result is **64 tests: 64 passed, 0 failed (57.4s)**. The earlier 69 count was a count of success-marked lines, not the test total.

The canonical Rust source result is **41 passed** in `task4a-cargo-all-targets.log`. Rust source did not change after that run, so it remains applicable to this package rebuild. The new direct host measurement was run with:

```powershell
Set-Location platform-only/windows
cargo run --release --example l1_perf
```

Exit code 0. Log: `C:/Temp/lingxi-nsh-settings-parity-20261114/task4-postfix-l1-perf.log`:

```json
{"mode":"release","samples":201,"scope":"WindowsHost::process_key plus owned snapshot; excludes NSH rendering","p50_ms":1.374800,"p95_ms":1.702200,"p99_ms":2.156500,"max_ms":2.379200}
```

The new release package identity is:

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` | 66,035,200 | `9cbf4fa3d2341a54b9dd904256fa93e961c37b7e2c06a276780ed8ce5bb1efa1` |
| `nsh/desktop/.nsh/out/lingxi-desktop.zip` | 75,036,269 | `be99e337a8b47ca532bd073927bfd0ca865143f408309dce990625780f11a605` |
| packaged `base.lx` | 53,270,120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| packaged `domain.lx` | 38,329,568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |

The packaged dictionaries match the official `core/data/out/base.lx` and `core/data/out/domain.lx` byte-for-byte. Machine-generated readback files are `task4-postfix-package-hashes-sha256.txt`, `task4-postfix-package-sizes.txt`, and `task4-round3-package-identity.json` under the evidence root. The identity manifest records source commit `68790bf92a8c8dcb4f85b0f90447bb10e9e02214`, package paths, byte sizes and full 64-hex SHA-256 values.

## Round3 current-package native evidence

All round3 launches used `System.Diagnostics.ProcessStartInfo` with `UseShellExecute=false` and fresh child-only APPDATA paths. No global environment or real-user configuration was changed. Screenshots were bounded to the package-owned HWND. The per-monitor-V2 measurement thread used 192 DPI and restored the previous context in `finally`.

Fresh five-page captures cover both requested logical client sizes: 1000×800 → 2000×1600 physical pixels and 640×800 → 1280×1600 physical pixels. The wide layout uses left category navigation; the narrow layout uses compact top navigation. Candidate orientation controls and the width slider remain visible. Machine-readable output is `task4-round3-native-corrected.json`; it contains ten captures, the current executable SHA-256 `9cbf4fa3d2341a54b9dd904256fa93e961c37b7e2c06a276780ed8ce5bb1efa1`, 66,035,200 bytes, launch timestamp and the fresh APPDATA path. Screenshots use `screenshots/round3-corrected-{1000,640}-*`.

The round3 Preferences output is `task4-round3-native-preferences.json`. It opened all five categories, applied threshold values 1, 2, 3 and 4, reloaded with 4 visible, and restarted with the same isolated APPDATA with 4 visible. Its two launches and five page screenshots use the `round3-postfix-appdata` and `round3-native-*` paths. A fresh typed-invalid configuration probe against the same executable is `task4-round3-native-invalid-config.json` with screenshot `screenshots/round3-invalid-config.png`; it showed the configuration error and dictionary-unavailable state. The applied-but-unsaved result below is also fresh round3 evidence.

The current release directory was copied to `C:\Temp\lingxi-nsh-settings-parity-20261114\round3-postfix-long-package\lingxi-installed-resources-with-a-deliberately-long-path-for-settings-parity-20261114`. The copied executable was hashed before launch and matches the current executable SHA-256 above; copied official `base.lx` and `domain.lx` also match the source hashes. At both sizes the dictionary page displayed the wrapped `\\?...base.lx` path and 600,000 entries / 434,942 keys. Replacing `config.json` with a directory and applying a threshold displayed `已生效但未保存：configuration I/O failed: 拒绝访问。 (os error 5)`. Machine-readable output is `task4-round3-native-long-corrected.json`; it has dictionary and real-error captures at both sizes, with screenshots `screenshots/round3-longpath-{1000,640}-{dictionary,real-error}.png`. Valid configuration and the per-thread DPI context were restored in `finally`.

Earlier round2 JSON and screenshots remain preserved as historical records. They are not used as the current five-page, threshold, or long-path evidence.

## Native keyboard and candidate evidence

The rebuilt package was tested with physical `SendKeys` against the foreground owned window. The page-size-5 `ni` case exposed page 1 buttons `1 你`, `2 尼`, `3 妮`, `4 拟`, `5 泥`. After `下一页`, page 2 exposed `1 妳`, `2 倪`, `3 逆`, `4 暱`, `5 腻`. UI Automation `InvokePattern` on visible button `1 妳` committed exactly `妳` once, cleared the encoding and left `已提交：妳`. This is the fresh native page-local display and absolute-index selection evidence; it uses UIA invocation for the visible candidate, not a physical mouse click. JSON: `task4-native-fix-round1.json`; screenshots: `fix-round1-page1-n.png`, `fix-round1-page2-n.png`, `fix-round1-page2-click-commit.png`.

The fresh pre-Space navigation probe entered `nihao`. Before commit, Down changed the visible page and selected `你要`, Tab retained `你要`, and Right changed the selection to `你还`. Space then committed exactly `你还` and cleared the encoding. This proves a visible navigation change and selected-text commit, rather than raw composition persistence. JSON: `task4-native-composition-navigation.json`; screenshots: `composition-before-navigation.png`, `composition-after-down.png`, `composition-after-tab.png`, `composition-after-right.png`, `composition-after-space-commit.png`.

The Xiaohe probe showed decoded composition `nihao` for raw input `nihc`; the isolated raw commit record preserved the raw sequence (`已提交：nihaonihc` with the earlier full-pinyin result in that probe). The evidence does not claim that decoded `nihao` was committed. Numeric selection, candidate orientation and pause/resume were also exercised. Existing NSH tests cover the headless state contract; this record reports only the new package's native observations.

## Outstanding mandatory gate: Preferences keyboard

The rebuilt package still fails the mandatory native Preferences category keyboard gate. A real physical click on General established `HasKeyboardFocus=true`; twelve physical TAB events all left focus on General, and TAB+Space and TAB+Enter left General active. A second probe used UIA `SetFocus()` on Candidate. UIA reported `IsKeyboardFocusable=true` and `HasKeyboardFocus=true`, but physical Space and Enter left Candidate focused and left the General page's 23 UIA names unchanged. Evidence: `task4-postfix-preferences-focus.json`, `task4-postfix-preferences-candidate-focus.json`, and `task4-postfix-preferences-focus.log`.

This is a native Windows runtime/framework observation, not a headless test limitation. The generated installed declarations state that `ViewRef.focus()` and `focusable` provide Tab traversal on platforms that implement it and explicitly describe macOS/web behavior; they provide no Windows focus traversal guarantee. `KeyBindingOptions.passThrough` controls whether a key consumed by an app binding continues to the platform, but it does not provide focus traversal or button activation. The repository's `nsh/desktop/Workbench.tsx:71-78` removes its Workbench bindings while Preferences is open, so this failure is not reported as a Workbench shortcut consuming those keys. The installed runtime contains only `nsh-windows-app.exe` and `nsh-windows-host.exe`, with no readable implementation or supported public Windows focus traversal API.

The safe disposition is to leave this gate blocked and report it. A custom Preferences focus router could implement explicit Tab/Space/Enter state, but it would create app-owned traversal and accessibility semantics without a supported runtime contract and risks a Tab trap. No such product or framework edit was made in this fix round.

## Performance and limits

The historical real-pixel presentation P95 values remain **63.6063 / 33.0539 / 32.2648 ms** across the accepted rounds, with `external_boundary_confirmed`; the ≤20 ms P95 target remains unmet. The new direct-host measurement above excludes NSH rendering and screen presentation and cannot replace the historical pixel result. No new pixel run was required because the Task4A source changes did not touch presentation timing.

This record does not claim installer/signing, separate-user installation, second-display, macOS, Linux or Android acceptance. Overall Task4 status remains **in progress / blocked** until the native Windows Preferences keyboard gate has a supported runtime solution or an approved scope change.

## Evidence index

All generated native scripts, logs, JSON and screenshots are outside Git at:

`C:/Temp/lingxi-nsh-settings-parity-20261114/`

The current-package fix-round-3 evidence index is `task4-round3-package-identity.json`, `task4-postfix-package-hashes-sha256.txt`, `task4-postfix-package-sizes.txt`, `task4-round3-native-corrected.json`, `task4-round3-native-preferences.json`, `task4-round3-native-invalid-config.json`, `task4-round3-native-long-corrected.json`, the four `task4-round3-native-*.log` files, and the `screenshots/round3-*` captures. Earlier round2 JSON and screenshots remain preserved as historical records and are not used as the fresh five-page, threshold, invalid-config or long-path evidence.
