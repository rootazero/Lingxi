//! 候选装配：各来源在既有搜索预算内入池，再按统一证据排序和去重。
//! 英语与 emoji 保留资源插入策略；分页由 Engine 做。
use crate::candidates::evidence::{
    CandidateEvidence, CoverageEvidence, ScoreEvidence, SourceEvidence, SourceTier, StableEvidence,
    sort_and_dedupe,
};

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::{Sentence, sentence_source};
use crate::emoji::EmojiIndex;
use crate::english::{EnglishEntry, EnglishFrequency, EnglishIndex};
use crate::lexicon::{Lexicon, is_domain, is_user};
use crate::types::{Candidate, CandidateKind, TextRef};

#[derive(Clone, Copy)]
pub(crate) enum CandidatePolicy {
    Normal,
    ShuangpinFallback,
}

pub const ENGLISH_SOURCE_PENALTY: f32 = -3.0;

/// Unified score contribution for the exact English tier. Rank fallback deliberately
/// returns `None` so it cannot be mistaken for measured frequency.
pub fn english_score(entry: &EnglishEntry<'_>) -> Option<f32> {
    match entry.frequency {
        EnglishFrequency::Measured { base_logp, .. } => Some(base_logp + ENGLISH_SOURCE_PENALTY),
        EnglishFrequency::RankFallback => None,
    }
}

#[allow(clippy::too_many_arguments)]
pub fn assemble_with_resources(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    english: Option<&EnglishIndex>,
    emoji: Option<&EmojiIndex>,
    raw_keys: &[u8],
    english_candidates_enabled: bool,
    emoji_candidates_enabled: bool,
) -> Vec<Candidate> {
    crate::candidates::evidence::sort_and_place_resources(
        assemble_with_resources_evidence(
            sentences,
            ranked,
            lexicon,
            english,
            emoji,
            raw_keys,
            english_candidates_enabled,
            emoji_candidates_enabled,
            CandidatePolicy::Normal,
        ),
        crate::candidates::evidence::ResourcePolicy::Normal,
    )
    .into_iter()
    .map(|entry| entry.candidate)
    .collect()
}

