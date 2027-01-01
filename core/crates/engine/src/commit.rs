//! 上屏记录的构造（spec §7.4、§8.1，2026-09-24 修订（分期 4））：候选 → 上屏段与末词；
//! 建词规则 → 拼接词。纯函数，引擎（Task 8）与 CLI 的 `eval --learn` 共用。
use dict::WordId;

use crate::candidates::sentence::{Part, Sentence};
use crate::constants::{EXPRESSION_MAX_BYTES, EXPRESSION_MAX_CHARS, USER_WORD_MAX_CHARS};
use crate::learner::{CommittedSegment, ConfirmedExpression, JoinedWord, SegmentSource};
use crate::lexicon::{Lexicon, is_user};
use crate::types::{Candidate, CandidateKind, TextRef};

/// 上次上屏的末词：id 只在两次用户词典重建之间有效，文本与规范音节用于重解析（spec §8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LastWord {
    pub id: WordId,
    pub text: String,
    pub syllables: Vec<u16>,
}

impl LastWord {
    /// 查不到文本（id 越界）时为 None。
    pub fn of(id: WordId, lexicon: &Lexicon<'_>) -> Option<LastWord> {
        Some(LastWord {
            id,
            text: lexicon.text(id)?.to_string(),
            syllables: lexicon.key_of(id).unwrap_or_default(),
        })
    }
}

/// 一个候选展开成的上屏段与它的末词（spec §7.4、§8.1）。`Static` 候选（词、字、补全、退化成单词
/// 的整句）是一段、显式点选；`Owned` 整句（含全占位的 `Raw` 候选）按弧展开成逐词段，词段来源为
/// `Sentence`、非点选，占位弧段为 `Raw`；找不到对应整句（不应发生）时退化为一段 `Raw`。
pub fn candidate_segments(
    candidate: &Candidate,
    sentences: &[Sentence],
    lexicon: &Lexicon<'_>,
) -> (Vec<CommittedSegment>, Option<LastWord>) {
    match &candidate.text {
        TextRef::Static { word_id } => {
            let id = *word_id;
            let source = if candidate.kind == CandidateKind::Completion {
                SegmentSource::Completion
            } else if is_user(id) {
                SegmentSource::User(id)
            } else {
                SegmentSource::Static(id)
            };
            (
                vec![word_segment(id, source, true, lexicon)],
                LastWord::of(id, lexicon),
            )
        }
        TextRef::Owned(text) => {
            if matches!(
                candidate.kind,
                CandidateKind::English | CandidateKind::Emoji
            ) {
                return (
                    vec![CommittedSegment {
                        text: text.clone(),
                        syllables: Vec::new(),
                        source: if candidate.kind == CandidateKind::English {
                            SegmentSource::English
                        } else {
                            SegmentSource::Raw
                        },
                        selected: true,
                    }],
                    None,
                );
            }
            match sentences.iter().find(|s| s.text == *text) {
                Some(sentence) => sentence_segments(sentence, lexicon),
                None => (vec![raw_segment(text)], None),
            }
        }
    }
}

fn sentence_segments(
    sentence: &Sentence,
    lexicon: &Lexicon<'_>,
) -> (Vec<CommittedSegment>, Option<LastWord>) {
    let segments = sentence
        .parts
        .iter()
        .map(|part| match part {
            Part::Word(id) => word_segment(*id, SegmentSource::Sentence, false, lexicon),
            Part::Raw(raw) => raw_segment(raw),
        })
        .collect();
    let last = sentence.last_word.and_then(|id| LastWord::of(id, lexicon));
    (segments, last)
}

fn word_segment(
    id: WordId,
    source: SegmentSource,
    selected: bool,
    lexicon: &Lexicon<'_>,
) -> CommittedSegment {
    CommittedSegment {
        text: lexicon.text(id).unwrap_or("").to_string(),
        syllables: lexicon.key_of(id).unwrap_or_default(),
        source,
        selected,
    }
}

