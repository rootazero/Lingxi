//! 学习层的属性测试（spec §11.1 分期 4）：TSV 往返、落盘再打开等价、容量上限、热度衰减单调。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{Commit, CommittedSegment, JoinedWord, Learner, SENTENCE_START, SegmentSource};
use learning::counts::decay;
use learning::ngram::Ngram;
use learning::tables::Tables;
use learning::tsv::read::load;
use learning::tsv::write::{render, write_all};
use learning::tsv::{CountRow, NgramRow, Rows, WordRow};
use learning::{FileLearner, LearnerConfig, LoadReport};
use proptest::prelude::*;

/// 合法文本：不含空格、制表符、换行（汉字区段与小写字母）。
fn text() -> impl Strategy<Value = String> {
    "[a-z\u{4e00}-\u{4e0f}]{1,4}"
}

/// 音节 id 0..400 都在静态音节表内（表长 414）。
fn syllables() -> impl Strategy<Value = Vec<u16>> {
    prop::collection::vec(0u16..400, 1..=8)
}

fn rows() -> impl Strategy<Value = Rows> {
    let word = (syllables(), text(), any::<u32>()).prop_map(|(syllables, text, tick)| WordRow {
        syllables,
        text,
        tick,
    });
    let count = (text(), 0f32..1.0e6, any::<u32>()).prop_map(|(text, heat, last_tick)| CountRow {
        text,
        heat,
        last_tick,
    });
    // 前文首位以一定概率取句首记号 `<s>`：`rows()` 原本生成不了它（`text()` 出不了 `<`），
    // `tsv_round_trips` 因此覆盖不到 `<s>` 行
    let ngram = (
        prop::collection::vec(text(), 1..=2),
        text(),
        1u32..1000,
        any::<bool>(),
    )
        .prop_map(|(mut context, word, count, starts_sentence)| {
            if starts_sentence {
                context[0] = SENTENCE_START.to_string();
            }
            NgramRow {
                context,
                word,
                count,
            }
        });
    (
        any::<u32>(),
        prop::collection::vec(word, 0..8),
        prop::collection::vec(count, 0..8),
        prop::collection::vec(ngram, 0..8),
    )
        .prop_map(|(tick, words, counts, ngrams)| Rows {
            preferences: Vec::new(),
            expressions: Vec::new(),
            tick,
            words,
            counts,
            ngrams,
            ..Rows::default()
        })
}

const VOCAB: [&str; 6] = ["我", "爱", "北京", "你好", "得", "豪的"];

fn segment() -> impl Strategy<Value = CommittedSegment> {
    (0..VOCAB.len(), any::<bool>(), 0u8..4).prop_map(|(i, selected, source)| CommittedSegment {
        text: VOCAB[i].to_string(),
        syllables: Vec::new(),
        source: match source {
            0 => SegmentSource::Raw,
            1 => SegmentSource::Sentence,
            2 => SegmentSource::Completion,
            _ => SegmentSource::Static(0),
        },
        selected,
    })
}