#[allow(clippy::too_many_arguments)]
pub fn assemble_shuangpin_fallback_with_resources(
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    english: Option<&EnglishIndex>,
    emoji: Option<&EmojiIndex>,
    raw_keys: &[u8],
    english_candidates_enabled: bool,
    emoji_candidates_enabled: bool,
) -> Vec<Candidate> {
    crate::candidates::evidence::sort_and_place_resources(
        assemble_with_resources_evidence(
            &[],
            ranked,
            lexicon,
            english,
            emoji,
            raw_keys,
            english_candidates_enabled,
            emoji_candidates_enabled,
            CandidatePolicy::ShuangpinFallback,
        ),
        crate::candidates::evidence::ResourcePolicy::ShuangpinFallback,
    )
    .into_iter()
    .map(|entry| entry.candidate)
    .collect()
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn assemble_with_resources_evidence(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    english: Option<&EnglishIndex>,
    emoji: Option<&EmojiIndex>,
    raw_keys: &[u8],
    english_candidates_enabled: bool,
    emoji_candidates_enabled: bool,
    policy: CandidatePolicy,
) -> Vec<CandidateEvidence> {
    let input = std::str::from_utf8(raw_keys).unwrap_or("");
    let limit = sentences.len().saturating_add(ranked.len());
    let mut entries = match policy {
        CandidatePolicy::Normal => {
            assemble_evidence_with_resources(input, sentences, ranked, lexicon, limit)
        }
        CandidatePolicy::ShuangpinFallback => assemble_shuangpin_fallback_evidence_with_resources(
            input, sentences, ranked, lexicon, limit,
        ),
    };
    let english_entries = english_evidence(
        english,
        raw_keys,
        english_candidates_enabled,
        matches!(policy, CandidatePolicy::Normal),
    )
    .into_iter()
    .filter(|entry| {
        !entries
            .iter()
            .any(|source| exact_chinese_word(source) && source.stable.text == entry.stable.text)
    })
    .collect();
    insert_english(&mut entries, english_entries, policy);
    ensure_full_span_raw(&mut entries, raw_keys);
    if emoji_candidates_enabled {
        insert_emoji(
            &mut entries,
            emoji,
            raw_keys.len(),
            matches!(policy, CandidatePolicy::Normal),
        );
    }
    entries
}

fn english_evidence(
    english: Option<&EnglishIndex>,
    raw_keys: &[u8],
    enabled: bool,
    exact_reading: bool,
) -> Vec<CandidateEvidence> {
    if !enabled {
        return Vec::new();
    }
    let exact = exact_english(english, raw_keys);
    let completions = if exact.is_none() {
        prefix_english(english, raw_keys)
    } else {
        Vec::new()
    };
    exact
        .into_iter()
        .chain(completions)
        .enumerate()
        .map(|(generation, entry)| {
            let exact = entry.key.as_bytes() == raw_keys;
            CandidateEvidence::new(
                english_candidate(&entry, raw_keys.len()),
                CoverageEvidence::new(
                    span(raw_keys.len()),
                    true,
                    exact && exact_reading,
                    !exact,
                    false,
                    exact,
                ),
                SourceEvidence::new(CandidateKind::English, SourceTier::Secondary, false),
                ScoreEvidence::new(
                    english_score(&entry).unwrap_or(f32::NEG_INFINITY),
                    0.0,
                    0.0,
                    0,
                ),
                StableEvidence::new(None, entry.display, generation),
            )
        })
        .collect()
}

fn insert_english(
    entries: &mut Vec<CandidateEvidence>,
    english: Vec<CandidateEvidence>,
    policy: CandidatePolicy,
) {
    if english.is_empty() {
        return;
    }
    entries.retain(|entry| !english.iter().any(|e| e.stable.text == entry.stable.text));
    // Insert after the last eligible Han candidate without reordering the L1 pool.
    let at = entries
        .iter()
        .rposition(|entry| {
            if matches!(policy, CandidatePolicy::ShuangpinFallback) {
                return entry.coverage.full
                    && entry.stable.text.chars().any(format::ai_contract::is_han);
            }
            exact_chinese_word(entry)
        })
        .map_or(0, |at| at + 1);
    entries.splice(at..at, english);
}

fn exact_chinese_word(entry: &CandidateEvidence) -> bool {
    entry.coverage.full
        && entry.coverage.exact_reading
        && entry.coverage.complete
        && entry.stable.word_id.is_some()
        && entry.stable.text.chars().any(format::ai_contract::is_han)
}

fn prefix_english<'a>(english: Option<&'a EnglishIndex>, raw_keys: &[u8]) -> Vec<EnglishEntry<'a>> {
    if raw_keys.len() < 2 || !raw_keys.iter().all(u8::is_ascii_lowercase) {
        return Vec::new();
    }
    english
        .and_then(|index| {
            std::str::from_utf8(raw_keys)
                .ok()
                .map(|raw| index.completions(raw, 3))
        })
        .unwrap_or_default()
}

fn english_candidate(entry: &EnglishEntry<'_>, key_len: usize) -> Candidate {
    Candidate {
        text: TextRef::Owned(entry.display.to_owned()),
        key_span: span(key_len),
        kind: CandidateKind::English,
    }
}

