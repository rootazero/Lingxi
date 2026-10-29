//! 候选装配：过滤混合占位路径，在去重前保留精确词条证据。
//! 英语精确命中时按「明确中文词条、英语、其余 L1」稳定分组；分页由 Engine 做。
use std::collections::{HashMap, HashSet};

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::{Part, Sentence};
use crate::emoji::EmojiIndex;
use crate::english::{EnglishEntry, EnglishFrequency, EnglishIndex};
use crate::lexicon::Lexicon;
use crate::types::{Candidate, CandidateKind, TextRef};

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
    _visible_limit: usize,
    english_enabled: bool,
    emoji_enabled: bool,
) -> Vec<Candidate> {
    let entries = merged_entries(sentences, ranked, lexicon, raw_keys.len());
    let has_explicit_chinese = entries.iter().any(|source| source.exact_word);
    let exact = english_enabled
        .then(|| exact_english(english, raw_keys))
        .flatten();
    let completions = if english_enabled && !has_explicit_chinese {
        prefix_english(english, raw_keys)
    } else {
        Vec::new()
    };
    let (exact_chinese, other): (Vec<_>, Vec<_>) = entries.into_iter().partition(|s| s.exact_word);
    let mut out = exact_chinese
        .into_iter()
        .map(|source| source.candidate)
        .collect::<Vec<_>>();
    let mut seen = out
        .iter()
        .filter_map(|candidate| candidate_text(candidate, lexicon))
        .map(str::to_owned)
        .collect::<HashSet<_>>();
    if let Some(entry) = exact
        && seen.insert(entry.display.to_owned())
    {
        out.push(english_candidate(&entry, raw_keys.len()));
    }
    for entry in completions {
        if seen.insert(entry.display.to_owned()) {
            out.push(english_candidate(&entry, raw_keys.len()));
        }
    }
    out.extend(other.into_iter().filter_map(|source| {
        let text = source.text.to_owned();
        seen.insert(text).then_some(source.candidate)
    }));
    ensure_full_span_raw(&mut out, raw_keys);
    if emoji_enabled {
        insert_emoji(&mut out, emoji, lexicon);
    }
    out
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

fn candidate_text<'a>(candidate: &'a Candidate, lexicon: &'a Lexicon<'_>) -> Option<&'a str> {
    match &candidate.text {
        TextRef::Static { word_id } => lexicon.text(*word_id),
        TextRef::Owned(text) => Some(text),
    }
}

fn insert_emoji(out: &mut Vec<Candidate>, emoji: Option<&EmojiIndex>, lexicon: &Lexicon<'_>) {
    let Some(emoji) = emoji else {
        return;
    };
    let Some((index, key_span, value)) = out.iter().enumerate().find_map(|(index, candidate)| {
        let text = candidate_text(candidate, lexicon)?;
        let key = if candidate.kind == CandidateKind::English {
            text.to_ascii_lowercase()
        } else if matches!(
            candidate.kind,
            CandidateKind::Sentence
                | CandidateKind::Word
                | CandidateKind::Char
                | CandidateKind::Completion
        ) && text.chars().any(format::ai_contract::is_han)
        {
            text.to_owned()
        } else {
            return None;
        };
        emoji
            .lookup(&key)
            .map(|value| (index, candidate.key_span, value))
    }) else {
        return;
    };
    out.insert(
        index + 1,
        Candidate {
            text: TextRef::Owned(value.to_owned()),
            key_span,
            kind: CandidateKind::Emoji,
        },
    );
}
pub fn assemble_with_english(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    english: Option<&EnglishIndex>,
    raw_keys: &[u8],
    _visible_limit: usize,
) -> Vec<Candidate> {
    let entries = merged_entries(sentences, ranked, lexicon, raw_keys.len());
    let entry = exact_english(english, raw_keys);
    let mut out = Vec::new();
    if let Some(entry) = entry {
        // Partition before dropping evidence; neither score nor viewport can outrank exact Chinese.
        let (exact, other): (Vec<_>, Vec<_>) = entries.into_iter().partition(|s| s.exact_word);
        out.extend(exact.into_iter().map(|s| s.candidate));
        out.push(Candidate {
            text: TextRef::Owned(entry.display.to_owned()),
            key_span: span(raw_keys.len()),
            kind: CandidateKind::English,
        });
        out.extend(
            other
                .into_iter()
                .filter(|s| s.text != entry.display)
                .map(|s| s.candidate),
        );
    } else {
        out.extend(entries.into_iter().map(|s| s.candidate));
    }
    ensure_full_span_raw(&mut out, raw_keys);
    out
}

