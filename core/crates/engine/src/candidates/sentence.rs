//! 终点前 K 条路径 → 整句候选（spec §7.3 第 1 条）：文本、覆盖、末词、音节边界（给 preedit）。
//! 这 K 条也是 `SentenceScorer` 的输入集合：重打分的接缝就在 `sentences` 的返回处；接缝签名归
//! ai spec 定，不在按键同步路径上调用（spec §5.3）。
use dict::WordId;

use crate::candidates::evidence::{
    CandidateEvidence, CoverageEvidence, ScoreEvidence, SourceEvidence, SourceTier, StableEvidence,
    compare_evidence,
};
use crate::constants::CORRECTION_BEAM_WIDTH;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::{Lexicon, is_domain, is_user};
use crate::types::{Candidate, CandidateKind, TextRef};

/// 一个音节（或一个占位键）的结束偏移；`raw` 表示来自占位弧。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Bound {
    pub end: usize,
    pub raw: bool,
}

/// 整句的一条弧：词库词（base 或用户词 id）或占位弧的原始字母。上屏时逐段展开（spec §8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Part {
    Word(WordId),
    Raw(String),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Sentence {
    pub text: String,
    pub correction: u8,
    pub score: f32,
    /// 路径上简拼音节边与末尾半音节边的计数：整句候选先按「二者之和为 0」分层（R1），层内按分数降序。
    pub abbrev: u16,
    pub partial: u16,
    /// 路径完整覆盖输入，且每条弧都是词库词的全 Exact 匹配。
    pub all_exact: bool,
    pub key_span: usize,
    /// 整条路径只有一个词库词时是它的 id（候选退化为 `Static`）。
    pub single_word: Option<WordId>,
    /// 全是占位弧（候选是 `Raw`）。
    pub all_raw: bool,
    /// Every raw bound is explicitly marked literal by the owning composition.
    pub literal_raw: bool,
    /// 末弧的词；末弧是占位弧则 `None`。
    pub last_word: Option<WordId>,
    pub word_count: usize,
    pub bounds: Vec<Bound>,
    /// 逐弧的词或原始字母，按从前到后。
    pub parts: Vec<Part>,
}

impl Sentence {
    /// 含简拼或末尾半音节：R1 的第二层。模糊音与纠错不算（spec §7.3 第 1 条）。
    pub fn loose(&self) -> bool {
        self.abbrev > 0 || self.partial > 0
    }
}

/// 在既有终点路径预算内，保留前 `limit` 个文本，并用统一证据选择同文本的路径。
/// 返回顺序仍供 preedit / SentenceScorer 使用；最终候选顺序由装配层决定。
pub fn sentences(
    lattice: &Lattice,
    lexicon: &Lexicon<'_>,
    keys: &[u8],
    limit: usize,
) -> Vec<Sentence> {
    let mut out: Vec<Sentence> = Vec::new();
    #[cfg(feature = "join-competition")]
    let mut protected = None;
    let traces = lattice.best_traces(usize::MAX);
    let converted = traces
        .iter()
        .any(|trace| trace.arcs.iter().all(|arc| arc.word.is_some()));
    for trace in traces {
        let sentence = from_trace(&trace, lexicon, keys);
        // Preserve mixed raw traces for literal fallback commits, but do not let
        // them consume display slots when a fully converted path exists.
        if converted && !sentence.all_raw && sentence.word_count < sentence.parts.len() {
            continue;
        }
        if let Some(existing) = out.iter_mut().find(|s| s.text == sentence.text) {
            if sentence_source(&sentence, lexicon, keys.len(), 0).is_some_and(|new| {
                sentence_source(existing, lexicon, keys.len(), 0)
                    .is_none_or(|old| compare_evidence(&new, &old).is_lt())
            }) {
                *existing = sentence;
            }
            continue;
        }
        #[cfg(feature = "join-competition")]
        if limit > 1 && trace.protected && sentence.all_exact {
            protected = Some(sentence.text.clone());
        }
        out.push(sentence);
    }
    // Keep the search score budget independent of the display tiers.
    out.sort_by(|a, b| {
        a.correction
            .cmp(&b.correction)
            .then_with(|| b.score.total_cmp(&a.score))
            .then_with(|| a.text.cmp(&b.text))
    });
    #[cfg(feature = "join-competition")]
    if let Some(text) = protected
        && let Some(index) = out.iter().position(|s| s.text == text)
        && index >= limit
    {
        out.swap(index, limit - 1);
    }
    let mut counts = [0, 0];
    out.retain(|sentence| {
        let class = usize::from(sentence.correction != 0);
        counts[class] += 1;
        counts[class] <= limit && (class == 0 || counts[class] <= CORRECTION_BEAM_WIDTH)
    });
    out.sort_by_key(|s| (s.all_raw, s.correction, s.loose()));
    out
}