fn insert_emoji(
    out: &mut Vec<CandidateEvidence>,
    emoji: Option<&EmojiIndex>,
    full_span: usize,
    exact_reading: bool,
) {
    let Some(emoji) = emoji else {
        return;
    };
    let Some(entry) = out.first() else {
        return;
    };
    let candidate = &entry.candidate;
    if usize::from(candidate.key_span) != full_span {
        return;
    }
    let text = entry.stable.text.as_str();
    let value = match candidate.kind {
        CandidateKind::English => emoji.lookup(&text.to_ascii_lowercase()),
        CandidateKind::Sentence
        | CandidateKind::Word
        | CandidateKind::Char
        | CandidateKind::Completion
        | CandidateKind::PersonalExpression { .. }
            if text.chars().any(format::ai_contract::is_han) =>
        {
            emoji.lookup(text)
        }
        _ => None,
    };
    let Some(value) = value else {
        return;
    };
    let key_span = candidate.key_span;
    let anchor = text.to_owned();
    if out.iter().any(|entry| entry.stable.text == value) {
        return;
    }
    let index = usize::min(2, out.len());
    out.insert(
        index,
        CandidateEvidence::new(
            Candidate {
                text: TextRef::Owned(value.to_owned()),
                key_span,
                kind: CandidateKind::Emoji,
            },
            CoverageEvidence::new(key_span, true, exact_reading, false, false, true),
            SourceEvidence::new(CandidateKind::Emoji, SourceTier::Secondary, false),
            ScoreEvidence::new(0.0, 0.0, 0.0, 0),
            StableEvidence::new(None, value, index),
        )
        .with_resource_anchor(anchor),
    );
}
fn ensure_full_span_raw(out: &mut Vec<CandidateEvidence>, raw_keys: &[u8]) {
    if !out
        .iter()
        .any(|entry| usize::from(entry.coverage.key_span) == raw_keys.len())
        && !raw_keys.is_empty()
        && raw_keys
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(*b, b'\'' | b';'))
    {
        out.insert(
            0,
            CandidateEvidence::new(
                Candidate {
                    text: TextRef::Owned(String::from_utf8_lossy(raw_keys).into_owned()),
                    key_span: span(raw_keys.len()),
                    kind: CandidateKind::Raw,
                },
                CoverageEvidence::new(span(raw_keys.len()), true, false, false, false, false),
                SourceEvidence::new(CandidateKind::Raw, SourceTier::Raw, false),
                ScoreEvidence::new(0.0, 0.0, 0.0, 0),
                StableEvidence::new(None, String::from_utf8_lossy(raw_keys), out.len()),
            ),
        );
    }
}

fn exact_english<'a>(
    english: Option<&'a EnglishIndex>,
    raw_keys: &[u8],
) -> Option<EnglishEntry<'a>> {
    if raw_keys.len() <= 1
        || !raw_keys
            .iter()
            .all(|b| b.is_ascii_lowercase() || *b == b'\'')
    {
        return None;
    }
    english?.lookup(std::str::from_utf8(raw_keys).ok()?)
}

/// Each source has already paid its lattice/path/lookup search budget. Admit at most
/// `limit` entries from each supplied source before globally sorting; only then cap output.
pub(crate) fn assemble_evidence_with_resources(
    input: &str,
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    limit: usize,
) -> Vec<CandidateEvidence> {
    collect_evidence(sentences, ranked, lexicon, input.len(), limit)
}

pub(crate) fn assemble_shuangpin_fallback_evidence_with_resources(
    input: &str,
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    limit: usize,
) -> Vec<CandidateEvidence> {
    collect_evidence(sentences, ranked, lexicon, input.len(), limit)
}

fn collect_evidence(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    full_span: usize,
    limit: usize,
) -> Vec<CandidateEvidence> {
    let sentence_budget = sentences.len().min(limit);
    let ranked_budget = ranked.len().min(limit);
    let mut entries = Vec::with_capacity(sentence_budget.saturating_add(ranked_budget));
    entries.extend(
        sentences
            .iter()
            .take(sentence_budget)
            .enumerate()
            .filter_map(|(generation, sentence)| {
                sentence_source(sentence, lexicon, full_span, generation)
            }),
    );
    // 同一静态单字可能同时命中 s、sh、shu。只丢弃严格较弱的局部跨度。
    // 限额查询必须先按调用方的原始预算取证，不得因去重而移入后续项。
    let eligible =
        |r: &Ranked| r.complete && r.syllables == 1 && !is_user(r.word_id) && r.correction == 0;
    let strength = |r: &Ranked| (r.key_span == full_span, r.exact, r.key_span);
    let mut strongest = std::collections::HashMap::new();
    if ranked_budget == ranked.len() && ranked.iter().any(|r| eligible(r) && r.key_span < full_span)
    {
        for r in ranked.iter().filter(|r| eligible(r)) {
            let value = strength(r);
            let best = strongest.entry(r.word_id).or_insert(value);
            *best = (*best).max(value);
        }
    }
    entries.extend(ranked.iter().take(ranked_budget).enumerate().filter_map(
        |(generation, ranked)| {
            if eligible(ranked)
                && strongest
                    .get(&ranked.word_id)
                    .is_some_and(|&best| best > strength(ranked))
            {
                return None;
            }
            ranked_source(ranked, lexicon, full_span, sentence_budget + generation)
        },
    ));
    // Keep alternate readings and ownership evidence until Engine attaches active preferences.
    crate::candidates::evidence::sort_evidence(&mut entries);
    entries.truncate(limit);
    entries
}

