# Windows TSF candidate L1: signed local QA

Tested 2026-11-26 on Windows 11 Pro x64 build 28000, an active RDP desktop with one monitor at 192 DPI (200%). Source for the signed binaries: `5cbece03`. This is a local QA package, not a publicly trusted release. The installed tests used existing local dictionaries and did not change the user's Lingxi settings.

## Installation and trust

The operator approved this exact package and a same-scope upgrade of the existing all-users installation at `C:\Program Files\lingxi`. Setup and its two signed TSF payload files matched the offline extraction hashes:

| File | SHA-256 |
| --- | --- |
| `lingxi-local-qa-setup.exe` | `B65B6691F55FA7ABC9D8FEADB2AF7F6557DD289ED850858A7467E303A83E12F9` |
| `lingxi_windows_tsf.dll` | `E5921933DD953B6F857B178D680331CAF506174F7505756E06AE81033602B49A` |
| `lingxi-tsf-register.exe` | `A9FCB59561ADFBA999170E36B25B786E3758A8DA121A718A5BED99FAC76F908D` |
| Installed `lingxi.exe` | `38BD65D538245B6CB069B9AC4AAEF80D97BFF8ADA6CD464DE62E546720AC5954` |

The first certificate import attempt could not display the normal Windows confirmation and did not add trust or start Setup. The interactive flow added only signer `5392B63821475DBB59F374F7898E33CFD6D2BC3E` to `CurrentUser\Root`; Windows Authenticode returned `Valid` for Setup, the embedded DLL and the registrar. Setup ran with the same scope and directory, returned `0`, committed the side-by-side generation, and reported no restart required. The trust entry was removed after Setup exited; the exact signer was absent from both CurrentUser and LocalMachine Root on final readback. The Windows input-method list and default override were unchanged.

The registered DLL path became `C:\Program Files\lingxi\tsf\versions\a4682008a93b41d1b54b7bedb89dbdfd\lingxi_windows_tsf.dll`. New Notepad and Edge processes both mapped that exact DLL path, and its file hash matched the packaged DLL.

## Real-host checks

Notepad `11.2609.11.0` used a disposable blank text file. Edge `158.0.4370.33` used a separate temporary profile and a local HTML text field. The test established the foreground window and edit focus before injecting keys, read inline/committed text through UI Automation, and measured the native candidate HWND in physical pixels. Early Edge runs did not establish working keyboard input with accessibility focus alone; clicking inside the owned HTML input before testing produced a passing run.

| Check | Notepad | Edge |
| --- | --- | --- |
| Fixed collapsed width and one row | `nihc`: 4 words; `nihao`: 6 words. Both `796 × 77` px. | Same counts and bounds size. |
| Explicit `[` expansion, then `]` collapse | `nihc` grows to `796 × 337` px and returns to `796 × 77` px. | Same. |
| Number keys use the active row | After expanding `nihc` and tabbing to the next row, `1` commits its displayed first word `你喝茶`, not `你还吃`. | Same. |
| Selection | Space → `你好`; `2` or Tab then Space → `你号`; mouse click → `你好`. | Same. |
| Configured `=` / `-` paging | Forward shows a different four-word page; backward restores the first six-word page. | Same. |
| Raw Enter and Esc | Full-pinyin Enter commits `nihao`; Esc cancels uncommitted inline text and hides the popup. | Same. |
| Focus change | Not separately exercised. | Moving focus to the fixture button hides the popup. |

Two fresh Edge processes used copies of the offline settings snapshot and dictionaries under isolated `APPDATA` directories. With the pinyin line enabled, `nihao` kept the same six numbered candidates and width while the native window height increased from 77 to 117 px. With vertical layout and Xiaohe double pinyin, `nihc` displayed eight numbered candidates in a `192 × 532` px window with no expansion control. Enter committed the raw `nihc`; a separate input followed by `2` committed the displayed `你号`. Both processes mapped and verified the same installed DLL. The original settings snapshot SHA-256 was unchanged.

### Timing probe (not performance certification)

In each host, 30 repetitions started with no visible candidate window, injected `n` and polled for a visible native window with a candidate label, then sent Esc and confirmed the fixture cleared. The measured interval starts before key injection and ends when the polling call observes native visibility and text. It includes scheduling and polling overhead, is not a pixel/compositor measurement, and does not isolate TSF key-handler time. Percentiles use nearest rank.

| Host | Samples | P50 | P95 | P99 |
| --- | ---: | ---: | ---: | ---: |
| Notepad | 30 | 13.08 ms | 14.15 ms | 15.41 ms |
| Edge | 30 | 12.96 ms | 13.71 ms | 14.10 ms |

## Still open

No live evidence for 100% or 150% DPI, monitor transitions, extremely narrow work areas, screen-reader speech, live host veto/view replacement, or changing layout settings during an active composition. The RDP test desktop exposed one monitor; its display settings were not changed. Native layout/COM tests and accessible-label assertions are not substitutes for those installed scenarios. No production P95 target is certified by this run. This work does not enable system or Workbench L2.

Local logs and the scripts are under `%LOCALAPPDATA%\Temp\lingxi-local-qa-candidate-pzRfgz\`: `approved-qa-interactive.stdout.log`, `approved-setup-31bb569291534f18be9de4a69fc684f4.log`, `installed-fixtures-run6.log`, `installed-isolated-settings.log`, `run-approved-candidate-qa.ps1`, `test-installed-candidate.ps1` and `run-isolated-settings-qa.ps1`.
