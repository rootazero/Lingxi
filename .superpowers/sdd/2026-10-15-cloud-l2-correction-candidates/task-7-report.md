# Task 7 Report: Cloud L2 Transport (Privacy-Gated HTTP)

Date: 2026-10-16
Worktree: `/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`
Branch: `feat/cloud-l2`
Base: `68b6fdf` (Task 6 merged)

## Scope

Build the bounded-privacy HTTP transport for Track B Cloud L2, gated by a final
MainActor sync check. No real network/FM, no subagent, no install. Production
deny-by-default.

## Files Created

### Source (3)

- `apple/macos/Sources/CloudAI/CloudL2Privacy.swift`
  - `CloudL2Limit` constants (key/candidate/context/budget/JSON depth).
  - `CloudL2Redaction` proof-binding wrapper.
  - `CloudL2Privacy.redact/prepare/boundedUTF8` (wraps `CloudAIPrivacy.redact`).
  - `CloudL2CandidateTempRegistry` 0-based temp↔stable ID mapping, permutation check.
  - `CloudL2RequestBody` + `CloudL2BodyEncoder.encode` (JSONEncoder, snake_case, whitelist fields).
  - `CloudL2ResponseField` top-level + nested allowed-keys sets.
  - `CloudL2LexicalJSONCheck.check` recursive byte-walker (depth ≤8, UTF-8, duplicate-key
    incl. escape equivalence, illegal numbers, trailing content, size limits).
  - `CloudL2ResponseDecoderError` enum.

- `apple/macos/Sources/CloudAI/CloudL2Transport.swift`
  - `CloudL2SessionToken` (≤300s lifetime), `isValid(nowMs:)`.
  - `CloudL2CredentialProvider: Sendable` protocol.
  - `DenyCloudL2CredentialProvider` (production default deny).
  - `CloudL2ServiceEvidence` (origin/issuedAt/expiresAt/contentBinding/policy).
  - `CloudL2HTTPBody`, `CloudL2TransportError`, `CloudL2GateFailure`.
  - `@MainActor CloudL2SendGate` (register / resume / revoke / complete / wasRevoked).
  - `@MainActor CloudL2Transport.send` (preflight → credentials → post-snapshot recheck
    → register → makeRequest → gate.resume (same sync segment) → delegate.awaitResponse).
  - `CloudL2Delegate` @MainActor, 64 KiB hard cap at didReceive + didReceive data,
    redirect blocked at willPerformHTTPRedirection, late-callback dropped via
    `markCancelled` + `task.cancel()`.
  - `hardenedConfiguration`: ephemeral, no cookies/cache, no persistence, 30s timeout.

- `apple/macos/Sources/CloudAI/CloudL2ResponseDecoder.swift`
  - `decode(_:registry:schema:keyText:frozenRank:)` (lexical check → JSONDecoder
    → Envelope → RankField → corrections filter → RankWithCorrections).
  - `rank: nil` → use `frozenRank`; explicit `[]` → `rankExplictlyEmpty`.
  - Per-correction local evidence check (originalKeys/correctedKeys/text/confidence/
    edits range); structural error → reject whole; bad correction → drop only that
    correction, keep valid rank.

### Tests (2)

- `apple/macos/Tests/CloudAISafetyTests/CloudL2SafetyTests.swift` (XCTest, 24 cases)
  - `L2StubProtocol` URLProtocol full intercept with redirect / delay / oversize.
  - Covers: ephemeral session; production deny; evidence-less deny; host allowlist;
    redirect refusal; redaction-change binding; expired / >300s / origin-mismatch token;
    session/generation/config/consent/endpoint/secure/notActivated/targetUnconfigured
    stale → no send; late-callback revoke drops; body/header only carries operation +
    schema + redacted bounded inputs; Authorization only short-term token; candidates
    use 0-based temp indices; 64 KiB response cap; `CloudAIPrivacy.redact` reuse;
    temp registry requires complete permutation.

