//! 普通 IMK commit 的成功后回读事实。不伪造 AtomicCommitReceipt 的 preflight。
use super::*;

/// v1 宿主事实：只允许在写入后精确回读成功时发送。不能授予 replacement 权限。
#[derive(Clone, Debug)]
pub struct ObservedSuccessfulCommit {
    pub session_id: u64,
    pub activation_id: u64,
    pub generation: u64,
    pub commit_id: u64,
    pub commit_sequence: u64,
    pub source: CommitSource,
    pub text: String,
    pub committed_range: Utf16Range,
    pub l1_range: Utf16Range,
    pub association_range: Option<Utf16Range>,
    pub post_write: HostReadbackWindow,
    pub enter_confirmation: bool,
}
impl ProducedSpanLedger {
    /// 新入口不改变 Engine receipt ABI。全部检查完成后才推进序号、组件和句界。
    /// 返回句界产生的内部 sentence（即使 admission 关闭也可记账，但不能 dispatch）。
    pub fn record_observed_success(
        &mut self,
        c: ObservedSuccessfulCommit,
    ) -> Result<Option<ProducedSentence>, LedgerError> {
        let w = &c.post_write;
        if [
            c.session_id,
            c.activation_id,
            c.generation,
            c.commit_id,
            c.commit_sequence,
        ]
        .contains(&0)
            || w.validate().is_err()
            || (w.session_id, w.activation_id) != (c.session_id, c.activation_id)
            || c.committed_range.length() != Some(c.text.encode_utf16().count() as u64)
            || c.committed_range.start < w.window_range.start
            || c.committed_range.end > w.window_range.end
            || w.cursor_anchor.utf16_offset != c.committed_range.end
            || c.l1_range.start != c.committed_range.start
            || validate_sentence(&c.text).is_err()
        {
            return Err(LedgerError::Receipt);
        }
        let relative = Utf16Range {
            start: c.committed_range.start - w.window_range.start,
            end: c.committed_range.end - w.window_range.start,
        };
        if utf16_slice(&w.window_text, relative) != Some(c.text.as_str()) {
            return Err(LedgerError::Receipt);
        }
        let pieces = if c.source == CommitSource::Association {
            let tail = c.association_range.ok_or(LedgerError::Receipt)?;
            if c.l1_range.end != tail.start
                || tail.end != c.committed_range.end
                || tail.start <= c.committed_range.start
                || tail.start >= tail.end
            {
                return Err(LedgerError::Receipt);
            }
            let split = tail.start - c.committed_range.start;
            let first = utf16_slice(
                &c.text,
                Utf16Range {
                    start: 0,
                    end: split,
                },
            )
            .ok_or(LedgerError::Receipt)?;
            let second = utf16_slice(
                &c.text,
                Utf16Range {
                    start: split,
                    end: relative.end - relative.start,
                },
            )
            .ok_or(LedgerError::Receipt)?;
            vec![
                (first.into(), c.l1_range, ProducedSpanSource::L1),
                (second.into(), tail, ProducedSpanSource::Association),
            ]
        } else {
            if c.association_range.is_some() || c.l1_range != c.committed_range {
                return Err(LedgerError::Receipt);
            }
            let source = if c.source == CommitSource::L2Candidate {
                ProducedSpanSource::L2Candidate
            } else if c
                .text
                .chars()
                .all(|ch| ch.is_ascii() || "。！？".contains(ch))
            {
                ProducedSpanSource::RawLingxiCommit
            } else {
                ProducedSpanSource::L1
            };
            vec![(c.text.clone(), c.committed_range, source)]
        };
        self.record_verified_parts(
            &VerifiedCommitFacts {
                session_id: c.session_id,
                activation_id: c.activation_id,
                generation: c.generation,
                commit_id: c.commit_id,
                commit_sequence: c.commit_sequence,
                committed_range: c.committed_range,
                document_anchor: w.document_anchor.clone(),
            },
            pieces,
        )?;
        let boundary = if c.enter_confirmation {
            Some((
                SentenceBoundaryKind::Enter,
                SentenceBoundarySource::EnterConfirmation,
            ))
        } else {
            c.text.chars().last().and_then(|ch| {
                classify_sentence_boundary(ch, &w.window_text)
                    .map(|kind| (kind, SentenceBoundarySource::CommittedCharacter(ch)))
            })
        };
        Ok(boundary.and_then(|(kind, source)| {
            self.on_sentence_boundary(
                &SentenceBoundary {
                    boundary_id: c.commit_sequence,
                    kind,
                    source,
                    commit_id: c.commit_id,
                    session_id: c.session_id,
                    activation_id: c.activation_id,
                    generation: c.generation,
                    document_anchor: w.document_anchor.clone(),
                    cursor_anchor: w.cursor_anchor.clone(),
                    raw_ascii_context: w.window_text.clone(),
                },
                w,
            )
        }))
    }
}
