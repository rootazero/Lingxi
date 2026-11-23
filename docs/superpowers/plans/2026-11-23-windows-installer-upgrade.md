# Windows Installer Same-Scope Upgrade Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Running the Windows installer can update a verified existing Lingxi installation in the same scope without requiring an uninstall.

**Architecture:** Adapt the generated Inno recipe in `configure-windows-installer.ps1`. A read-only preflight classifies the old installation; an upgrade-specific file transaction protects the existing package, while the existing TSF code runs registration only when actually adding TSF for the first time. Verify on the host with separately identified test installers and actual input.

**Tech Stack:** NSH 0.6 Windows generator, Inno Setup 6 Pascal Script, Windows PowerShell 5.1, Authenticode, existing Windows x64 TSF helper.

**Spec:** [`docs/superpowers/specs/2026-11-23-windows-installer-upgrade-design.md`](../specs/2026-11-23-windows-installer-upgrade-design.md)

## Global Constraints

- No old uninstaller call during upgrade; retain `dev.nsh.lingxi.desktop`, CLSID `{E5E8DD65-01DD-4282-8054-986A076CDDA8}`, profile `{94168A91-3530-456B-B04C-5A3E0267AA8F}` and existing scope.
- Machine TSF remains Windows 11 x64 at `%ProgramFiles%\lingxi`, and its existing installation owner must be the verified initiating interactive account. Current-user scope changes no machine registration. Cross-scope migration is not an upgrade.
- No writes to existing product files before scope, ownership, incoming signature and safety checks; do not bundle, snapshot, move or reset user configuration, credentials, learning or dictionaries.
- No forced closes, implicit reboot replacement, profile duplication or changes to the default keyboard. Never claim rollback without comparing the restored files and registration.
- Validate with isolated local test identities and dedicated apps. Do not uninstall or replace the user's live Lingxi without explicit authorization.

## Review Focus

- Both scopes exist or the caller selected the opposite scope: block before inspecting or writing payload in that scope (Task 1).
- Old and new packages share a version but use different test signing certificates: signed new package may upgrade an otherwise positively identified old installation (Task 3).
- Matching COM path with a missing profile, changed owner or reparse point: block without adopting the registration (Task 1).
- A host acquires the DLL between preflight and replacement: old package and unload behavior must remain functional (Tasks 2–3).
- Setup exits during a multi-file update or new TSF registration fails over legacy desktop: restore previous package or leave a verified held backup and explicitly block further writes (Tasks 2–3).

---

### Task 1: Classify upgrade eligibility and wire preflight

**Files:** Modify `nsh/desktop/scripts/configure-windows-installer.ps1`, `nsh/desktop/scripts/windows-tsf-installer.iss.inc`, `nsh/desktop/scripts/windows-tsf-account.ps1`, `nsh/desktop/scripts/tests/windows-tsf-recipe.test.ps1`; create `nsh/desktop/scripts/windows-upgrade.iss.inc`.

**Interfaces:** `LingxiClassifyInstall(var Mode: TLingxiInstallMode): String` returns an empty string only for `limFresh`, `limUpgradeDesktop` or `limUpgradeTsf`. `LingxiCheckUpgradeOwner(): Boolean` reuses the account script with read-only `check-upgrade-owner`. The generic `.iss.inc` is included for both payload variants and owns `PrepareToInstall`; `LingxiPrepareTsf(Mode: TLingxiInstallMode): String` in the TSF include owns the existing platform and new-payload trust checks. Add a TSF-presence preprocessor guard so no-TSF recipes compile. This task must not release an unprotected upgrade: while Task 2 is absent, recognized upgrades still stop before writes.

- [ ] Extend `nsh/desktop/scripts/tests/windows-tsf-recipe.test.ps1` to generate both variants from clean recipes, assert one `PrepareToInstall` per recipe, correct AppId/scope injection, distinct TSF-only paths, and preflight preceding file copy. Add runnable positive/negative classifier cases in an Inno test recipe with isolated IDs: per-user and machine own records, both opposite scopes, never-installed target, partial COM/TIP, mismatched profile path/SID, and reparse target. Run against current recipe; expected failure: no generic classifier or specific upgrade modes.
- [ ] Resolve the initiating user's record as that user (do not mistake the elevated administrator's HKCU for the initiator). Check Inno uninstall record for exact AppId and scope in the recipe's 64-bit view, the actual installed directory and uninstaller, and credible product files. Parse/validate canonical paths; never execute the uninstall command from registry. Reuse owner logic in account script without modifying language settings. For a complete and owned machine TSF require exact class path and expected `0x0804` profile identity. Use exact identity in disposable test recipes as well, with only app/profile IDs and fixture paths changed, not the classifier logic.
- [ ] Run `pwsh -NoProfile -File nsh/desktop/scripts/tests/windows-tsf-recipe.test.ps1` and `pwsh -NoProfile -File nsh/desktop/scripts/tests/build-windows.test.ps1`, and compile both test variants with ISCC. Expect all cases above to report the pinned mode or rejection and no changes to registry/file fixture state. Commit classifier and tests.

