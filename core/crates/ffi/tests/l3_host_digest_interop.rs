//! Swift L3HostDigestInteropTests 使用相同 tag 137/123 golden bytes。
//!
//! golden 是 **Cloud** 自动 L3 排程（`L3AutoProviderMode::Cloud`，wire mode = 2），
//! 其 nested tag 106 的 `provider_scope` 必须是 `cloud-l3-auto-v1:produced-sentence`
//! （`ai::l3_contract::L3ProviderScope::CloudAuto` 的唯一 wire 值）。
//! 早期 byok 双 provider 时期遗留的 mode = 3 / `byok-l3-auto-v1:...` fixture 已随
//! `refactor: unify cloud provider architecture` 退役，Rust `L3AutoProviderMode` 与
//! `L3ProviderScope` 是唯一 writer；Swift 侧只镜像本文件的字节，不改协议。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l3_contract::{CorrectionKind, L3ProviderRequest, L3ProviderScope};
use ai::l3_host_records::HostRangeProof;
use ai::produced_span_ledger::L3Admission;
use ai::{L3AutoEffect, L3AutoProviderMode};
use ffi::ai_wire::contract::{decode_l3_auto_config, encode_l3_auto_config, encode_l3_auto_effect};
use format::ai_contract::digest;
use format::commit_contract::{CursorAnchor, DocumentAnchor, Utf16Range};

const SWIFT_GOLDEN: &str = concat!(
    "010000004c585231890000000800000000000000e8030000000000000200000080000000010000",
    "004c5852316a00000001000000090000007479706f5f6f6e6c790000000d000000f09f9880e9a3",
    "9ee7a5a5e380820000000887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d5301",
    "69aa050400000022000000636c6f75642d6c332d6175746f2d76313a70726f64756365642d7365",
    "6e74656e6365000014010000010000004c5852317b000000070000000000000001000000000000",
    "0006000000000000000d000000f09f9880e9a39ee7a5a5e380820000000887643a93fee04e7343",
    "284f1c8b58d4161c44a88cdc1d73a1d03d530169aa050101010101010101010101010101010101",
    "0101010101010101010101010101010600000000000000010000001a0a2824264ff1ed84d57b6c",
    "e6374605bb58a01f19ae5a23d1d806dc6fa1244501010101010101010101010101010101010101",
    "0101010101010101010101010104000000000000006044e9f095e0b5e4d6282d554aa63a8d4954",
    "cade4afec314ad035baf8cccbc529f92e82000d5c13a49a834049ac1bcd157e1911d192c93c170",
    "4d1fa759da7adc0300000000000000"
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
    let hex: String = payload.iter().map(|b| format!("{b:02x}")).collect();
    assert_eq!((kind, mode, deadline), (71, 2, 1000));
    assert_eq!(hex, SWIFT_GOLDEN);
}

fn admission() -> L3Admission {
    L3Admission {
        ai_master_enabled: true,
        l3_auto_enabled: true,
        independent_consent: true,
        provider_scope_matches: true,
        safe_target: true,
        privacy_allows_exact_text: true,
        macos_atomic_ready: true,
        ios_keyboard_v1: false,
        config_revision: 1,
        privacy_revision: 2,
        capability_revision: 3,
    }
}

/// 配置面 wire mode 与 Rust 枚举判别值同源：Local = 1、Cloud = 2。
/// Local 只在配置面出现，不携带任何 Provider 契约（不会形成 tag 137 请求）。
#[test]
fn l3_auto_config_mode_discriminants_match_rust_enum() {
    for (expected_wire, mode) in [
        (1_u32, L3AutoProviderMode::Local),
        (2_u32, L3AutoProviderMode::Cloud),
    ] {
        let bytes = encode_l3_auto_config(&admission(), mode).unwrap();
        assert_eq!(
            u32::from_le_bytes(bytes[12..16].try_into().unwrap()),
            expected_wire,
            "tag 134 配置记录的 mode 必须等于枚举判别值"
        );
        let (decoded, decoded_mode) = decode_l3_auto_config(&bytes).unwrap();
        assert_eq!(decoded, admission());
        assert_eq!(decoded_mode, mode);
    }
}

/// 只有 Cloud 分支获得冻结的 Cloud scope；Local 没有 `LocalAuto` 契约，
/// 因此 `L3ProviderScope` 不存在任何 local/降级 wire 许可。
#[test]
fn only_cloud_scope_is_a_wire_permitted_provider_scope() {
    assert_eq!(
        L3ProviderScope::CloudAuto.wire_value(),
        "cloud-l3-auto-v1:produced-sentence"
    );
    assert!(L3ProviderScope::from_wire("byok-l3-auto-v1:produced-sentence").is_err());
}