fn ranked_source(
    r: &Ranked,
    lexicon: &Lexicon<'_>,
    full_span: usize,
    generation: usize,
) -> Option<CandidateEvidence> {
    // The engine projects derived aliases separately, after static resource anchors.
    if lexicon.is_personal_expression(r.word_id) {
        return None;
    }
    let text = lexicon.text(r.word_id)?;
    let kind = ranked_kind(r);
    Some(
        CandidateEvidence::new(
            Candidate {
                text: TextRef::Static { word_id: r.word_id },
                key_span: span(r.key_span),
                kind,
            },
            CoverageEvidence::new(
                span(r.key_span),
                r.key_span == full_span,
                r.exact,
                !r.complete,
                r.key_span < full_span,
                r.complete,
            )
            .with_added_syllables(r.added_syllables)
            .with_correction(r.correction),
            SourceEvidence::new(kind, word_tier(r.word_id), r.exact && is_user(r.word_id)),
            ScoreEvidence::new(r.score, 0.0, 0.0, 0),
            StableEvidence::new(Some(r.word_id), text, generation),
        )
        .with_reading(lexicon.key_of(r.word_id).unwrap_or_default()),
    )
}

fn word_tier(id: u32) -> SourceTier {
    if is_user(id) {
        return SourceTier::User;
    }
    if is_domain(id) {
        return SourceTier::Domain;
    }
    SourceTier::Primary
}

pub fn assemble(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
) -> Vec<Candidate> {
    let full_span = sentences
        .iter()
        .map(|s| s.key_span)
        .chain(ranked.iter().map(|r| r.key_span))
        .max()
        .unwrap_or(0);
    sort_and_dedupe(collect_evidence(
        sentences,
        ranked,
        lexicon,
        full_span,
        sentences.len().saturating_add(ranked.len()),
    ))
    .into_iter()
    .map(|entry| entry.candidate)
    .collect()
}

/// 补全（非完整匹配）→ `Completion`；单音节 → `Char`；其余 → `Word`。
fn ranked_kind(r: &Ranked) -> CandidateKind {
    if !r.complete {
        CandidateKind::Completion
    } else if r.syllables == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}

/// 键数 ≤ 48，转 u16 不会截断；仍用饱和转换守住不变量。
fn span(n: usize) -> u16 {
    u16::try_from(n).unwrap_or(u16::MAX)
}

