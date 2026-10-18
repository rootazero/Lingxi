use super::*;
use format::ai_contract::{AssociationIdentity, CandidateIdentity, CandidateSource, CommitSource};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};

fn source(r: &mut Reader<'_>) -> Result<CommitSource, WireError> {
    match r.u32()? {
        1 => Ok(CommitSource::L1),
        2 => Ok(CommitSource::L2Candidate),
        3 => Ok(CommitSource::Association),
        _ => Err(WireError::Tag),
    }
}
fn write_source(w: &mut Writer, s: CommitSource) -> Result<(), WireError> {
    w.u32(match s {
        CommitSource::L1 => 1,
        CommitSource::L2Candidate => 2,
        CommitSource::Association => 3,
    })
}
fn range(r: &mut Reader<'_>) -> Result<Utf16Range, WireError> {
    let value = Utf16Range {
        start: r.u64()?,
        end: r.u64()?,
    };
    if value.length().is_none() {
        return Err(WireError::Domain(ai::TrackBCError::Span));
    }
    Ok(value)
}
fn write_range(w: &mut Writer, r: Utf16Range) -> Result<(), WireError> {
    w.u64(r.start)?;
    w.u64(r.end)
}
fn document(r: &mut Reader<'_>) -> Result<DocumentAnchor, WireError> {
    Ok(DocumentAnchor {
        document_id: digest(r)?,
        document_revision: r.u64()?,
        target_prefix_utf8_digest: digest(r)?,
        target_suffix_utf8_digest: digest(r)?,
    })
}
fn write_document(w: &mut Writer, a: &DocumentAnchor) -> Result<(), WireError> {
    w.bytes(&a.document_id)?;
    w.u64(a.document_revision)?;
    w.bytes(&a.target_prefix_utf8_digest)?;
    w.bytes(&a.target_suffix_utf8_digest)
}
fn cursor(r: &mut Reader<'_>) -> Result<CursorAnchor, WireError> {
    Ok(CursorAnchor {
        document_id: digest(r)?,
        utf16_offset: r.u64()?,
        selection_empty: match r.u32()? {
            0 => false,
            1 => true,
            _ => return Err(WireError::Tag),
        },
        surrounding_utf8_digest: digest(r)?,
    })
}
fn write_cursor(w: &mut Writer, a: &CursorAnchor) -> Result<(), WireError> {
    w.bytes(&a.document_id)?;
    w.u64(a.utf16_offset)?;
    w.u32(u32::from(a.selection_empty))?;
    w.bytes(&a.surrounding_utf8_digest)
}
pub fn encode_candidate_identity(value: &CandidateIdentity) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    if value.text.len() > ai::MAX_CONTEXT_BYTES {
        return Err(WireError::Capacity);
    }
    encode(CANDIDATE_ID, |w| {
        w.u64(value.frame_id)?;
        w.u64(value.id)?;
        write_source(
            w,
            match value.source {
                CandidateSource::L1 => CommitSource::L1,
                CandidateSource::L2Candidate => CommitSource::L2Candidate,
            },
        )?;
        w.string(&value.text)?;
        write_span(w, value.key_span)?;
        w.optional_v2(&value.l1_base_id, |w, n| w.u32(*n))?;
        w.optional_v2(&value.l2_token_id, |w, n| w.u64(*n))?;
        w.bytes(&value.proof_digest)
    })
}
pub fn decode_candidate_identity(bytes: &[u8]) -> Result<CandidateIdentity, WireError> {
    let mut r = reader(bytes, CANDIDATE_ID)?;
    let frame_id = r.u64()?;
    let id = r.u64()?;
    let source = match source(&mut r)? {
        CommitSource::L1 => CandidateSource::L1,
        CommitSource::L2Candidate => CandidateSource::L2Candidate,
        CommitSource::Association => return Err(WireError::Tag),
    };
    let value = CandidateIdentity {
        frame_id,
        id,
        source,
        text: r.string(ai::MAX_CONTEXT_BYTES)?,
        key_span: span(&mut r)?,
        l1_base_id: r.optional_v2(Reader::u32)?,
        l2_token_id: r.optional_v2(Reader::u64)?,
        proof_digest: digest(&mut r)?,
    };
    r.finish()?;
    value.validate()?;
    Ok(value)
}
pub fn encode_association_identity(value: &AssociationIdentity) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode(ASSOCIATION_ID, |w| {
        w.u64(value.frame_id)?;
        w.u64(value.id)?;
        write_source(w, value.source)?;
        w.string(&value.text)?;
        w.bytes(&value.anchor_digest)
    })
}
pub fn decode_association_identity(bytes: &[u8]) -> Result<AssociationIdentity, WireError> {
    let mut r = reader(bytes, ASSOCIATION_ID)?;
    let value = AssociationIdentity {
        frame_id: r.u64()?,
        id: r.u64()?,
        source: source(&mut r)?,
        text: r.string(format::constants::ASSOCIATION_TEXT_BYTES)?,
        anchor_digest: digest(&mut r)?,
    };
    r.finish()?;
    value.validate()?;
    Ok(value)
}
pub fn encode_atomic_commit_receipt(value: &AtomicCommitReceipt) -> Result<Vec<u8>, WireError> {
    encode(COMMIT_RECEIPT, |w| {
        w.u64(value.prepared_id)?;
        write_source(w, value.source)?;
        w.bytes(&value.preflight_digest)?;
        w.bytes(&value.committed_text_digest)?;
        write_range(w, value.committed_utf16_range)?;
        write_range(w, value.l1_segment_range)?;
        w.optional_v2(&value.association_segment_range, |w, r| write_range(w, *r))?;
        write_document(w, &value.document_anchor)?;
        write_cursor(w, &value.cursor_anchor)?;
        w.u64(value.commit_sequence)?;
        w.u32(u32::from(value.host_succeeded))
    })
}
pub fn decode_atomic_commit_receipt(bytes: &[u8]) -> Result<AtomicCommitReceipt, WireError> {
    let mut r = reader(bytes, COMMIT_RECEIPT)?;
    let value = AtomicCommitReceipt {
        prepared_id: r.u64()?,
        source: source(&mut r)?,
        preflight_digest: digest(&mut r)?,
        committed_text_digest: digest(&mut r)?,
        committed_utf16_range: range(&mut r)?,
        l1_segment_range: range(&mut r)?,
        association_segment_range: r.optional_v2(range)?,
        document_anchor: document(&mut r)?,
        cursor_anchor: cursor(&mut r)?,
        commit_sequence: r.u64()?,
        host_succeeded: match r.u32()? {
            0 => false,
            1 => true,
            _ => return Err(WireError::Tag),
        },
    };
    r.finish()?;
    Ok(value)
}
/// Encode-only borrowed projection. No decoder can manufacture an Engine PreparedCommit.
pub fn encode_prepared_commit(value: &engine::PreparedCommit) -> Result<Vec<u8>, WireError> {
    encode(PREPARED_COMMIT, |w| {
        w.u64(value.id())?;
        w.u64(value.composition_revision())?;
        w.u64(value.generation())?;
        write_source(w, value.source())?;
        w.string(value.selected_text())?;
        w.count(value.normalized_reading().len())?;
        for id in value.normalized_reading() {
            w.u32(u32::from(*id))?;
        }
        w.optional_v2(&value.l2_token_id(), |w, n| w.u64(*n))?;
        w.bytes(&value.preflight_digest())?;
        write_document(w, value.document_anchor())?;
        write_cursor(w, value.cursor_anchor())?;
        w.u64(value.l1_utf16_length())
    })
}
