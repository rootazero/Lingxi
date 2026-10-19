//! H4：同一份真实 Engine/FFI preflight receipt 被 ledger 原样接受。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l3_host_records::HostReadbackWindow;
use ai::produced_span_ledger::*;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::ai_wire::contract::{
    decode_atomic_commit_receipt_for_prepared, encode_atomic_commit_receipt,
};
use format::ai_contract::digest;
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};

#[test]
fn confirmed_engine_commit_roundtrips_ffi_without_rewriting_preflight_anchors() {
    let pre_document = DocumentAnchor {
        document_id: digest(b"document"),
        document_revision: 1,
        target_prefix_utf8_digest: digest(b"pre-prefix"),
        target_suffix_utf8_digest: digest(b"pre-suffix"),
    };
    let pre_cursor = CursorAnchor {
        document_id: pre_document.document_id,
        utf16_offset: 7,
        selection_empty: true,
        surrounding_utf8_digest: digest(b"pre-surrounding"),
    };
    let dict = engine::testkit::user_dictionary(&[("你好", "ni hao")]);
    let mut engine = Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.set_commit_target(pre_document.clone(), pre_cursor.clone());
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let prepared = engine
        .preview_default_commit(engine.composition_snapshot().unwrap())
        .unwrap();
    let text = prepared.selected_text().to_owned();
    assert_eq!(text, "你好");
    let generation = prepared.generation();
    let committed = Utf16Range { start: 7, end: 9 };
    let receipt = AtomicCommitReceipt {
        prepared_id: prepared.id(),
        source: prepared.source(),
        preflight_digest: prepared.preflight_digest(),
        committed_text_digest: digest(text.as_bytes()),
        committed_utf16_range: committed,
        l1_segment_range: committed,
        association_segment_range: None,
        document_anchor: pre_document.clone(),
        cursor_anchor: pre_cursor.clone(),
        commit_sequence: 1,
        host_succeeded: true,
    };
    let encoded = encode_atomic_commit_receipt(&receipt).unwrap();
    let decoded = decode_atomic_commit_receipt_for_prepared(&encoded, &prepared).unwrap();
    assert_eq!(decoded, receipt);
    let commit_id = decoded.prepared_id;
    engine.confirm_commit(prepared, decoded.clone()).unwrap();
    // post-write 是另一次宿主观察，不能把它塞回既有 Engine receipt。
    let post_document = DocumentAnchor {
        document_revision: 2,
        target_prefix_utf8_digest: digest(b"post-prefix"),
        target_suffix_utf8_digest: digest(b"post-suffix"),
        ..pre_document
    };
    let post_cursor = CursorAnchor {
        utf16_offset: 9,
        surrounding_utf8_digest: digest(b"post-surrounding"),
        ..pre_cursor
    };
    let mut ledger = ProducedSpanLedger::default();
    ledger
        .record_success(SuccessfulCommitReceipt {
            session_id: 1,
            activation_id: 1,
            generation,
            text: text.clone(),
            receipt: decoded.clone(),
            post_write: CommitPostWriteSnapshot {
                document_anchor: post_document.clone(),
                cursor_anchor: post_cursor.clone(),
            },
        })
        .unwrap();
    assert_eq!(decoded, receipt);
    assert_eq!(decoded.cursor_anchor.utf16_offset, 7);
    let window = HostReadbackWindow {
        session_id: 1,
        activation_id: 1,
        document_anchor: post_document.clone(),
        cursor_anchor: post_cursor.clone(),
        window_range: committed,
        window_utf8_digest: digest(text.as_bytes()),
        window_text: text,
        capability_revision: 1,
    };
    let event = SentenceBoundary {
        boundary_id: 1,
        kind: SentenceBoundaryKind::Enter,
        source: SentenceBoundarySource::EnterConfirmation,
        commit_id,
        session_id: 1,
        activation_id: 1,
        generation,
        document_anchor: post_document.clone(),
        cursor_anchor: post_cursor.clone(),
        raw_ascii_context: String::new(),
    };
    let sentence = ledger.on_sentence_boundary(&event, &window).unwrap();
    assert_eq!(sentence.utf16_range, committed);
    assert_eq!(sentence.document_anchor, post_document);
    assert_eq!(sentence.cursor_anchor, post_cursor);
    let mut forged = receipt;
    forged.cursor_anchor = post_cursor;
    assert!(encode_atomic_commit_receipt(&forged).is_err());
}