- `apple/macos/Tests/CloudAITests/CloudL2TransportTests.swift` (Swift Testing, 32 cases)
  - `CloudL2BodyEncoder` field-shape / snake_case.
  - `CloudL2LexicalJSONCheck` unit tests (unknown top-level, duplicate top-level,
    depth >8, illegal numbers incl. leading plus/zero/dot-not-digit, oversize string
    / array / total, trailing content, escape-equivalent duplicate key,
    unknown field inside corrections array element (eavesdrop)).
  - `CloudL2ResponseDecoder` rank nil → frozen; explicit empty → rankExplictlyEmpty;
    missing index → incomplete; out-of-range; duplicate index; correction kept
    on valid local evidence with `edits.from=2` (within `ni-hao` UTF-16 length 6)
    and asserts retention + rank intact; correction dropped on over-10000 confidence
    / out-of-range edit / non-matching original_key; structural error rejects whole.
  - `CloudL2CandidateTempRegistry` init throws on empty / duplicates; count; full
    permutation accept/reject.

### Build glue

- `apple/macos/Package.swift`: `CloudAI` now depends on `AIHostBridge` (one-way
  dependency for `AIRequestStamp`, `L2ModelIdentity`, `CloudL2WireLimit`,
  `KeyboardCorrectionProposal`, `RankWithCorrections`).

## Test Results (actual run, archive build, no real network)

Follow-up run after the three reviewer blockers were fixed:

```
CloudAISafetyTests (XCTest)        : 16 tests, 0 failures
CloudL2SafetyTests (XCTest)       : 24 tests, 0 failures
CloudAITests (Swift Testing)      : 42 tests, 0 failures
  └─ CloudL2TransportTests suite  : 32 tests, 0 failures (4 suites)
All other test suites             : unchanged, 0 failures
Total XCTest test cases passed    : 505
Total Swift Testing tests passed  : 42
```

Total new tests for Task 7: 24 (CloudL2SafetyTests) + 32 (CloudL2TransportTests
transport/decoder/lexical/registry/encoder) = 56. The remaining 10 Swift Testing
tests in CloudAITests belong to prior suites (not part of Task 7).

URLProtocol full-intercept confirms no real network: all requests are served by
`L2StubProtocol` registered via `URLProtocol.registerClass` in test setUp; the
transport's own `URLSession` is created with `protocolClasses: [L2StubProtocol.self]`
via the test's `configuration:` parameter.

## Production Default Deny

- `DenyCloudL2CredentialProvider` throws `productionDenied` — production token
  exchange is out of scope for this task; integration is a future deliverable.
- `CloudL2SendGate` constructed with `allowProductionEvidence: false` by callers
  that have not been wired to a real service evidence chain; the gate's final
  recheck returns `.evidenceMissing` if not allowed.
- Deny is not bypassable by `privacyApproved` Bool, non-empty registry, or
  long-term Keychain API key (which is a different credential, not a B session
  token).

## Reviewer-Requested Hardening (follow-up commit)

Three reviewer blockers were fixed in a follow-up commit on top of `13c3258`:

1. **Lexical checker: `corrections[]` elements use correction whitelist**
   - `parseValue` now passes `allowedKeys` to `parseArray`; `parseArray` propagates
     it to every element via `parseValue(depth:allowedKeys:elementAllowedKeys)`.
   - Before fix: `corrections: [{eavesdrop: "x", ...}]` passed the lexical check
     because `parseArray` passed `nil` to elements.
   - After fix: `corrections: [{eavesdrop: "x", ...}]` throws
     `CloudL2ResponseDecoderError.unknownField("eavesdrop")` *before* `JSONDecoder`.
   - Test: `rejects unknown field inside corrections array element` (new, asserts
     `unknownField("eavesdrop")`).

2. **Rank error types are distinct**
   - Added `CloudL2CandidateTempRegistry.checkPermutation(_:) ->
     PermutationCheck` returning `.complete / .duplicate(t) / .outOfRange(t) /
     .incomplete`.
   - `CloudL2ResponseDecoder.decode` now maps the check result to the three
     distinct error cases: `duplicateRankIndex(t)`, `rankIndexOutOfRange(t)`,
     `incompleteRank` (缺项保留为 incomplete per brief).
   - Tests `rank duplicate index is rejected` and `rank out of range rejected`
     now hit the specific error variant.
   - Regression: `rank nil uses frozen order` now correctly sets `rank = frozenRank`
     when the server omits the `rank` field (was incorrectly `nil` after the first
     cut of the switch).

