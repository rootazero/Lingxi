//! H4：同一份真实 Engine/FFI preflight receipt 被 ledger 原样接受。
#![allow(clippy::unwrap_used, clippy::expect_used)]
mod ai_host_support;

use ai::l3_host_records::HostReadbackWindow;
use ai::produced_span_ledger::*;
use ai_host_support::{HostHandle, activate_payload, base_identity, make_event};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::LxStatus;
use ffi::ai_abi::lx_host_ai_process;
use ffi::ai_wire::contract::{
    decode_atomic_commit_receipt_for_prepared, encode_atomic_commit_receipt, encode_l3_invalidation,
};
use format::ai_contract::{CommitSource, digest};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};

#[test]
fn observed_commit_readback_mismatch_is_rejected_without_advancing_ledger() {
    let document = DocumentAnchor {
        document_id: digest(b"document"),
        document_revision: 1,
        target_prefix_utf8_digest: digest(b"prefix"),
        target_suffix_utf8_digest: digest(b"suffix"),
    };
    let cursor = CursorAnchor {
        document_id: document.document_id,
        utf16_offset: 3,
        selection_empty: true,
        surrounding_utf8_digest: digest("飞祥。".as_bytes()),
    };
    let range = Utf16Range { start: 0, end: 3 };
    let readback = HostReadbackWindow {
        session_id: 1,
        activation_id: 1,
        document_anchor: document.clone(),
        cursor_anchor: cursor.clone(),
        window_range: range,
        window_utf8_digest: digest("飞祥。".as_bytes()),
        window_text: "飞祥。".into(),
        capability_revision: 1,
    };
    let commit = |post_write| ObservedSuccessfulCommit {
        session_id: 1,
        activation_id: 1,
        generation: 1,
        commit_id: 1,
        commit_sequence: 1,
        source: CommitSource::L1,
        text: "飞祥。".into(),
        committed_range: range,
        l1_range: range,
        association_range: None,
        post_write,
        enter_confirmation: true,
    };
    let mut ledger = ProducedSpanLedger::default();
    assert!(
        ledger
            .record_observed_success(commit(readback.clone()))
            .unwrap()
            .is_some()
    );
    assert_eq!(ledger.span_count(), 1);

    let mut mismatch = readback;
    mismatch.window_text = "飞翔。".into();
    mismatch.window_utf8_digest = digest("飞翔。".as_bytes());
    mismatch.cursor_anchor.utf16_offset = 3;
    assert_eq!(
        ledger.record_observed_success(commit(mismatch)),
        Err(LedgerError::Receipt)
    );
    assert_eq!(ledger.span_count(), 1);
}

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
    assert_eq!(
        ledger.record_success(SuccessfulCommitReceipt {
            session_id: 1,
            activation_id: 1,
            generation,
            text: text.clone(),
            receipt: decoded.clone(),
            post_write: CommitPostWriteSnapshot {
                document_anchor: post_document.clone(),
                cursor_anchor: post_cursor.clone(),
            },
        }),
        Err(LedgerError::Receipt)
    );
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
    assert!(ledger.on_sentence_boundary(&event, &window).is_none());
    let mut forged = receipt;
    forged.cursor_anchor = post_cursor;
    assert!(encode_atomic_commit_receipt(&forged).is_err());
}

#[test]
fn stale_l3_lifecycle_identity_is_rejected_before_ledger_delivery() {
    let host = HostHandle::new();
    let identity = base_identity();
    let activate_payload = activate_payload();
    let activate = make_event(identity, 9, 0, 0, 0, 0, &activate_payload);
    let mut out: *const ffi::ai_abi::LxAiBatch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host.0, &activate, &mut out as *mut _) },
        LxStatus::Ok
    );

    let mut stale = identity;
    stale.generation += 1;
    stale.input_epoch += 1;
    stale.composition_revision += 1;
    stale.context_revision += 1;
    let invalidation = encode_l3_invalidation(8).unwrap();
    let event = make_event(stale, 71, 0, 0, 0, 1, &invalidation);
    assert_eq!(
        unsafe { lx_host_ai_process(host.0, &event, &mut out as *mut _) },
        LxStatus::StaleResult
    );
}