fn commit() -> impl Strategy<Value = Commit> {
    let joined = (
        0..VOCAB.len(),
        prop::collection::vec(0u16..400, 1..=4),
        any::<bool>(),
    )
        .prop_map(|(i, syllables, exists)| JoinedWord {
            text: VOCAB[i].to_string(),
            syllables,
            exists,
        });
    (
        prop::collection::vec(segment(), 0..4),
        prop::option::of(0..VOCAB.len()),
        prop::option::of(joined),
    )
        .prop_map(|(segments, context, joined)| Commit {
            segments,
            context: context.map(|i| VOCAB[i].to_string()),
            confirmed: None,
            joined,
        })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn tsv_round_trips(rows in rows()) {
        let dir = tempfile::tempdir().unwrap();
        let rendered = render(&rows);
        prop_assert_eq!(rendered.dropped, 0);
        write_all(dir.path(), &rendered).unwrap();
        let (loaded, report) = load(dir.path());
        prop_assert_eq!(report, LoadReport::default());
        prop_assert_eq!(loaded, rows);
    }

    #[test]
    fn learner_state_survives_persist_and_reopen(commits in prop::collection::vec(commit(), 0..24)) {
        let dir = tempfile::tempdir().unwrap();
        let config = LearnerConfig::default();
        let mut learner = FileLearner::open(dir.path(), config);
        for commit in &commits {
            learner.on_commit(commit);
        }
        learner.persist().unwrap();
        // 引擎在合成为空时会执行推迟的重建；对齐到这一步再比较用户词典
        learner.rebuild_if_pending();
        let reopened = FileLearner::open(dir.path(), config);
        prop_assert_eq!(reopened.table_sizes(), learner.table_sizes());
        prop_assert_eq!(reopened.tick(), learner.tick());
        // 前文取值含句首记号 `<s>`（context 为 None 的上屏以它起链）
        for a in VOCAB.iter().copied().chain([SENTENCE_START]) {
            prop_assert_eq!(reopened.weight(a), learner.weight(a));
            for b in VOCAB {
                prop_assert_eq!(reopened.personal_log_prob(&[a], b), learner.personal_log_prob(&[a], b));
            }
        }
        for joined in commits.iter().filter_map(|commit| commit.joined.as_ref()) {
            let visible = |l: &FileLearner| {
                l.user_words().and_then(|view| view.find(&joined.syllables, &joined.text)).is_some()
            };
            prop_assert_eq!(visible(&reopened), visible(&learner));
        }
    }

    #[test]
    fn capacity_is_never_exceeded(commits in prop::collection::vec(commit(), 0..40)) {
        let config = LearnerConfig {
            max_counts: 3,
            max_user_words: 2,
            max_transitions: 4,
            ..LearnerConfig::default()
        };
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), config);
        for commit in &commits {
            learner.on_commit(commit);
            let sizes = learner.table_sizes();
            prop_assert!(sizes.counts <= 3 && sizes.user_words <= 2 && sizes.ngrams <= 4, "{sizes:?}");
        }
    }

    #[test]
    fn ngram_eviction_is_deterministic_and_preserves_counts(
        counts in prop::collection::vec(1u32..100, 0..700),
        total_cap in 0usize..800,
        trigram_cap in 0usize..800,
    ) {
        let mut forward = Ngram::default();
        let mut reverse = Ngram::default();
        let add = |n: &mut Ngram, key: usize| {
            n.add_bigram((key % 8) as u32, key as u32, counts[key]);
            n.add_trigram(0, (key % 8) as u32, key as u32, counts[key]);
        };
        for key in 0..counts.len() { add(&mut forward, key); }
        for key in (0..counts.len()).rev() { add(&mut reverse, key); }
        prop_assert_eq!(forward.evict_over(total_cap, trigram_cap), reverse.evict_over(total_cap, trigram_cap));
        prop_assert!(forward.len() <= total_cap);
        prop_assert!(forward.trigrams().count() <= trigram_cap.min(total_cap));
        for (key, &count) in counts.iter().enumerate() {
            let bigram = forward.bigram((key % 8) as u32, key as u32);
            let trigram = forward.trigram(0, (key % 8) as u32, key as u32);
            prop_assert!(bigram == 0 || bigram == count);
            prop_assert!(trigram == 0 || trigram == count);
            prop_assert_eq!(bigram, reverse.bigram((key % 8) as u32, key as u32));
            prop_assert_eq!(trigram, reverse.trigram(0, (key % 8) as u32, key as u32));
        }
        let config = LearnerConfig { max_transitions: total_cap, max_trigrams: trigram_cap, ..LearnerConfig::default() };
        let rows = Rows {
            ngrams: counts.iter().enumerate().flat_map(|(key, &count)| {
                [vec!["前".into()], vec!["前".into(), "词".into()]].map(|context| NgramRow {
                    context, word: format!("词{key}"), count,
                })
            }).collect(),
            ..Rows::default()
        };
        let (first, first_dropped) = Tables::from_rows(rows.clone(), &config);
        let (second, second_dropped) = Tables::from_rows(rows, &config);
        prop_assert_eq!(first_dropped, second_dropped);
        prop_assert_eq!(render(&first.to_rows()).ngram, render(&second.to_rows()).ngram);
        prop_assert_eq!(first_dropped as usize + first.sizes().ngrams, counts.len() * 2);
        prop_assert!(first.to_rows().ngrams.iter().filter(|row| row.context.len() == 2).count() <= trigram_cap.min(total_cap));
    }

    #[test]
    fn heat_decay_is_monotone_in_age(heat in 0f32..1.0e6, last in 0u32..10_000, a in 0u32..10_000, b in 0u32..10_000) {
        let (t1, t2) = (last + a.min(b), last + a.max(b));
        let early = decay(heat, last, t1, 200.0);
        let late = decay(heat, last, t2, 200.0);
        prop_assert!(late <= early && early <= heat);
        prop_assert!(late >= 0.0);
    }

    #[test]
    fn heat_survives_write_and_read_bit_for_bit(
        heat in prop::sample::select(vec![
            0.0f32, 0.1, 1.0 / 3.0, 2.5, 65.999_97, 1.234_567_9e5, f32::MIN_POSITIVE, 999_999.06,
        ]),
        last_tick in any::<u32>(),
        tick in any::<u32>(),
    ) {
        let rows = Rows {
            preferences: Vec::new(),
            expressions: Vec::new(),
            tick,
            words: Vec::new(),
            counts: vec![CountRow {
                text: "豪的".to_string(),
                heat,
                last_tick,
            }],
            ngrams: Vec::new(),
            ..Rows::default()
        };
        let dir = tempfile::tempdir().unwrap();
        let rendered = render(&rows);
        prop_assert_eq!(rendered.dropped, 0);
        write_all(dir.path(), &rendered).unwrap();
        let (loaded, report) = load(dir.path());
        prop_assert_eq!(report, LoadReport::default());
        prop_assert_eq!(loaded.counts.len(), 1);
        // bit-for-bit：不是近似相等
        prop_assert_eq!(loaded.counts[0].heat.to_bits(), heat.to_bits());
    }
}
