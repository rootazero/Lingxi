#![allow(clippy::unwrap_used, clippy::expect_used)]

//! Task 2 focused tests: bounded `ContextBuffer`, owned `ContextWindow`
//! snapshots, complete-segment eviction and clock-free `BoundarySignal`.
//!
//! The 4096-byte / 64-segment limits are asserted as literals here so the
//! public contract stays locked even though the constants themselves are
//! crate-internal.

use ai::{
    BoundaryKind, BoundarySignal, ContextBuffer, ContextClearReason, ContextError, ContextRevision,
    ContextSegment, Cursor, Generation, SessionId, Source, TextTarget,
};

const BYTE_LIMIT: usize = 4096;
const SEGMENT_LIMIT: usize = 64;

fn seg(text: String, generation: u64) -> ContextSegment {
    ContextSegment::new(text, Source::Keyboard, Generation::new(generation))
}

fn bytes_of(segments: &[ContextSegment]) -> usize {
    segments.iter().map(ContextSegment::bytes).sum()
}

#[test]
fn append_advances_revision_and_snapshot_is_owned() {
    let mut buffer = ContextBuffer::new(SessionId::new(7));
    assert_eq!(buffer.revision(), ContextRevision::new(0));
    assert!(buffer.segments().is_empty());
    assert_eq!(buffer.bytes(), 0);

    // "你好" is 6 UTF-8 bytes; byte accounting must be UTF-8, not scalar count.
    let rev1 = buffer.append(seg("你好".to_string(), 1)).unwrap();
    assert_eq!(rev1, ContextRevision::new(1));
    assert_eq!(buffer.revision(), ContextRevision::new(1));
    assert_eq!(buffer.bytes(), 6);

    let window = buffer.snapshot();
    assert_eq!(window.revision(), ContextRevision::new(1));
    assert_eq!(window.bytes(), 6);
    assert_eq!(window.segments().len(), 1);
    assert_eq!(window.segments()[0].text, "你好");
    assert_eq!(window.segments()[0].generation, Generation::new(1));

    // Mutating the buffer after the snapshot must not touch the handed-out window.
    let rev2 = buffer.append(seg("世界".to_string(), 2)).unwrap();
    assert_eq!(rev2, ContextRevision::new(2));
    assert_eq!(window.segments().len(), 1);
    assert_eq!(window.bytes(), 6);
    assert_eq!(window.revision(), ContextRevision::new(1));

    let window2 = buffer.snapshot();
    assert_eq!(window2.segments().len(), 2);
    assert_eq!(window2.bytes(), 12);
    assert_ne!(window.revision(), window2.revision());

    // Clearing the buffer still leaves earlier snapshots intact.
    buffer.clear(ContextClearReason::UserReset);
    assert!(buffer.segments().is_empty());
    assert_eq!(buffer.bytes(), 0);
    assert_eq!(window2.segments().len(), 2);
    assert_eq!(window2.bytes(), 12);
}

#[test]
fn context_evicts_complete_old_segments_at_byte_limit() {
    let mut buffer = ContextBuffer::new(SessionId::new(1));

    // Four complete 1000-byte segments = 4000 bytes, under the limit.
    for i in 0..4u64 {
        buffer.append(seg("x".repeat(1000), i)).unwrap();
    }
    assert_eq!(buffer.bytes(), 4000);
    assert_eq!(buffer.segments().len(), 4);

    // The fifth pushes total to 5000 > 4096: exactly one whole oldest segment
    // must be dropped, never a partial truncation of the newest.
    buffer.append(seg("y".repeat(1000), 4)).unwrap();
    assert_eq!(buffer.bytes(), 4000);
    assert_eq!(buffer.segments().len(), 4);
    assert!(buffer.bytes() <= BYTE_LIMIT);
    assert_eq!(buffer.segments().last().unwrap().bytes(), 1000);
    assert_eq!(buffer.segments().last().unwrap().text, "y".repeat(1000));
    assert_eq!(bytes_of(buffer.segments()), buffer.bytes());

    // 1000 + 1000 + 1000 + 1900 = 4900: two old segments must go so the newest
    // 1900-byte segment is retained whole and the running total stays bounded.
    buffer.append(seg("z".repeat(1900), 5)).unwrap();
    assert!(buffer.bytes() <= BYTE_LIMIT);
    assert_eq!(buffer.segments().last().unwrap().bytes(), 1900);
    assert_eq!(buffer.segments().last().unwrap().text, "z".repeat(1900));
    assert_eq!(bytes_of(buffer.segments()), buffer.bytes());
}

