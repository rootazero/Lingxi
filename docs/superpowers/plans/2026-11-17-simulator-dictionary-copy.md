# Simulator Manual Dictionary Provisioning Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore L1 on the current iPad and make manual dictionary provisioning repeatable for a newly installed simulator.

**Architecture:** Copy an already installed, prevalidated independent dictionary release into the destination App Group. Verify every manifest resource size/SHA-256 before publishing the copied active record. This development tool requires an explicit source installation; it does not create a distribution channel or place dictionaries in the App bundle.

**Tech Stack:** Python 3 standard library, xcrun simctl, existing DictionaryInstallation on-disk layout.

**Spec:** `docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md`, `docs/architecture/platform-boundary.md`; user clarified on 2026-11-17 that the private repository cannot currently supply first-install downloads, so local manual copying is required.

## Global Constraints

- Preserve independent dictionaries and the App Group boundary; keyboard input never downloads.
- Only simulator provisioning changes. Production initialization/download configuration remains a separate deployment prerequisite.
- Copy only one active release and its resources, never configuration, credentials, learning state, or update retry policy.
- Explicit destination and source; refuse a different active destination release instead of silently replacing it.

## Review Focus

- Missing/corrupted source files must fail before changing the destination active record.
- Resource categories must match DictionaryInstallation (base/extensions/auxiliary/release metadata).
- Repeating the command must preserve a working installation and unrelated destination state.
- A fresh simulator must obtain a complete active record, not just loose `.lx` files.
- Live validation must show an engine-enabled keyboard and actual pinyin candidates.

## Task 1: Add a manual simulator provisioning command and regression tests

**Files:** `apple/ios/Scripts/copy-simulator-dictionaries.py`, `apple/ios/Tests/Tooling/test_ios_simulator_dictionary.py`, `docs/development/ios-simulator-dictionaries.md`.

- [x] Write behavioral tests using temporary installed-release fixtures, including copy, corruption, category paths, repeated execution, and preservation of unrelated state.
- [x] Run tests and confirm failure because the copy command is missing.
- [x] Implement copy and explicit simctl App Group lookup; validate copied resources before writing active.json.
- [x] Run the complete iOS tooling test suite and diff checks.
- [x] Document installation, manual copy, troubleshooting, and the need to reopen the keyboard.

## Task 2: Repair the iPad and validate a fresh simulator

- [x] Save a dictionary-only source snapshot outside simulator lifecycle in ignored local build storage.
- [x] Run the command against the current iPad; verify hashes and real keyboard candidates.
- [x] Install the existing signed App on a new simulator and repeat the copy; verify activation and actual candidates.
- [x] Record evidence and limitations, commit the tooling/documentation, and fast-forward into main without pushing.

Verification receipt: `b5f1608a` fast-forward merged into local `main`; merged-main iOS Tooling suite passed all 83 tests. GUI evidence and limitations: `docs/eval/2026-11-17-simulator-dictionary-copy.md`.

## Scope decisions

The draft local-download-server test was abandoned before implementation after the user clarified manual copying. No local server, channel build flag, product engine change, network access, or bundled dictionary fallback is included. The tool restores a known-good installation; it does not import arbitrary raw resources or replace the platform's native preflight validation pipeline.
