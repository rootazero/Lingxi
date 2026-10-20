//! Swift L3HostDigestInteropTests 使用相同 tag 137/123 golden bytes。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l3_contract::{CorrectionKind, L3ProviderRequest, L3ProviderScope};
use ai::l3_host_records::HostRangeProof;
use ai::{L3AutoEffect, L3AutoProviderMode};
use ffi::ai_wire::contract::encode_l3_auto_effect;
use format::ai_contract::digest;
use format::commit_contract::{CursorAnchor, DocumentAnchor, Utf16Range};

const SWIFT_GOLDEN: &str = concat!(
    "010000004c585231890000000800000000000000e8030000000000000300000080000000",
    "010000004c5852316a00000001000000090000007479706f5f6f6e6c790000000d000000",
    "f09f9880e9a39ee7a5a5e380820000000887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05",
    "040000002100000062796f6b2d6c332d6175746f2d76313a70726f64756365642d73656e74656e636500000014010000",
    "010000004c5852317b0000000700000000000000010000000000000006000000000000000d000000",
    "f09f9880e9a39ee7a5a5e380820000000887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05",
    "0101010101010101010101010101010101010101010101010101010101010101060000000000000001000000",
    "1a0a2824264ff1ed84d57b6ce6374605bb58a01f19ae5a23d1d806dc6fa12445",
    "01010101010101010101010101010101010101010101010101010101010101010400000000000000",
    "6044e9f095e0b5e4d6282d554aa63a8d4954cade4afec314ad035baf8cccbc52",
    "9f92e82000d5c13a49a834049ac1bcd157e1911d192c93c1704d1fa759da7adc0300000000000000"
);

fn anchor(hex: &str) -> [u8; 32] {
    std::array::from_fn(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).unwrap())
}

#[test]
fn rust_encoded_dispatch_and_host_proof_match_swift_golden() {
    // SHA256 是 AppKit 宿主的不透明锚点，不是 Rust expected_utf8_digest 算法。
    let document = DocumentAnchor {
        document_id: [1; 32],
        document_revision: 4,
        target_prefix_utf8_digest: anchor(
            "6044e9f095e0b5e4d6282d554aa63a8d4954cade4afec314ad035baf8cccbc52",
        ),
        target_suffix_utf8_digest: anchor(
            "9f92e82000d5c13a49a834049ac1bcd157e1911d192c93c1704d1fa759da7adc",
        ),
    };
    let cursor = CursorAnchor {
        document_id: document.document_id,
        utf16_offset: 6,
        selection_empty: true,
        surrounding_utf8_digest: anchor(
            "1a0a2824264ff1ed84d57b6ce6374605bb58a01f19ae5a23d1d806dc6fa12445",
        ),
    };
    let text = "😀飞祥。";
    let effect = L3AutoEffect::Request {
        request_id: 8,
        deadline_ms: 1000,
        mode: L3AutoProviderMode::Cloud,
        request: L3ProviderRequest {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_text: text.into(),
            expected_utf8_digest: digest(text.as_bytes()),
            sentence_length_scalars: 4,
            provider_scope: L3ProviderScope::CloudAuto,
        },
        host_range_proof: HostRangeProof {
            source_sentence_id: 7,
            utf16_range: Utf16Range { start: 1, end: 6 },
            expected_text: text.into(),
            expected_utf8_digest: digest(text.as_bytes()),
            pre_write_cursor_anchor: cursor,
            pre_write_document_anchor: document,
            capability_revision: 3,
        },
    };
    let (kind, mode, deadline, payload) = encode_l3_auto_effect(&effect).unwrap();
    assert_eq!((kind, mode, deadline), (71, 3, 1000));
    let hex: String = payload.iter().map(|b| format!("{b:02x}")).collect();
    assert_eq!(hex, SWIFT_GOLDEN);
}