fn ensure_full_span_raw(out: &mut Vec<Candidate>, raw_keys: &[u8]) {
    if !out
        .iter()
        .any(|c| usize::from(c.key_span) == raw_keys.len())
        && !raw_keys.is_empty()
        && raw_keys
            .iter()
            .all(|b| b.is_ascii_lowercase() || matches!(*b, b'\'' | b';'))
    {
        out.insert(
            0,
            Candidate {
                text: TextRef::Owned(String::from_utf8_lossy(raw_keys).into_owned()),
                key_span: span(raw_keys.len()),
                kind: CandidateKind::Raw,
            },
        );
    }
}

fn exact_english<'a>(
    english: Option<&'a EnglishIndex>,
    raw_keys: &[u8],
) -> Option<EnglishEntry<'a>> {
    if raw_keys.is_empty()
        || !raw_keys
            .iter()
            .all(|b| b.is_ascii_lowercase() || *b == b'\'')
    {
        return None;
    }
    english?.lookup(std::str::from_utf8(raw_keys).ok()?)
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
    merged_entries(sentences, ranked, lexicon, full_span)
        .into_iter()
        .map(|s| s.candidate)
        .collect()
}

struct Source<'a> {
    text: &'a str,
    candidate: Candidate,
    exact_word: bool,
}

fn merged_entries<'a>(
    sentences: &'a [Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'a>,
    full_span: usize,
) -> Vec<Source<'a>> {
    let mut out: Vec<Source<'a>> = Vec::new();
    let mut taken: HashMap<&str, usize> = HashMap::new();
    let sources = sentences
        .iter()
        .filter_map(|s| sentence_source(s, lexicon, full_span))
        .chain(
            ranked
                .iter()
                .filter_map(|r| ranked_source(r, lexicon, full_span)),
        );
    for source in sources {
        if let Some(&at) = taken.get(source.text) {
            if source.exact_word && !out[at].exact_word {
                out[at] = source;
            }
            continue;
        }
        taken.insert(source.text, out.len());
        out.push(source);
    }
    out
}

fn sentence_source<'a>(
    sentence: &'a Sentence,
    lexicon: &Lexicon<'a>,
    full_span: usize,
) -> Option<Source<'a>> {
    if sentence.parts.iter().any(|p| matches!(p, Part::Raw(_)))
        && sentence.parts.iter().any(|p| matches!(p, Part::Word(_)))
    {
        return None;
    }
    let candidate = sentence_candidate(sentence, lexicon);
    let exact_word = sentence.all_exact
        && sentence.key_span == full_span
        && matches!(candidate.text, TextRef::Static { .. })
        && sentence.text.chars().any(format::ai_contract::is_han);
    Some(Source {
        text: &sentence.text,
        candidate,
        exact_word,
    })
}

fn ranked_source<'a>(r: &Ranked, lexicon: &Lexicon<'a>, full_span: usize) -> Option<Source<'a>> {
    let text = lexicon.text(r.word_id)?;
    Some(Source {
        text,
        candidate: Candidate {
            text: TextRef::Static { word_id: r.word_id },
            key_span: span(r.key_span),
            kind: ranked_kind(r),
        },
        exact_word: r.exact
            && r.complete
            && r.key_span == full_span
            && text.chars().any(format::ai_contract::is_han),
    })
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

