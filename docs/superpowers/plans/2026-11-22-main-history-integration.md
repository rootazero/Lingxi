# Main History Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans for native execution, or superpowers:subagent-driven-development if the user chooses delegation. Track each step before proceeding.

**Goal:** Merge remote main into local main without losing either history, adopt independent dictionary distribution while preserving Windows AI/voice safeguards, verify, then push normally and leave one clean main worktree.

**Architecture:** Treat the remote dictionary-distribution contract as authoritative for packaging, installed resources and update UI. Integrate it with the local resource-selection, AI/output and voice lifecycle owners rather than replacing whole files. Keep both histories through a normal merge commit.

**Tech Stack:** Git, Rust/Cargo, NSH 0.6.0, TypeScript/TSX, PowerShell, Python distribution tests.

**Spec:** `docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md` and `docs/architecture/platform-boundary.md` from `origin/main` at `624eea3ab2cae068ce4df4b4357127112d8de443`; existing Windows AI/output/voice contracts in local main at `3cb19ca003118f6d833ec0d0d2e9b00f211e3f2f`. The user selected independent distribution while retaining local functionality.

## Global Constraints

- Work only in this repository and its worktrees; do not force push, rewrite history, use reset --hard, or expose credentials.
- App packages must not contain base/extension/auxiliary/seed dictionaries or lexical sidecars. Production packaging requires an explicitly supplied HTTPS `LINGXI_DICTIONARY_CHANNEL_URL`; do not invent a production channel or publish dictionary releases.
- Dictionary installation is rooted beside `config.json`; installed resources and imported user choices survive upgrades. Keyboard processing never downloads resources.
- L1 stays synchronous and works offline with installed resources. No performance or physical-device acceptance claim without measurements.
- Preserve AI cloud-save admission, output provenance/undo, native voice ticket identity and invalidation, and NSH input-capture identity.
- Merge conflicts must be read in full and resolved individually. Pause on further ambiguous semantics, sensitive changes, or an unexpected dirty worktree.
- Do not add runtime dependencies or edit generated declarations.

## Review Focus

1. An update while composing or with a pending commit must wait; it must not lose composition or duplicate a commit.
2. A dictionary swap must not erase trusted output, configuration choices, or AI state incorrectly; stale AI/voice completions must be rejected.
3. No installed dictionary on first launch must produce a retryable initialization state, not a bundled fallback or an empty ready engine.
4. Local English/emoji/auxiliary selection and provenance validation must remain effective with installed release paths.
5. Closing/reopening Settings and input windows must preserve capture/lifetime checks while exposing dictionary updates, AI and voice controls together.

## Task 1: Prepare a complete, reviewable merge

**Files:** Git object database and local review artifacts under `.git/cleanup-review/`; no product edits.

- [ ] Recheck status, branch/worktree list and remote tip before integration.
- [ ] Finish fetching the remaining remote-tip image blobs using authenticated downloads held only in memory; verify Git object SHA-1 before storing. No token in argv, logs or files.
- [ ] Read complete local/remote diffs for all ten conflicting paths and review automatically merged shared FFI/configuration/build paths. The existing dry-run reports 25 conflict blocks.
- [ ] Begin a normal no-commit merge of `origin/main`; inspect status immediately. Preserve both parents.

## Task 2: Integrate dictionary adoption with native lifecycle

**Files:** `platform-only/windows/src/{host.rs,ffi_host.rs,desktop.rs,lib.rs}`, related resource modules and tests already present on either side; `core/crates/ffi/src/lib.rs` and FFI tests for auto-merge review only.

**Interfaces:** Remote `WindowsHost::dictionary_is_idle(&self) -> bool`, `WindowsHost::replacement_for_dictionary(&mut self, release: &crate::distribution::InstalledRelease) -> Result<Self, HostError>`, `DictionaryUpdateSession::status(&mut self, host: &mut NativeHost) -> String`, and `validate_dictionary_release(installed: &InstalledRelease) -> Result<(), String>` must coexist with the local resource adoption/AI/voice APIs.

- [ ] Read applicable project testing instructions and TDD guidance before changing tests.
- [ ] Run existing dictionary-adoption/host lifecycle tests as baseline, recording counts and failures rather than assuming previous results apply.
- [ ] Add focused regressions using real host paths for idle adoption preserving output/configuration and invalidating obsolete AI/voice identity; first demonstrate the regression or conflict-induced failure.
- [ ] Resolve native conflicts using installed release paths and existing local lifecycle ownership. Preserve the strongest compatible resource validation and user selection behavior; do not silently replace the entire host or disable a feature to compile.
- [ ] Run focused host/resource/distribution/AI/voice tests and the Windows all-targets suite from the package directory. Fix failures before advancing.

## Task 3: Integrate NSH controls and resource-free packaging

**Files:** `nsh/desktop/{Preferences.tsx,Workbench.tsx,nsh.json,workbenchController.ts,workbenchController.test.ts,src/lib.rs,scripts/stage-resources.ps1,scripts/build-windows.ps1}` plus existing dictionary-update/AI/voice bridge files only if integration requires it.

- [ ] Retain NSH 0.6.0 capabilities and local AI/voice controllers while adding the remote dictionary-update view and native methods.
- [ ] Preserve existing input/window identity and once-consumed output behavior; add targeted regressions if merged behavior is not already covered.
- [ ] Adopt the no-dictionary staging/build gate, retaining compatible local toolchain/archive checks. Remove staging of lexical sidecars, not provenance validation of installed resources.
- [ ] Run explicit-current-app NSH check and tests using the installed official tool, and relevant dictionary packaging/distribution tests. Record actual commands and results.
- [ ] Verify resource-free packaging as far as possible without a production channel. If a full production package is blocked by missing channel configuration, report that limit rather than inventing a URL.

## Task 4: Review, commit, push and final audit

- [ ] Inspect the full resolved merge diff, auto-merged shared ABI/configuration paths and new regression results. Check for conflict markers, secret material and accidental artifacts.
- [ ] Run `git diff --check`; commit the validated merge with a conventional message and both original tips as ancestors. Check status after committing.
- [ ] Fetch/prune again. If remote advanced, review and integrate the new commits without rewriting history; never push past unreviewed divergence.
- [ ] Push main normally, then fetch/prune again and verify local/remote hashes and ahead/behind counts agree.
- [ ] Run final `git status --short`, `git diff --check`, `git worktree list`, `git branch -vv`, `git fetch --prune`, and `git log --oneline --graph --decorate --all`. Summarize the graph without dumping it.
- [ ] Report merge resolution, test counts, remaining platform/device/production-channel validation limits, and exactly what was not done.

## Current Evidence and Boundaries

Old worktrees and the already-merged `nsh-settings-parity` branch have been removed under user authorization. Only the main worktree remains. A dry-run merge produced conflicts in ten files but no actual merge has started. The remote-tip tree still has missing image blobs after unusually slow transfers; source text needed for preliminary review has been fetched with object identity verification. Historical objects may remain promisor-only, which must be disclosed if not fully backfilled. No Apple toolchain, microphone or physical keyboard acceptance is part of this Git integration.