### Task 2: Protect old files and integrate the upgrade lifecycle

**Files:** Modify `nsh/desktop/scripts/windows-upgrade.iss.inc`, `nsh/desktop/scripts/windows-tsf-installer.iss.inc`, `nsh/desktop/scripts/configure-windows-installer.ps1`, `nsh/desktop/scripts/tests/windows-tsf-recipe.test.ps1`; create `nsh/desktop/scripts/windows-upgrade-files.ps1`.

**Interfaces:** `LingxiPrepareUpgrade(Mode: TLingxiInstallMode): String` uses the temporary `windows-upgrade-files.ps1` with `-Operation begin -InstallRoot <directory>`; empty means a verified backup is ready. `LingxiFinishUpgrade(Committed: Boolean)` calls `-Operation commit` or `restore` only for the active transaction. A subsequent run encountering a recovery marker without a current transaction blocks before writes. Reuse Inno events in one place and call the TSF hook only when adding TSF. Use specific verifier exit codes to distinguish occupied file, ownership/backup failure, and incomplete recovery; show actionable messages, with paths and details in the installer log.

- [ ] Add failing rollback fixture tests with distinct old/new data for executable, companion tree, DLL, and `unins*.exe`/`unins*.dat`; fail after at least one replacement. Assert original hashes and directory inventory and no newly introduced files after restore; on failed restoration assert verified recovery copy remains and next run blocks. Add an exclusive-denial case and an untrusted incoming TSF case proving no snapshots are committed or files changed. Include an unrelated sentinel outside the install tree; it must never be copied or touched.
- [ ] Add read-only lock and recovery preflight. Probe existing app, helper, and DLL files for write access with native exclusive sharing semantics; verify with a host that maps the DLL, not solely with a file opened as data. Use Restart Manager only for detection if necessary, not shutdown; keep `CloseApplications=no` and disallow deferred or skipped replacements on existing product files. Preserve the same scope behavior for desktop-only and TSF recipes. Do not use system or user temp for the machine recovery copy; create a same-volume recovery directory under the protected install parent, validate containment and reparse checks, hash the snapshot (including uninstall files), and mark it before writes. Limit restore/removal to tracked install-tree paths; do not follow links. Reconcile only after Inno has finished its own rollback; do not rely on its default install log alone. Log and retain the backup if restore cannot be proved. Confirm with Inno 6.7.4 that commit is after successful finalization and that error/cancel happens before invoking the corresponding restore path. Test interruption separately from normal cancellation.
- [ ] Branch on validated mode: `limUpgradeTsf` stays on the same COM/profile and owner, with no calls to `remember`, `add`, or register/unregister; `limUpgradeDesktop` over a machine desktop-only installation may add TSF through the existing fresh path, and must restore the old desktop on failure. Leave fresh installs unchanged. Run the Task 1 recipe tests, rollback fixtures, ISCC compilation and the installed package's normal uninstall in a dedicated fixture. Commit only after old-file restoration and installer failure reporting are proven.

### Task 3: Run signed local upgrade and input acceptance

**Files:** Add `docs/superpowers/verification/2026-11-23-windows-installer-upgrade-local.md`; update the Windows installer instructions in `platform-only/windows/README.md` only for verified behavior.

**Interfaces:** Existing installer scripts, NSH Windows packaging, ISCC, signed `lingxi_windows_tsf.dll` and `lingxi-tsf-register.exe`, isolated test scope, native desktop and Windows TSF host.

- [ ] Build baseline from `414108ed` and new installer from the implementation tip; capture both source SHAs and installer/payload SHA-256. Use the same isolated Inno AppId, test install directory, TSF class/profile pair and helper/account scripts in both packages. Test certificates may differ. A real production checkout is not the fixture; use clean, separately scoped paths and restore exact temporary trust/registration. Keep independent preexisting config/learning/dictionary sentinels outside test program files. Run both same-scope upgrades, current-user/machine cross-scope rejection, fresh install, machine legacy desktop → TSF, loaded DLL rejection, lock arriving after preflight, bad signature, and mid-copy failure. A fixture must count checkout of the old package restored only when old app/files/uninstaller hashes and TSF registration are unchanged, not merely because the installer reported failure.
- [ ] In an owned real Windows host, prove baseline and upgraded TSF both produce `nihao` → `你好` exactly once; compare account language/profile entries and default before and after, verify installed files are the intended new payload, then use the upgraded uninstaller and confirm only the test registration disappears. Record pass/fail per scenario, fixture IDs, checksums, and any explicitly unverified paths. Verify `git diff --check`, both PowerShell packaging tests, `cargo test --locked --manifest-path platform-only/windows/tsf/Cargo.toml`, and `nsh check`. Commit evidence and documented user instructions only for what passed.