fn sentence_candidate(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Candidate {
    let key_span = span(sentence.key_span);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        },
        None if sentence.word_count >= 2 && sentence.all_exact => {
            if let Some(word_id) = matching_user_word(sentence, lexicon) {
                Candidate {
                    text: TextRef::Static { word_id },
                    key_span,
                    kind: CandidateKind::Word,
                }
            } else {
                owned_sentence_candidate(sentence, key_span)
            }
        }
        None => owned_sentence_candidate(sentence, key_span),
    }
}

fn matching_user_word(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Option<u32> {
    let mut key = Vec::new();
    for part in &sentence.parts {
        let Part::Word(id) = part else {
            return None;
        };
        key.extend(lexicon.key_of(*id)?);
    }
    lexicon.find_user(&key, &sentence.text)
}

fn owned_sentence_candidate(sentence: &Sentence, key_span: u16) -> Candidate {
    Candidate {
        text: TextRef::Owned(sentence.text.clone()),
        key_span,
        kind: if sentence.all_raw {
            CandidateKind::Raw
        } else {
            CandidateKind::Sentence
        },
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
                word_id: index as u32 % base.dict.len() as u32,
                key_span,
                syllables: 1,
                exact: true,
                complete: true,
                score: -(index as f32),
            })
            .collect()
    }
    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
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
    fn exact_english_is_case_preserving_exact_only_and_explicitly_scored() {
        let base = Base::from_dictionary(sample_dictionary());
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let lexicon = scorer.lexicon();
        let index = english(&[
            ("app", "App", "9000"),
            ("application", "Application", "9000"),
            ("intel", "Intel", "-"),
        ]);

        for key in [
            b"app".as_slice(),
            b"intel".as_slice(),
            b"application".as_slice(),
        ] {
            let candidates = assemble_with_english(&[], &[], &lexicon, Some(&index), key, 8);
            assert_eq!(candidates.len(), 1);
            assert_eq!(candidates[0].kind, CandidateKind::English);
            assert_eq!(candidates[0].key_span, key.len() as u16);
        }
        let prefix = assemble_with_english(&[], &[], &lexicon, Some(&index), b"ap", 8);
        assert_eq!(prefix.len(), 1);
        assert_eq!(prefix[0].kind, CandidateKind::Raw);
        assert_eq!(prefix[0].text, TextRef::Owned("ap".into()));
        assert!(
            assemble_with_english(&[], &[], &lexicon, Some(&index), b"a\xe6\x92\x87", 8).is_empty()
        );
        assert!(
            assemble_with_english(
                &[],
                &[],
                &lexicon,
                Some(&index),
                b"in\xe7\x89\xb9\xe6\x8b\x89",
                8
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
        let candidates = assemble_with_english(
            &[],
            &ranked,
            &lexicon,
            Some(&english(&[
                ("bung", "Bung", "9000"),
                ("hove", "Hove", "9000"),
            ])),
            b"hove",
            8,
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
        // 三条整句（好的 退化为 Static、好得、好+地）在前，前缀词里重复的 好的/好得 被去掉
        assert_eq!(
            texts,
            vec!["好的", "好得", "好地", "好", "号", "豪", "浩", "耗"]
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
    fn same_text_user_word_replaces_sentence_in_place() {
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
            .position(|s| s.text == "豪的" && s.word_count == 2)
            .expect("two-word sentence is among the selected paths");
        let original_bounds = sentences[position].bounds.clone();
        let mut pool = rank(&scorer, &config, keys, Context::Start);
        pool.extend(completions(&lattice, &scorer, &config));
        let out = assemble(&sentences, &merge(pool, &lexicon), &lexicon);
        let candidate = &out[position];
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
        let position = sentences
            .iter()
            .position(|s| s.text == "行的" && s.word_count == 2)
            .expect("xing de path is available");
        let out = assemble(&sentences, &[], &lexicon);
        assert!(matches!(out[position].text, TextRef::Owned(_)));
        assert_eq!(out[position].kind, CandidateKind::Sentence);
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
        assert!(matches!(out[position].text, TextRef::Owned(_)));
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