#[cfg(test)]
mod mixed_input_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::candidates::completion::completions;
    use crate::candidates::prefix::{merge, rank};
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::english::{ENGLISH_RESOURCE_HEADER, EnglishIndex};
    use crate::lattice::Lattice;
    use crate::learner::SENTENCE_START;
    use crate::lexicon::is_user;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
    use pinyin::InputScheme;

    fn english(rows: &[(&str, &str, &str)]) -> EnglishIndex {
        let mut resource = String::from(ENGLISH_RESOURCE_HEADER);
        for (key, display, frequency) in rows {
            resource.push_str(&format!(
                "\n{key}\t{display}\t{frequency}\t{}\ttest\tenglish",
                if *frequency == "-" {
                    "rank-fallback"
                } else {
                    "measured"
                }
            ));
        }
        EnglishIndex::from_bytes(resource.as_bytes()).unwrap()
    }

    fn full_span_ranked(base: &Base, count: usize, key_span: usize) -> Vec<Ranked> {
        (0..count)
            .map(|index| Ranked {
                correction: 0,
                word_id: index as u32 % base.dict.len() as u32,
                key_span,
                syllables: 1,
                added_syllables: 0,
                exact: true,
                complete: true,
                score: -(index as f32),
            })
            .collect()
    }
    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        config.correction_enabled = false;
        let scorer = Scorer::for_base(base, &config);
        let lexicon = scorer.lexicon();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let s = sentences(&lattice, &lexicon, keys, 3);
        let mut pool = rank(&scorer, &config, keys, Context::Start);
        pool.extend(completions(&lattice, &scorer, &config));
        assemble(&s, &merge(pool, &lexicon), &lexicon)
    }

    fn text<'a>(base: &'a Base, c: &'a Candidate) -> &'a str {
        match &c.text {
            TextRef::Static { word_id } => base.dict.text(*word_id).unwrap(),
            TextRef::Owned(s) => s,
        }
    }

    #[test]
    fn exact_english_uses_display_spelling_and_explicit_score() {
        let base = Base::from_dictionary(sample_dictionary());
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let lexicon = scorer.lexicon();
        let index = english(&[
            ("app", "App", "9000"),
            ("application", "Application", "9000"),
            ("intel", "Intel", "-"),
        ]);

        let app =
            assemble_with_resources(&[], &[], &lexicon, Some(&index), None, b"app", true, false);
        assert_eq!(app.len(), 1);
        assert_eq!(app[0].text, TextRef::Owned("App".into()));
        assert_eq!(app[0].key_span, 3);
        for key in [b"intel".as_slice(), b"application".as_slice()] {
            let candidates =
                assemble_with_resources(&[], &[], &lexicon, Some(&index), None, key, true, false);
            assert_eq!(candidates.len(), 1);
            assert_eq!(candidates[0].kind, CandidateKind::English);
            assert_eq!(candidates[0].key_span, key.len() as u16);
        }
        let prefix =
            assemble_with_resources(&[], &[], &lexicon, Some(&index), None, b"ap", true, false);
        assert_eq!(prefix.len(), 2);
        assert_eq!(prefix[0].kind, CandidateKind::English);
        assert_eq!(prefix[0].text, TextRef::Owned("App".into()));
        assert_eq!(prefix[1].text, TextRef::Owned("Application".into()));
        assert!(
            assemble_with_resources(
                &[],
                &[],
                &lexicon,
                Some(&index),
                None,
                b"a\xe6\x92\x87",
                true,
                false
            )
            .is_empty()
        );
        assert!(
            assemble_with_resources(
                &[],
                &[],
                &lexicon,
                Some(&index),
                None,
                b"in\xe7\x89\xb9\xe6\x8b\x89",
                true,
                false,
            )
            .is_empty()
        );
        assert_eq!(english_score(&index.lookup("app").unwrap()), Some(-3.0));
        assert_eq!(english_score(&index.lookup("intel").unwrap()), None);
    }

    #[test]
    fn english_is_after_all_exact_full_span_words() {
        let base = Base::from_dictionary(sample_dictionary());
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let lexicon = scorer.lexicon();
        let ranked = full_span_ranked(&base, 10, 4);
        let candidates = assemble_with_resources(
            &[],
            &ranked,
            &lexicon,
            Some(&english(&[
                ("bung", "Bung", "9000"),
                ("hove", "Hove", "9000"),
            ])),
            None,
            b"hove",
            true,
            false,
        );
        let english_index = candidates
            .iter()
            .position(|candidate| candidate.kind == CandidateKind::English)
            .unwrap();
        assert_eq!(english_index, 10);
        assert!(
            candidates[..english_index]
                .iter()
                .all(|candidate| candidate.kind != CandidateKind::Completion)
        );
    }
    #[test]
    fn single_word_sentence_dedupes_with_prefix_list() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "xiaohe", b"hcde");
        let texts: Vec<&str> = list.iter().map(|c| text(&base, c)).collect();
        // 三条整句（好的 退化为 Static、好得、号+的）在前，前缀词里重复的 好的/好得 被去掉。
        // 有界多历史会保留同末词的另一条合法组合路径，仍由统一排序决定顺序。
        assert_eq!(
            texts,
            vec!["好的", "好得", "号的", "好", "号", "豪", "浩", "耗"]
        );
        assert!(matches!(list[0].text, TextRef::Static { .. }));
        assert_eq!(list[0].kind, CandidateKind::Word);
        assert_eq!(list[2].kind, CandidateKind::Sentence);
        assert_eq!(list[3].kind, CandidateKind::Char);
    }

    #[test]
    fn multi_word_sentence_is_owned_and_first() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"woaibeijing");
        assert_eq!(text(&base, &list[0]), "我爱北京");
        assert_eq!(list[0].kind, CandidateKind::Sentence);
        assert_eq!(list[0].key_span, 11);
        assert!(matches!(list[0].text, TextRef::Owned(_)));
        let first_word = list
            .iter()
            .position(|c| c.kind != CandidateKind::Sentence)
            .unwrap();
        assert!((1..=3).contains(&first_word));
        assert_eq!(text(&base, &list[first_word]), "我");
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "quanpin", b"iu");
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].kind, CandidateKind::Raw);
        assert_eq!(text(&base, &list[0]), "iu");
        assert_eq!(list[0].key_span, 2);
    }

    #[test]
    fn empty_keys_give_empty_list() {
        let base = Base::from_dictionary(sample_dictionary());
        assert!(list(&base, "quanpin", b"").is_empty());
    }

    #[test]
    fn completions_follow_same_span_words_and_precede_shorter_ones() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"zhonghua");
        let index = list
            .iter()
            .position(|c| c.kind == CandidateKind::Completion)
            .unwrap();
        assert_eq!(text(&base, &list[index]), "中华人民共和国");
        assert_eq!(list[index].key_span, 8);
        // R2：紧跟同覆盖键数（8）的完整候选之后，先于覆盖更短的词
        let same_span = list
            .iter()
            .take_while(|c| c.key_span == 8 && c.kind != CandidateKind::Completion)
            .count();
        assert_eq!(index, same_span);
        assert!(list[index + 1..].iter().all(|c| c.key_span < 8));
        assert_eq!(
            list.iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .count(),
            1
        );
    }

    #[test]
    fn same_text_user_owner_retains_the_stronger_sentence_score() {
        let base = sample_base_with_lm();
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("豪的", "hao de")])),
            bigrams: [
                ((SENTENCE_START.into(), "豪".into()), (0.0, 0.5)),
                (("豪".into(), "的".into()), (0.0, 0.5)),
            ]
            .into(),
            ..FakeLearner::default()
        };
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_engine(&base, Some(&learner), &config);
        let lexicon = scorer.lexicon();
        let keys = b"haode";
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let sentences = sentences(&lattice, &lexicon, keys, 3);
        let position = sentences
            .iter()
            .position(|s| s.text == "豪的")
            .expect("text remains among the selected paths");
        assert!(
            sentences[position].single_word.is_none(),
            "the stronger composed path remains a sentence"
        );
        let original_bounds = sentences[position].bounds.clone();
        let mut pool = rank(&scorer, &config, keys, Context::Start);
        pool.extend(completions(&lattice, &scorer, &config));
        let out = assemble(&sentences, &merge(pool, &lexicon), &lexicon);
        let candidate = out
            .iter()
            .find(|candidate| match &candidate.text {
                TextRef::Static { word_id } => lexicon.text(*word_id) == Some("豪的"),
                TextRef::Owned(text) => text == "豪的",
            })
            .expect("same-text candidate remains available after global ranking");
        assert_eq!(
            lexicon.text(match candidate.text {
                TextRef::Static { word_id } => word_id,
                TextRef::Owned(_) => panic!("same-text sentence lost the user-word identity"),
            }),
            Some("豪的")
        );
        assert!(matches!(candidate.text, TextRef::Static { word_id } if is_user(word_id)));
        assert_eq!(
            (candidate.kind, candidate.key_span),
            (CandidateKind::Word, 5)
        );
        assert_eq!(sentences[position].bounds, original_bounds);
        assert_eq!(
            out.iter()
                .filter(|c| match &c.text {
                    TextRef::Static { word_id } => lexicon.text(*word_id) == Some("豪的"),
                    TextRef::Owned(text) => text == "豪的",
                })
                .count(),
            1
        );
    }

    #[test]
    fn same_text_different_reading_keeps_sentence_identity() {
        let base = sample_base_with_lm();
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("行的", "hang de")])),
            ..FakeLearner::default()
        };
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_engine(&base, Some(&learner), &config);
        let lexicon = scorer.lexicon();
        let keys = b"xingde";
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let sentences = sentences(&lattice, &lexicon, keys, 20);
        assert!(
            sentences
                .iter()
                .any(|s| s.text == "行的" && s.word_count == 2)
        );
        let out = assemble(&sentences, &[], &lexicon);
        let candidate = out
            .iter()
            .find(|candidate| match &candidate.text {
                TextRef::Static { word_id } => lexicon.text(*word_id) == Some("行的"),
                TextRef::Owned(text) => text == "行的",
            })
            .unwrap();
        assert!(matches!(candidate.text, TextRef::Owned(_)));
        assert_eq!(candidate.kind, CandidateKind::Sentence);
    }

    #[test]
    fn corrected_two_word_sentence_does_not_adopt_user_identity() {
        let base = sample_base_with_lm();
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("豪的", "hao de")])),
            bigrams: [
                ((SENTENCE_START.into(), "豪".into()), (0.0, 0.5)),
                (("豪".into(), "的".into()), (0.0, 0.5)),
            ]
            .into(),
            ..FakeLearner::default()
        };
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.correction_enabled = true;
        let scorer = Scorer::for_engine(&base, Some(&learner), &config);
        let lexicon = scorer.lexicon();
        let keys = b"gaode";
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let sentences = sentences(&lattice, &lexicon, keys, 20);
        let position = sentences
            .iter()
            .position(|s| s.text == "豪的" && s.word_count == 2)
            .expect("corrected hao de path is available");
        assert!(!sentences[position].all_exact);
        let out = assemble(&sentences, &[], &lexicon);
        let candidate = out
            .iter()
            .find(|candidate| match &candidate.text {
                TextRef::Static { word_id } => lexicon.text(*word_id) == Some("豪的"),
                TextRef::Owned(text) => text == "豪的",
            })
            .unwrap();
        assert!(matches!(candidate.text, TextRef::Owned(_)));
    }

    #[test]
    fn raw_and_partial_paths_do_not_promote() {
        let base = sample_base_with_lm();
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("豪的", "hao de")])),
            ..FakeLearner::default()
        };
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_engine(&base, Some(&learner), &config);
        let lexicon = scorer.lexicon();
        let keys = b"haodeni";
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let full_sentences = sentences(&lattice, &lexicon, keys, 3);
        let ranked = rank(&scorer, &config, keys, Context::Start);
        let out = assemble(&full_sentences, &ranked, &lexicon);
        let word = out
            .iter()
            .find(|c| matches!(c.text, TextRef::Static { word_id } if is_user(word_id)))
            .expect("partial user prefix is still available");
        assert_eq!((word.key_span, word.kind), (5, CandidateKind::Word));
        assert!(full_sentences.iter().all(|s| s.text != "豪的"));

        let raw_keys = b"iu";
        lattice.rebuild(&scorer, &config, raw_keys, Context::Start);
        let raw = sentences(&lattice, &lexicon, raw_keys, 3);
        assert!(raw.iter().all(|s| !s.all_exact));
        assert_eq!(assemble(&raw, &[], &lexicon)[0].kind, CandidateKind::Raw);
    }
}
