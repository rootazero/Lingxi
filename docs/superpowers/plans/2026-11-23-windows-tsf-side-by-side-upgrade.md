# Windows TSF Side-by-Side Upgrade Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans for inline implementation, or superpowers:subagent-driven-development if the user chooses delegation. Steps use checkbox syntax for tracking.

**Goal:** The all-users installer updates Lingxi while unrelated applications hold the old TSF DLL, and cleans only retired copies after release.

**Architecture:** Keep the same profile/CLSID and use a new protected DLL path per install. Journal both registration pointers alongside the existing file transaction; only publish retired DLLs to a constrained machine cleanup task after commit.

**Tech Stack:** NSH packaging, Inno Setup 6 Pascal Script, Windows PowerShell 5.1, Task Scheduler, existing Windows TSF helper.

**Spec:** [Windows 输入法 DLL 并存升级与自动清理](../specs/2026-11-23-windows-tsf-side-by-side-upgrade-design.md).

## Global Constraints

- Base on `windows-installer-upgrade` (`a729af0e`); no changes to input logic, default input method, profile identity, same-scope restrictions, or the actual installation during test development. No merge/push implied.
- Installers can leave previously loaded copies running; never close Explorer, sign out, or reboot as an update action. Do not allow other occupied files to skip replacement.
- Final package must use a fresh stock Cargo target and confirm the actual stock COM class through `DllGetClassObject`. Test payloads retain isolated CLSIDs/AppIds and exact temporary signer trust under existing authorization or a separate approval when required.

## Review Focus

- Stock 1.0.0 fixed DLL and existing `IconFile` alias: migrate with the DLL mapped and check both pointers (Task 1).
- Same version, repair, unknown registration, and failure after each pointer changes: unique path and recover without adopting unknown state (Task 1).
- Old session retains an image sharing delete: do not infer unmapping from a successful rename, or delete by age or path shape alone (Task 2).
- Interrupted commit or hostile/reparse/task root: no cleanup or silent ownership takeover; preserve a safe recovery path (Tasks 1–2).
- Old in-place Inno uninstaller tracks fixed-path DLL; after upgrading, uninstall while retired DLL is mapped without queuing a stale product-path delete (Tasks 2–3).

### Task 1: Stage the new DLL and change only the proved bindings

**Files:** `nsh/desktop/scripts/configure-windows-installer.ps1`, `nsh/desktop/scripts/windows-install-state.ps1`, `nsh/desktop/scripts/windows-upgrade-files.ps1`, `nsh/desktop/scripts/windows-upgrade.iss.inc`, `nsh/desktop/scripts/windows-tsf-installer.iss.inc`, `nsh/desktop/scripts/windows-tsf-account.ps1`, `platform-only/windows/tsf/installer/register.cpp`, and their existing `nsh/desktop/scripts/tests/` fixtures.

**Interfaces:** `-TsfGeneration <32 lower hex>` selects one fresh DLL path for the upgraded recipe and file transaction; maintain static signed-payload preflight from the temporary extracted files. Inno resolves the generation once, before preflight, and passes it to every phase. `begin` records source COM and icon values, `verify` checks payload at the generated destination, `activate-tsf` compares/writes/reads both pointers, `restore` restores registry first and never removes a currently referenced DLL, and `commit` declares the new package installed. Fresh registration passes the stable icon path to the registration helper, independently of the server DLL path. `owns-registration` is a read-only check reusable by uninstall and returns success only for an owned legacy or versioned binding.

- [ ] Add RED tests for mapped fixed legacy DLL, wrong-generation or external bindings, same package replay, both pointer fault positions, and a process exit leaving the journal. `windows-tsf-recipe.test.ps1` must show no runtime `{app}\tsf\lingxi_windows_tsf.dll` replacement entry.
- [ ] Implement strict shared path/ownership validation, verified dynamic destination, and binding journal. No old DLL byte-copy, exclusive write-open or destination overwrite. Compare-verify all pointer changes in the 64-bit registry and preserve existing SID/profile/category. Do not make the backed-up uninstall key a surrogate for proof of TSF ownership. Gate automatic retirement when Task 2 is not available or setup has not committed.
- [ ] Run `build-windows.test.ps1`, `windows-tsf-recipe.test.ps1`, `windows-install-state.test.ps1`, and `windows-upgrade-files.test.ps1` under `pwsh -NoProfile -File`; compile desktop and TSF `ISCC` recipes and run the exact pointer fault tests. Commit task only after old state recovers or a retained journal demonstrably blocks writes.

### Task 2: Clear retired DLLs safely on startup/login and uninstall

**Files:** New `nsh/desktop/scripts/windows-tsf-retirement.ps1` and `nsh/desktop/scripts/tests/windows-tsf-retirement.test.ps1`; modify the upgrade/configurator/TSF includes from Task 1.

**Interfaces:** `windows-tsf-retirement.ps1 -Operation install-task|retire|clean|uninstall` uses a fixed protected per-product machine maintenance directory, 64-bit COM/profile binding and persisted exact path records. `retire` accepts only a durably committed predecessor; `clean` processes no pending/unverified transaction. `uninstall` removes the task if no work remains, otherwise marks known unloaded-or-deferred DLL paths for the same cleaner. Keep the task helper outside the Inno-owned application file tree if it must outlive uninstall. Synchronize setup/uninstall/cleanup before reading or writing product state; re-check pointers while locked.

- [ ] Add RED tests with a mapped disposable valid DLL, known retired path, current path, unexpected registry, directory junction, unrelated sentinel and parallel lifecycle. Include failed task creation and an old uninstall log that still names the original DLL.
- [ ] Register a task with boot and logon triggers, noninteractive and no user-writable input. Require proven SYSTEM/Administrators-only write access to script, arguments and records; reject reparse, wrong task action or uncertain ownership. Never run automatic cleanup on unverified data or remove unknown paths. Probe the actual DLL for exclusive read/write/delete access, and apply deletion through that same handle so a new load cannot race the check; sharing, mapping, or permission errors retain the record. Test task install from the secure absolute script and ensure stop conditions log safe outcomes. Audit the resulting uninstall file list; only consider replacing Inno's inherited log if the native test proves all non-TSF product entries remain covered. Never edit an Inno binary uninstall log in place.
- [ ] Run retirement and earlier PowerShell suites. On an authorized isolated fixture trigger the actual task, prove occupied retention before release and safe removal after. Verify repeated task trigger, uninstall both with/without old host and exact cleanup of the task. Commit.

### Task 3: Verify real installer and document what users see

**Files:** New `docs/superpowers/verification/2026-11-23-windows-tsf-side-by-side-upgrade-local.md`; update `platform-only/windows/README.md` and add cross-links from the original upgrade design as needed.

- [ ] Build signed baseline and signed upgrade packages with the same isolated AppId, TSF CLSID/profile, and release payload. Keep a real host mapped to the original DLL throughout migration. Prove source host PID and module path stayed unchanged; use a new real host to prove new module path and `nihao` → `你好` once. Verify default/list unchanged, stable icon, repeated version install, fault recovery, and normal uninstall. Record Explorer coverage separately from a synthetic or alternate host. Read-only recheck daily installation unchanged.
- [ ] Run all installer suites, `cargo test --locked --manifest-path platform-only/windows/tsf/Cargo.toml`, `nsh check`, and `git diff --check`; verify exact SHA-256 of QA package and active DLL. Record startup/logon test evidence without logging out or rebooting the active machine unless separately authorized. Document visible user steps, the non-immediate switch for existing hosts, the retention behavior, limitations, and recovery instructions. Do not market partial results as release acceptance.