#[test]
fn context_rejects_single_segment_over_limit() {
    let mut buffer = ContextBuffer::new(SessionId::new(2));
    buffer.append(seg("ok".to_string(), 0)).unwrap();

    let before_revision = buffer.revision();
    let before_bytes = buffer.bytes();
    let before_len = buffer.segments().len();

    let err = buffer.append(seg("x".repeat(4097), 1)).unwrap_err();
    assert_eq!(
        err,
        ContextError::SegmentTooLarge {
            bytes: 4097,
            limit: 4096,
        }
    );

    // Error path must leave Buffer state and revision untouched.
    assert_eq!(buffer.revision(), before_revision);
    assert_eq!(buffer.bytes(), before_bytes);
    assert_eq!(buffer.segments().len(), before_len);
    assert_eq!(buffer.segments().last().unwrap().text, "ok");

    // A segment exactly at the limit is accepted, not rejected.
    let rev = buffer.append(seg("y".repeat(4096), 2)).unwrap();
    assert_eq!(rev.get(), before_revision.get() + 1);
    assert!(buffer.bytes() <= BYTE_LIMIT);
    assert_eq!(buffer.segments().last().unwrap().bytes(), 4096);
    assert_eq!(bytes_of(buffer.segments()), buffer.bytes());
}

#[test]
fn context_evicts_after_sixty_four_segments() {
    let mut buffer = ContextBuffer::new(SessionId::new(3));
    for i in 0..64u64 {
        buffer.append(seg(format!("s{i}"), i)).unwrap();
    }
    assert_eq!(buffer.segments().len(), SEGMENT_LIMIT);
    assert_eq!(bytes_of(buffer.segments()), buffer.bytes());

    // The 65th segment forces exactly one whole oldest segment out.
    buffer.append(seg("overflow".to_string(), 64)).unwrap();
    assert_eq!(buffer.segments().len(), SEGMENT_LIMIT);
    assert_eq!(buffer.segments().first().unwrap().text, "s1");
    assert_eq!(buffer.segments().last().unwrap().text, "overflow");
    assert_eq!(bytes_of(buffer.segments()), buffer.bytes());
}

#[test]
fn clear_invalidates_old_revision() {
    let mut buffer = ContextBuffer::new(SessionId::new(4));
    buffer.append(seg("hi".to_string(), 0)).unwrap();
    let window = buffer.snapshot();

    let cleared = buffer.clear(ContextClearReason::FocusChange);
    assert_eq!(cleared, window.revision().next());
    assert_ne!(cleared, window.revision());
    assert!(buffer.segments().is_empty());
    assert_eq!(buffer.bytes(), 0);
    assert_eq!(
        buffer.last_clear_reason(),
        Some(ContextClearReason::FocusChange)
    );

    // The stale window keeps its old revision and content.
    assert_eq!(window.revision(), ContextRevision::new(1));
    assert_eq!(window.segments().len(), 1);

    // A fresh snapshot carries the post-clear revision and no segments.
    let fresh = buffer.snapshot();
    assert_eq!(fresh.revision(), cleared);
    assert!(fresh.segments().is_empty());
    assert_eq!(fresh.bytes(), 0);
}

#[test]
fn boundary_signal_preserves_injected_time_and_target() {
    let target = TextTarget::new(SessionId::new(9), Cursor::new(3, 5), Cursor::new(3, 8));
    let signal = BoundarySignal::new(BoundaryKind::QuietPeriod, 123_456_789, target, false);

    assert_eq!(signal.kind(), BoundaryKind::QuietPeriod);
    assert_eq!(signal.now_ms(), 123_456_789);
    assert_eq!(signal.target(), target);
    assert_eq!(signal.target().session, SessionId::new(9));
    assert_eq!(signal.target().anchor, Cursor::new(3, 5));
    assert_eq!(signal.target().head, Cursor::new(3, 8));
    assert!(!signal.explicit());

    // Zero is a valid injected timestamp and must be preserved verbatim.
    let explicit = BoundarySignal::new(BoundaryKind::ExplicitCorrection, 0, target, true);
    assert_eq!(explicit.kind(), BoundaryKind::ExplicitCorrection);
    assert_eq!(explicit.now_ms(), 0);
    assert!(explicit.explicit());
    assert_eq!(explicit.target(), target);
}
