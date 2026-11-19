# Windows AI services completion

Approved scope: `docs/superpowers/specs/2026-11-14-nsh-extended-capabilities-design.md` §§D,7.3–7.5; prior foundation `docs/superpowers/plans/2026-11-16-nsh-ai-owned-output.md`.

Base: b793634cacc4174f5aae9f203d91bc0517935509. Worktree D:/Workspace/Lingxi/.worktrees/nsh-settings-parity, branch nsh-settings-parity. User authorizes completing all remaining Windows capabilities and final keyboard acceptance, including necessary Core/C identity changes already reviewed. No push, merge, reset, worktree/branch deletion, real credentials, user configuration access, global environment changes, macOS changes, SDK fork, or new dependency. Native keyboard LAST after AI and speech. Existing D1–D6c are complete and must not be repeated.

Architecture: reuse the existing WindowsHost/FFI serial owner, reviewed async WinHTTP request owner/callback registry, native OutputDocument/proof, existing shared L2/L3 codecs/validators. Network workers receive copied bounded values; no FFI handle crosses threads; input sends cancellation intent without waiting. Config close/cancel/persist/sendable ordering remains authoritative. Preserve DesktopSnapshot/SettingsResult, raw pinyin, page-local candidates/absolute indices, consumeCommit once, learning ownership and five categories. Core protocol changes only if required by a demonstrated blocker, not convenience.

Approach and cost: extend current transport/provider rather than add a second scheduler or network stack. Secure endpoint/auth state increases admission and transport test coverage. UI async return must merge through the same owner and reject stale completions. Service absence is an explicit state, never model-quality evidence.

## Task 1: Cloud L2 through secure native services

Read task-1-brief.md produced in this plan workspace; it is the complete task contract. Extend reviewed WinHTTP with HTTPS origin/auth and IPv6 literal local support; reuse production request owner/callback lifetime. Add real native cloud L2 start/completion through persisted origin+scope consent, privacy/redaction, current identities/deadlines, shared schema4/kind28, untrusted one-shot token selection. Preserve local entrypoints and do not auto-fallback. No UI/L3/speech in this unit. Real transport boundary and fail-closed tests; genuine scoped RED/GREEN, one final Windows all-targets with numeric exit and source hashes; fresh independent review.

## Task 2a: Native CloudAuto L3 asynchronous transaction

Use `task-2a-brief.md`: reuse D6a/b/c proof, consent, CloudAuto request and Task1 secure Cloud transport to start a bounded async typo-only request; wait off-owner; return completion to the same WindowsHost owner; revalidate owner/config/grant/proof/readback/deadline/cancellation and shared `validate_against`; atomically apply once with undo/suppression. Default-off. Prove with real host/loopback tests. This adds native production APIs, not an NSH trigger; Task3 must wire a real sentence-boundary trigger and same-owner completion.

## Task 2b: Explicit rewrite intent, preview, and confirmation

Implement explicit rewrite as a distinct request kind and native preview/confirm transaction. Never use `TypoOnly` or `CloudAuto` for free-form rewrite and never let rewrite output mint L3 trust. Preserve exact source/readback and current identity; show the proposed complete replacement for user confirmation; only explicit confirmation may atomically replace, with undo and stale/invalidated preview rejection. Use safe provider envelope, bounded response and same serial owner. Add real host tests for cancel/no-op, confirmation, stale preview, invalidation, and no automatic/learning side effects. Write a scoped brief from Task2a/Task1 interfaces before implementation. No new Core/C ABI, dependency, NSH/UI, or credentials unless an approved contract demonstrably requires it; if so, stop and ask the supervisor with evidence rather than widening silently.

## Task 3: Finish NSH AI settings and async UI

Expose actual settings/results/services through existing native generated bridge and five pages. Implement supported async scheduling/wake/result notification without polling, artificial delay, blocking L1, UI proof authority or second JS output store. Actual L2 overlay/tokens and local risk promotion, automatic L3 status/undo and explicit rewrite preview/confirm must use native validated results. Redacted preferences, key Keep/Replace/Clear, separate origin/field consent, availability/error state and save errors. Increment native contract; generate declarations with CLI. Production component and real host tests, current explicit-app NSH check/test, native bridge checks, fresh review.

## Task 4: Current AI package and real service validation

Build existing release script with official resources; bind source/exe/UI/ZIP/resources. Child-only APPDATA. Validate actual local model and cloud only with user-provided test configuration, never discover credentials. Loopback response fixture proves protocol only. Exact privacy/refusal/cancel/timeout/identity/once/proof/undo evidence; canonical required checks and current host P50/P95/P99/max. Preserve historical pixel miss. Whole AI review, honest unresolved external conditions.

Then implement E offline SAPI speech under its own plan and perform F current release native keyboard/focus/accessibility, mode/platform environment and dictionary learning regression; close original todos only after their full evidence is proven.