3. **Correction local-evidence fixture uses valid edit range**
   - `correction passing local evidence is kept` had `edits: [{at:2, from:105, to:32}]`.
     `from=105 > originalKeys.utf16.count(6)` triggered `edits.from` drop. Changed
     to `from:2` (valid UTF-16 offset within `ni-hao`); test now actually asserts
     correction retention (`r.corrections.count == 1`) AND rank intact
     (`r.rank == [101, 202, 303]`), so the test fails if a regression drops the
     correction or pollutes the rank.

## Privacy Guarantees Verified

- Body: only `operation` / `schema` / `key` / `candidates` / `context` /
  `model_identity` (3 revision strings ≤128 bytes). Candidates carry
  `{index, text}` only — no stable IDs, no lifecycle tokens.
- Body redaction proof binding: `CloudL2Privacy.prepare` returns
  `CloudL2Redaction(original, redacted)`; `wasChanged == true` →
  `redactedChanged` thrown before any network.
- Authorization header: `Bearer <short-term token>` only. No query string.
  Token lifetime ≤ 300s enforced at credential provider AND rechecked at gate.
- Log / error paths: no token, no identity, no original context.
- Session: ephemeral, no cookies/cache/persistence, no redirect (302 → `redirectRejected`,
  no follow, no retry).
- Response: 64 KiB hard cap at `didReceive response` (`expectedContentLength`)
  and at `didReceive data` (accumulative). Exceed → cancel, `responseOversized`.
- Final MainActor sync gate re-checks (no await window between gate and
  `task.resume()`): secure input, target configured, activated, session identity,
  generation, config revision, consent revision, endpoint revision, token
  lifetime + validity + origin, service evidence.
- Late callback (after `revoke(stamp:)`) → `markCancelled` + `task.cancel()` →
  `requestRevoked`; stale response is not published and not learned.

## Known Unverified (honest gap list)

- **Real token exchange**: production `CloudL2CredentialProvider` is not wired;
  `DenyCloudL2CredentialProvider` rejects by design. Formal session token
  issuance is a separate deliverable.
- **Server-side evidence**: `CloudL2ServiceEvidence` is a typed placeholder; the
  crypto binding (`contentBinding`) is not implemented because there is no
  service to bind against. Production evidence is not bypassable today
  (`allowProductionEvidence: false`).
- **Real network / real model**: no live request, no real endpoint, no real
  response. All transport/decoder paths are validated via `URLProtocol` stub
  + `L2StubProtocol`. Real network behaviour (e.g. proxy interference, TLS
  pinning) is untested.
- **No e2e against Rust FFI**: Track B coordinator integration (Task 8) is
  out of scope; this task only ships the transport + decoder + gate, and the
  test infrastructure needed to validate them.
- **didReceive response 3xx path**: the L2StubProtocol delivers a 302 directly;
  `willPerformHTTPRedirection` is not always called by URLSession when the
  URLProtocol has already called `urlProtocolDidFinishLoading`. The delegate
  also rejects 3xx at `didReceive response` as a belt-and-suspenders guard.
  This is correct behaviour for production but slightly over-strict for 3xx
  that are not redirects (none expected in B schema).

## Not Done (explicit negative)

- No changes to `core/`, Rust, docs, plan, Task 8 dispatcher/route/Coordinator.
- No merge, no push. No install of dependencies.
- No modification of Track C / permission path semantics.
- No new JSON library introduced (lexical check + `Foundation.JSONDecoder` only).
- No reuse of `CloudRewriteTransport` (C reads long-term Keychain API key;
  B needs short-term session token, different credential chain).
- No reuse of LE `AIWireWriter` for B JSON (B uses Foundation JSONEncoder over
  UTF-8, independent schema).
