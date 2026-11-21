# D6c managed agent output

Implemented the bounded WindowsHost permit conversion required by task-6c.

- Added `WindowsHost::prepare_l3_provider_request(&L3AutomaticAdmissionPermit)`.
- Permit conversion revalidates expiry, admission identity, current proof ownership/equality, same-owner readback, eligible native proof source, shared digest/scalar rules, and `L3ProviderRequest::validate()`.
- The resulting request contains only the existing shared schema, `TypoOnly`, exact readback text, shared digest, scalar count, and `CloudAuto` scope.
- Added `L3ProviderRequestError` and re-exported it from the Windows crate.
- Stored the admission deadline in the permit so conversion can reject expired state.
- Added real-host tests for valid exact carrier construction, shared validation, secret/endpoint exclusion, side-effect freedom, stale/changed/missing/cross-owner rejection, unknown/local scope rejection, and expired admission.
- D6a correction and D6b admission behavior remain intact.

Validation:

- Focused `automatic_l3` tests: 6 passed.
- One initial focused rejection test timed out after 360 seconds due a real fixture mutex lifecycle deadlock; explicit fixture drops fixed the test, and the rerun passed in 34.13 seconds.
- Exactly one final `cargo test --all-targets` from `platform-only/windows`: exit 0, 14 result lines, 233 passed, 0 failed, 0 ignored, 0 measured, 0 filtered.
- Durable evidence directory: `C:/Temp/lingxi-nsh-ai-20261118/l3-request/`.
- Final log SHA-256: `a0cf5f4b81a5f98ca5ccb656dc97820b5ef2b75983cd4dfd20ef8350593caef1`.

The implementation remains pending fresh independent review; this output does not self-accept D6c.
