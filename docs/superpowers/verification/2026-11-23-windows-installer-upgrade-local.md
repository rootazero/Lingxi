# Windows installer same-scope upgrades — local verification

Tested 2026-11-23 on the local Windows 11 x64 host with Inno Setup 6.7.4. Baseline installer logic from `414108ed`; upgrade implementation `4f7ba495`. The install tests used separate AppIds, directories and (where applicable) CLSIDs and profiles. During the isolated tests, the installed daily-use Lingxi was checked read-only: the classifier recognized it as an owned machine TSF install. The later manual upgrade is recorded separately below.

| Scenario | Observation |
| --- | --- |
| Current-user desktop-only, 1.0.0 → 1.0.1 | Inno classified mode `11`, verified the installed payload, committed and exited `0`; the updated uninstaller removed the fixture. |
| Signed all-users TSF, 1.0.0 → 1.0.0 | Mode `12`; SHA-256 matched the new DLL, helper and changed desktop bundle. Registered machine CLSID/profile, language list and default did not change. The signatures used different temporary signers. To avoid OS auto-loading the old test DLL before this copy test, only the old fixture's list append was omitted. |
| Existing TSF occupied | Real mapped DLL: phase `begin` returned `30`, before any product writes or recovery snapshot. A separate stock-list run confirmed unrelated hosts can retain the DLL; switching keyboards alone does not necessarily unload it. |
| Desktop executable occupied / new lock after preflight | Mapped EXE refusal before writes (`7`); lock acquired after `begin: 0` stopped copy (`5`), and `restore: 0` recovered the old package and uninstall record. |
| Missing new file after copy (both scopes) | Injected Inno exclusion caused `verify: 32` and exit `40`; old installed hashes and uninstall metadata matched after `restore: 0`. The machine list was unchanged. |
| Abrupt process exit after writes | Fixture exited `97` before post-copy verification; the next installer refused to write and retained the recovery copy. Used the transaction helper to restore and verify the isolated fixture, then uninstalled it. Setup does not promise automatic recovery from process loss. |
| Machine desktop-only → first TSF | Injected failure after profile registration returned `40`; old desktop and uninstall record recovered, added registration/cache removed. Clean retry appended exactly one input entry without changing the default; its uninstaller removed the fixture registration. |
| Wrong scope, invalid trust | Both wrong-scope selections rejected before writes (`20` classification); unsigned machine TSF payload refused with the old files unchanged. |
| Real hosts | Stock-list baseline in Notepad and upgraded fixture in Edge each showed `nihao` → `你好` and committed exactly once. Edge synthetic password input passed ASCII unchanged without candidates. The upgraded fixture's list entry was appended explicitly for the Edge test; an upgraded Notepad commit was not verified. |

PowerShell regression scripts `build-windows.test.ps1`, `windows-tsf-recipe.test.ps1`, `windows-install-state.test.ps1`, and `windows-upgrade-files.test.ps1` passed (including preserved external `config.json` and unmanaged file sentinels). Both recipe variants compiled, 15 Rust unit and one COM integration test passed, the Rust release built, and `nsh check` passed. These are not separate native data-migration tests for dictionary or learning contents; the installer does not include those locations in its file transaction.

The signed isolated machine test installer hashes (SHA-256) were `8ed0b240544fae333ac51903e8d77f91e23ddb93092f4a276f6a33aca6dfedcf` (old) and `7c55552ce8b01d1eaa28195f83b42353bb86a8c2ca64bc9e9e4cc6a709525c2a` (new). Logs are under the worktree's `.superpowers/sdd/2026-11-23-windows-installer-upgrade/`, particularly `desktop-native/`, `machine-native2/host-baseline.log`, `machine-native3/mapped.log`, `machine-native5/`, `legacy-a0e1127f/`, and `interrupt-b5f850e2/`.

Fixture trust, registration, default and language list were restored. Four test DLLs still mapped by Windows hosts and their empty fixture directories were queued for exact deletion on the next restart; no restart or host shutdown was initiated. The daily installation's DLL remained `E3AB6BFD317C57A02FC35AB15418988D3B1999930CB35B3FDE642A94BE8F6EFE`.

## Production-identity QA package

A separate local QA installer was built from `4f7ba4953db8575f553f5811aeaaf50cc03058d5` using a freshly generated NSH Windows package and the TSF built in a private Cargo target. A first staging attempt picked up a cached fixture DLL from a shared Cargo target; it was quarantined before signing/assembly and the shared output was repaired. Before and after signing, a registration-free `DllGetClassObject` call accepted the production CLSID and returned `CLASS_E_CLASSNOTAVAILABLE` for the fixture CLSID. The signed DLL and helper were hashed into the manifest before compiling the installer.

- Installer: `%LOCALAPPDATA%\Temp\lingxi-upgrade-qa-4f7ba495-1a454783\lingxi-setup.exe`.
- SHA-256: `56C87C59BF41398F475C9BF3A7F8F35DD283EB56193FDC0DDD5D7C4280B988A3`.
- Local-only signer: `80D2D7C4B93C82AA58747858F875BCDF3D783FBD`, expires `2026-11-26T19:41:53+08:00`. At build time the signer was not trusted and Windows PowerShell did not report `Valid`. The later manual test used separately authorized current-user trust, as recorded below.

### Manual upgrade of the daily installation

The user authorized temporary trust for the exact QA signer in `CurrentUser` and ran the interactive all-users upgrade. Two attempts hit the old DLL's write lock before modifying installed files. Switching keyboards and closing Notepad did not release the DLL from Explorer and Magpie (including its WebView2 subprocess). With explicit authorization, only Magpie was closed and Explorer was restarted; no sign-out or reboot was performed. The user then advanced the reopened wizard. `manual-install-20261123-202621.log` records `state: 12`, `begin: 0`, `verify: 0`, `commit: 0`, and `Need to restart Windows? No`. Read-back verified installed DLL and helper hashes match the QA package, the original CLSID still points to the fixed TSF DLL location, and the recovery directory is gone. This proves upgrade of the real installation once the DLL is released, not upgrade while it remains loaded. No additional real typing result was recorded on the daily installation.

**Not release acceptance.** The independent review reached its timeout and did not return a verdict. No public signing credential or published dictionary channel was used. Alternate credentials and cross-scope migration are not supported.