pub(super) fn sentence_source(
    sentence: &Sentence,
    lexicon: &Lexicon<'_>,
    full_span: usize,
    generation: usize,
) -> Option<CandidateEvidence> {
    if !sentence.literal_raw
        && sentence.parts.iter().any(|p| matches!(p, Part::Raw(_)))
        && sentence.parts.iter().any(|p| matches!(p, Part::Word(_)))
    {
        return None;
    }
    let candidate = sentence_candidate(sentence, lexicon);
    let word_id = match candidate.text {
        TextRef::Static { word_id } => Some(word_id),
        TextRef::Owned(_) => None,
    };
    let tier = sentence_tier(sentence, lexicon);
    let coverage = CoverageEvidence::new(
        candidate.key_span,
        sentence.key_span == full_span,
        sentence.all_exact,
        sentence.partial > 0,
        sentence.key_span < full_span,
        !sentence.all_raw && sentence.partial == 0,
    )
    .with_correction(sentence.correction);
    let source = SourceEvidence::new(
        candidate.kind,
        tier,
        tier == SourceTier::User && sentence.all_exact,
    );
    Some(
        CandidateEvidence::new(
            candidate,
            coverage,
            source,
            ScoreEvidence::new(sentence.score, 0.0, 0.0, 0),
            StableEvidence::new(word_id, &sentence.text, generation),
        )
        .with_reading(
            sentence
                .parts
                .iter()
                .map(|part| match part {
                    Part::Word(id) => lexicon.key_of(*id),
                    Part::Raw(_) => None,
                })
                .collect::<Option<Vec<_>>>()
                .unwrap_or_default()
                .into_iter()
                .flatten()
                .collect(),
        ),
    )
}

fn sentence_tier(sentence: &Sentence, lexicon: &Lexicon<'_>) -> SourceTier {
    if sentence.all_raw {
        return SourceTier::Raw;
    }
    // An exact learned alias retains user ownership, but the multi-word path
    // remains an owned Sentence. Its static duplicate competes in the same tier.
    if sentence.word_count >= 2
        && sentence.all_exact
        && matching_user_word(sentence, lexicon).is_some()
    {
        return SourceTier::User;
    }
    if sentence
        .parts
        .iter()
        .any(|part| matches!(part, Part::Word(id) if is_domain(*id)))
    {
        return SourceTier::Domain;
    }
    if sentence
        .parts
        .iter()
        .any(|part| matches!(part, Part::Word(id) if is_user(*id)))
    {
        return SourceTier::User;
    }
    SourceTier::Primary
}