/// 占位段：原始字母，无音节；`Raw` 段不是点选（建词规则据 `source` 排除它）。引擎部分上屏的
/// 不可达兜底也用它，全 crate 只此一份。
pub(crate) fn raw_segment(text: &str) -> CommittedSegment {
    CommittedSegment {
        text: text.to_string(),
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: false,
    }
}

/// 最终候选选择的整条确认事实；读音只取展开段保存的规范音节。
/// Sentence 的内部词段不是独立点选，不能通过修改 selected 来表达整句确认。
pub(crate) fn confirmed_expression(segments: &[CommittedSegment]) -> Option<ConfirmedExpression> {
    let chars = segments
        .iter()
        .map(|s| s.text.chars().count())
        .sum::<usize>();
    let bytes = segments.iter().map(|s| s.text.len()).sum::<usize>();
    if !(1..=EXPRESSION_MAX_CHARS).contains(&chars)
        || bytes > EXPRESSION_MAX_BYTES
        || segments.iter().any(|s| {
            !matches!(
                s.source,
                SegmentSource::Static(_)
                    | SegmentSource::User(_)
                    | SegmentSource::Sentence
                    | SegmentSource::Completion
                    | SegmentSource::L2Candidate
            ) || s.text.is_empty()
                || !s.text.chars().all(format::ai_contract::is_han)
                || s.syllables.len() != s.text.chars().count()
                || s.syllables.iter().any(|id| pinyin::syllable(*id).is_none())
        })
    {
        return None;
    }
    Some(ConfirmedExpression {
        text: segments.iter().map(|s| s.text.as_str()).collect(),
        syllables: segments
            .iter()
            .flat_map(|s| s.syllables.iter().copied())
            .collect(),
        sources: segments.iter().map(|s| s.source).collect(),
    })
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ExpressionReading {
    Exact,
    Normalized,
    Ineligible,
}

impl ExpressionReading {
    // Mixed prefixes can bypass confirmed_expression and fall back to user-word learning.
    pub(crate) fn joined_word(
        self,
        segments: &[CommittedSegment],
        lexicon: &Lexicon<'_>,
    ) -> Option<JoinedWord> {
        if self == Self::Ineligible {
            return None;
        }
        joined_word(segments, lexicon)
    }
}

/// 建词规则（spec §8.1，裁决 R6）：全部段显式点选、段数 ≥ 2、无 `Raw` 段、总字数 ≤
/// `USER_WORD_MAX_CHARS` 时总是返回拼接词，`exists` 由 `Lexicon::find` 判定；不合规为 None。
/// 存不进用户词典的拼接词（音节超过 `MAX_SYLLABLES`、含空音节段）由学习层的 `valid_word` 过滤。
pub fn joined_word(segments: &[CommittedSegment], lexicon: &Lexicon<'_>) -> Option<JoinedWord> {
    let eligible = segments.len() >= 2
        && segments.iter().all(|s| {
            s.selected && !matches!(s.source, SegmentSource::Raw | SegmentSource::English)
        });
    if !eligible {
        return None;
    }
    let text: String = segments.iter().map(|s| s.text.as_str()).collect();
    if text.chars().count() > USER_WORD_MAX_CHARS {
        return None;
    }
    let syllables: Vec<u16> = segments
        .iter()
        .flat_map(|s| s.syllables.iter().copied())
        .collect();
    let exists = lexicon.find(&syllables, &text).is_some();
    Some(JoinedWord {
        text,
        syllables,
        exists,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::lattice::Lattice;
    use crate::lexicon::user_id;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{sample_base_with_lm, user_dictionary};
    use pinyin::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn id(base: &Base, text: &str) -> WordId {
        base.dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn word(word_id: WordId, kind: CandidateKind) -> Candidate {
        Candidate {
            text: TextRef::Static { word_id },
            key_span: 0,
            kind,
        }
    }

    fn owned(text: &str) -> Candidate {
        Candidate {
            text: TextRef::Owned(text.into()),
            key_span: 0,
            kind: CandidateKind::Sentence,
        }
    }

    #[test]
    fn emoji_candidate_commits_only_emoji_without_learning_source() {
        let candidate = Candidate {
            text: TextRef::Owned("👌".into()),
            key_span: 2,
            kind: CandidateKind::Emoji,
        };
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let (segments, last) = candidate_segments(&candidate, &[], &lexicon);
        assert_eq!(last, None);
        assert_eq!(segments.len(), 1);
        assert_eq!(segments[0].text, "👌");
        assert_eq!(segments[0].source, SegmentSource::Raw);
        assert!(segments[0].selected);
        assert!(segments[0].syllables.is_empty());
        assert!(joined_word(&segments, &lexicon).is_none());
    }

    #[test]
    fn english_candidate_has_explicit_source_and_no_context_or_joined_word() {
        let candidate = Candidate {
            text: TextRef::Owned("Application".into()),
            key_span: 11,
            kind: CandidateKind::English,
        };
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let (segments, last) = candidate_segments(&candidate, &[], &lexicon);
        assert_eq!(last, None);
        assert_eq!(segments.len(), 1);
        assert_eq!(segments[0].source, SegmentSource::English);
        assert!(joined_word(&segments, &lexicon).is_none());
    }

    fn sentences_of(base: &Base, keys: &[u8]) -> Vec<Sentence> {
        let config = EngineConfig {
            correction_enabled: false,
            ..EngineConfig::default()
        };
        let scorer = Scorer::for_base(base, &config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        sentences(&lattice, &scorer.lexicon(), keys, 3)
    }

    fn shape(segments: &[CommittedSegment]) -> Vec<(&str, SegmentSource, bool)> {
        segments
            .iter()
            .map(|s| (s.text.as_str(), s.source, s.selected))
            .collect()
    }

    fn sel(text: &str, names: &str) -> CommittedSegment {
        CommittedSegment {
            text: text.into(),
            syllables: syl(names),
            source: SegmentSource::Static(0),
            selected: true,
        }
    }

    #[test]
    fn static_word_is_one_selected_segment_with_its_canonical_key() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let xian = id(&base, "西安");
        let (segments, last) = candidate_segments(&word(xian, CandidateKind::Word), &[], &lexicon);
        assert_eq!(
            segments,
            [CommittedSegment {
                text: "西安".into(),
                syllables: syl("xi an"),
                source: SegmentSource::Static(xian),
                selected: true,
            }]
        );
        assert_eq!(
            last,
            Some(LastWord {
                id: xian,
                text: "西安".into(),
                syllables: syl("xi an"),
            })
        );
    }

    #[test]
    fn char_candidate_is_one_selected_static_segment() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let hao = id(&base, "豪");
        let (segments, last) = candidate_segments(&word(hao, CandidateKind::Char), &[], &lexicon);
        assert_eq!(
            segments,
            [CommittedSegment {
                text: "豪".into(),
                syllables: syl("hao"),
                source: SegmentSource::Static(hao),
                selected: true,
            }]
        );
        assert_eq!(last.map(|w| (w.id, w.text)), Some((hao, "豪".to_string())));
    }

    #[test]
    fn completion_and_user_candidates_carry_their_source() {
        let base = sample_base_with_lm();
        let user = user_dictionary(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base.dict, Some(&user));
        let full = id(&base, "中华人民共和国");
        let (segments, _) =
            candidate_segments(&word(full, CandidateKind::Completion), &[], &lexicon);
        assert_eq!(
            shape(&segments),
            [("中华人民共和国", SegmentSource::Completion, true)]
        );
        let (segments, last) =
            candidate_segments(&word(user_id(0), CandidateKind::Word), &[], &lexicon);
        assert_eq!(
            shape(&segments),
            [("豪的", SegmentSource::User(user_id(0)), true)]
        );
        assert_eq!(segments[0].syllables, syl("hao de"));
        assert_eq!(last.map(|w| w.id), Some(user_id(0)));
    }

    #[test]
    fn owned_sentence_expands_into_unselected_segments_with_canonical_keys() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        // woaibj：北京 走 [b, j] 两个简拼，段里仍记规范键 bei jing
        let s = sentences_of(&base, b"woaibj");
        let (segments, last) = candidate_segments(&owned("我爱北京"), &s, &lexicon);
        let sentence = SegmentSource::Sentence;
        assert_eq!(
            shape(&segments),
            [
                ("我", sentence, false),
                ("爱", sentence, false),
                ("北京", sentence, false)
            ]
        );
        assert_eq!(segments[2].syllables, syl("bei jing"));
        assert_eq!(last.map(|w| w.text), Some("北京".to_string()));
    }

    #[test]
    fn placeholder_arcs_become_raw_segments() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let s = sentences_of(&base, b"woiai");
        let (segments, last) = candidate_segments(&owned("我i爱"), &s, &lexicon);
        assert_eq!(
            shape(&segments),
            [
                ("我", SegmentSource::Sentence, false),
                ("i", SegmentSource::Raw, false),
                ("爱", SegmentSource::Sentence, false)
            ]
        );
        assert!(segments[1].syllables.is_empty());
        assert_eq!(last.map(|w| w.text), Some("爱".to_string()));
        let s = sentences_of(&base, b"iu");
        let (segments, last) = candidate_segments(&owned("iu"), &s, &lexicon);
        assert_eq!(
            shape(&segments),
            [
                ("i", SegmentSource::Raw, false),
                ("u", SegmentSource::Raw, false)
            ]
        );
        assert_eq!(last, None);
    }

    #[test]
    fn unknown_owned_text_falls_back_to_one_raw_segment() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let (segments, last) = candidate_segments(&owned("??"), &[], &lexicon);
        assert_eq!(shape(&segments), [("??", SegmentSource::Raw, false)]);
        assert_eq!(last, None);
    }

    #[test]
    fn joined_requires_two_selected_segments_without_raw() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        assert_eq!(
            joined_word(&[sel("豪", "hao"), sel("的", "de")], &lexicon),
            Some(JoinedWord {
                text: "豪的".into(),
                syllables: syl("hao de"),
                exists: false,
            })
        );
        assert_eq!(joined_word(&[sel("豪", "hao")], &lexicon), None);
        let mut incidental = sel("的", "de");
        incidental.selected = false;
        assert_eq!(joined_word(&[sel("豪", "hao"), incidental], &lexicon), None);
        let raw = CommittedSegment {
            text: "i".into(),
            syllables: Vec::new(),
            source: SegmentSource::Raw,
            selected: true,
        };
        assert_eq!(joined_word(&[sel("豪", "hao"), raw], &lexicon), None);
    }

    #[test]
    fn joined_marks_words_already_in_either_book() {
        let base = sample_base_with_lm();
        let plain = Lexicon::new(&base.dict, None);
        // base 有「好的 hao de」：已存在只计数
        assert!(
            joined_word(&[sel("好", "hao"), sel("的", "de")], &plain)
                .unwrap()
                .exists
        );
        // 同字不同音不算已有
        assert!(
            !joined_word(&[sel("好", "hao"), sel("的", "di")], &plain)
                .unwrap()
                .exists
        );
        let user = user_dictionary(&[("豪的", "hao de")]);
        let with_user = Lexicon::new(&base.dict, Some(&user));
        assert!(
            joined_word(&[sel("豪", "hao"), sel("的", "de")], &with_user)
                .unwrap()
                .exists
        );
    }

    #[test]
    fn joined_respects_the_char_limit_and_otherwise_always_fills() {
        let base = sample_base_with_lm();
        let lexicon = Lexicon::new(&base.dict, None);
        let eight: Vec<CommittedSegment> = (0..8).map(|_| sel("好", "hao")).collect();
        assert!(joined_word(&eight, &lexicon).is_some());
        let nine: Vec<CommittedSegment> = (0..9).map(|_| sel("好", "hao")).collect();
        assert_eq!(joined_word(&nine, &lexicon), None);
        // 8 字 12 个音节：引擎照填（spec「合规时总是填充」），存不存得下由学习层 valid_word 判定
        let wide: Vec<CommittedSegment> = (0..4).map(|_| sel("好的", "hao de hao")).collect();
        let joined = joined_word(&wide, &lexicon).unwrap();
        assert_eq!((joined.syllables.len(), joined.exists), (12, false));
    }
}