fn sentence_candidate(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Candidate {
    let key_span = u16::try_from(sentence.key_span).unwrap_or(u16::MAX);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if sentence.partial > 0 {
                CandidateKind::Completion
            } else if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        },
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
    lexicon
        .find_user(&key, &sentence.text)
        .filter(|&id| !lexicon.is_personal_expression(id))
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

fn from_trace(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> Sentence {
    let mut text = String::new();
    let mut bounds = Vec::new();
    let mut parts = Vec::new();
    let mut word_count = 0;
    let mut last_word = None;
    for arc in &trace.arcs {
        match arc.word {
            Some(word) => {
                text.push_str(lexicon.text(word).unwrap_or(""));
                word_count += 1;
                last_word = Some(word);
                parts.push(Part::Word(word));
                bounds.extend(arc.bounds.iter().map(|&end| Bound { end, raw: false }));
            }
            None => {
                let raw = String::from_utf8_lossy(keys.get(arc.start..arc.end).unwrap_or(&[]));
                text.push_str(&raw);
                last_word = None;
                parts.push(Part::Raw(raw.into_owned()));
                bounds.push(Bound {
                    end: arc.end,
                    raw: true,
                });
            }
        }
    }
    let single_word = match trace.arcs.as_slice() {
        [only] => only.word,
        _ => None,
    };
    Sentence {
        correction: trace.correction,
        text,
        score: trace.score,
        abbrev: trace.abbrev,
        partial: trace.partial,
        all_exact: trace.arcs.last().is_some_and(|arc| arc.end == keys.len())
            && trace
                .arcs
                .iter()
                .all(|arc| arc.word.is_some() && arc.spelling.is_exact()),
        key_span: trace.arcs.last().map_or(0, |a| a.end),
        single_word,
        literal_raw: false,
        all_raw: trace.arcs.iter().all(|a| a.is_placeholder()),
        last_word,
        word_count,
        bounds,
        parts,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::config::EngineConfig;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use pinyin::InputScheme;

    fn built(base: &Base, scheme: &str, keys: &[u8]) -> Lattice {
        let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        config.correction_enabled = false;
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(base, &config),
            &config,
            keys,
            Context::Start,
        );
        lattice
    }

    fn lex(base: &Base) -> Lexicon<'_> {
        Lexicon::new(&base.dict, None)
    }

    #[test]
    fn tied_sentences_choose_stable_text_before_the_display_limit() {
        for tsv in [
            "先\txian\t10\n西安\txi an\t10\n",
            "西安\txi an\t10\n先\txian\t10\n",
        ] {
            let base = Base::from_dictionary(dict::Dictionary::parse_tsv(tsv).unwrap());
            let lattice = built(&base, "quanpin", b"xian");
            let result = sentences(&lattice, &lex(&base), b"xian", 1);
            assert_eq!(result[0].text, "先");
        }
    }

    #[test]
    fn single_word_sentence_is_static_shaped() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "xiaohe", b"hcde");
        let s = sentences(&lattice, &lex(&base), b"hcde", 3);
        assert_eq!(s[0].text, "好的");
        assert!(s[0].single_word.is_some() && !s[0].all_raw);
        assert_eq!(s[0].key_span, 4);
        assert_eq!(s[0].word_count, 1);
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 2, raw: false }, Bound { end: 4, raw: false }]
        );
        // 按文本去重：好的 只出现一次，其后是 好得 / 好+的 之类
        assert!(s.iter().skip(1).all(|x| x.text != "好的"));
        assert!(s.len() <= 3);
    }

    #[test]
    fn multi_word_sentence_and_last_word() {
        let base = sample_base_with_lm();
        let lattice = built(&base, "quanpin", b"woaibeijing");
        let s = sentences(&lattice, &lex(&base), b"woaibeijing", 3);
        assert_eq!(s[0].text, "我爱北京");
        assert_eq!(s[0].single_word, None);
        assert_eq!(s[0].word_count, 3);
        let beijing = base.dict.entries().find(|e| e.text == "北京").unwrap().id;
        assert_eq!(s[0].last_word, Some(beijing));
        let ends: Vec<usize> = s[0].bounds.iter().map(|b| b.end).collect();
        assert_eq!(ends, vec![2, 4, 7, 11]);
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "quanpin", b"iu");
        let s = sentences(&lattice, &lex(&base), b"iu", 3);
        assert_eq!(s.len(), 1);
        assert_eq!(s[0].text, "iu");
        assert!(s[0].all_raw && s[0].last_word.is_none() && s[0].single_word.is_none());
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 1, raw: true }, Bound { end: 2, raw: true }]
        );
    }

    #[test]
    fn empty_keys_give_no_sentence() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = Lattice::new(Context::Start);
        assert!(sentences(&lattice, &lex(&base), b"", 3).is_empty());
    }

    #[test]
    fn n_best_puts_abbrev_free_sentences_first_then_score() {
        // 简拼惩罚置 0：「大道安的」（中间 d 是简拼）分最高，但含简拼，排到第二层
        let base = sample_base_with_lm();
        let config = EngineConfig {
            abbrev_penalty: 0.0,
            correction_enabled: false,
            ..EngineConfig::new(InputScheme::QuanPin)
        };
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(&base, &config),
            &config,
            b"dadande",
            Context::Start,
        );
        let s = sentences(&lattice, &lex(&base), b"dadande", 3);
        let texts: Vec<&str> = s.iter().map(|x| x.text.as_str()).collect();
        // The bounded history keeps the higher-scoring natural "大胆的" path visible.
        assert_eq!(texts, ["大胆的", "大胆得", "大道安的"]);
        assert_eq!(s.iter().map(|x| x.abbrev).collect::<Vec<_>>(), [0, 0, 1]);
        assert_eq!(
            s.iter().map(|x| x.loose()).collect::<Vec<_>>(),
            [false, false, true]
        );
        assert!(s[2].score > s[0].score && s[0].score >= s[1].score);
    }

    #[test]
    fn fuzzy_sentences_share_the_first_tier_and_compete_on_score() {
        // R1：模糊音句不因 exact_keys 少而掉层；「中国」（z→zh）分数高于全精确的「总国」
        let base = sample_base_with_lm();
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.set("fuzzy_z_zh", "1").unwrap();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(&base, &config),
            &config,
            b"zongguo",
            Context::Start,
        );
        let s = sentences(&lattice, &lex(&base), b"zongguo", 3);
        assert_eq!(s[0].text, "中国");
        assert!(!s[0].loose());
    }

    #[test]
    fn non_exact_sentence_never_adopts_user_identity() {
        let base = sample_base_with_lm();
        let plain = EngineConfig::new(InputScheme::QuanPin);
        let cases = [
            (plain.clone(), b"woaibeijing".as_slice(), "我爱北京", true),
            (plain.clone(), b"woaibj".as_slice(), "我爱北京", false),
            (plain.clone(), b"xia".as_slice(), "先", false),
            (plain.clone(), b"iu".as_slice(), "iu", false),
        ];
        for (config, keys, target, expected) in cases {
            let lattice = {
                let mut lattice = Lattice::new(Context::Start);
                lattice.rebuild(
                    &Scorer::for_base(&base, &config),
                    &config,
                    keys,
                    Context::Start,
                );
                lattice
            };
            let found = sentences(&lattice, &lex(&base), keys, 20)
                .into_iter()
                .find(|s| s.text == target)
                .unwrap();
            assert_eq!(found.all_exact, expected, "{target} for {keys:?}");
        }

        let mut fuzzy = plain.clone();
        fuzzy.set("fuzzy_z_zh", "1").unwrap();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(&base, &fuzzy),
            &fuzzy,
            b"zongguo",
            Context::Start,
        );
        let chinese = sentences(&lattice, &lex(&base), b"zongguo", 20)
            .into_iter()
            .find(|s| s.text == "中国")
            .unwrap();
        assert!(!chinese.all_exact);

        let mut corrected = plain;
        corrected.correction_enabled = true;
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(&base, &corrected),
            &corrected,
            b"nigao",
            Context::Start,
        );
        let hello = sentences(&lattice, &lex(&base), b"nigao", 20)
            .into_iter()
            .find(|s| s.text == "你好")
            .unwrap();
        assert!(!hello.all_exact);
    }
}
