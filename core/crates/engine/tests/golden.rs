//! 样例词库（可选样例语言模型）上的端到端黄金用例（spec §11.1）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::{sample_base_with_lm, sample_dictionary};
use engine::{
    Base, CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, PreeditKind,
    PreeditSegment, TextRef,
};

fn engine(scheme: &str) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    config.correction_enabled = false;
    Engine::new(Base::from_dictionary(sample_dictionary()), config)
}

fn engine_lm(scheme: &str) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    config.correction_enabled = false;
    Engine::new(sample_base_with_lm(), config)
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts<'a>(engine: &'a Engine, frame: &'a Frame) -> Vec<&'a str> {
    frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect()
}

fn preedit(frame: &Frame) -> Vec<(&str, PreeditKind)> {
    frame
        .preedit
        .iter()
        .map(|s| (s.text.as_str(), s.kind))
        .collect()
}

#[test]
fn xiaohe_hcde_gives_haode() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hcde");
    // 有界多历史让另一条完整组合路径进入现有句子通道；K=4 后前缀词从第 5 项开始。
    assert_eq!(
        texts(&engine, &frame),
        ["好的", "好得", "号的", "好地", "好", "号", "豪", "浩", "耗"]
    );
    assert_eq!(frame.candidates[0].key_span, 4);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(frame.candidates[2].kind, CandidateKind::Sentence);
    assert!(matches!(frame.candidates[0].text, TextRef::Static { .. }));
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
    );
    assert!(!frame.has_more && !frame.truncated && frame.commit.is_none());
}

#[test]
fn quanpin_nihao() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nihao");
    assert_eq!(
        texts(&engine, &frame),
        ["你好", "你号", "你豪", "你浩", "你", "泥"]
    );
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("ni", PreeditKind::Pending), ("hao", PreeditKind::Pending)]
    );
}

#[test]
fn quanpin_xian_exact_word_precedes_character() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xian");
    assert_eq!(
        texts(&engine, &frame),
        ["西安", "先", "线", "想", "西", "行"]
    );
    let xian = &frame.candidates[0];
    assert_eq!(xian.key_span, 4);
    assert_eq!(xian.kind, CandidateKind::Word);
}

#[test]
fn apostrophe_forces_the_split() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xi'an");
    assert_eq!(texts(&engine, &frame)[0], "西安");
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("xi'", PreeditKind::Pending), ("an", PreeditKind::Pending)]
    );
}

#[test]
fn apostrophe_between_words_stays_with_the_previous_syllable() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "wo'ai");
    assert_eq!(texts(&engine, &frame)[0], "我爱");
    assert_eq!(
        preedit(&frame),
        [("wo'", PreeditKind::Pending), ("ai", PreeditKind::Pending)]
    );
}

#[test]
fn backspace_keeps_partial_matches() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(texts(&engine, &frame)[0], "好的");
    assert_eq!(frame.candidates[0].key_span, 3);
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("d", PreeditKind::Pending)]
    );
}

#[test]
fn single_syllable_candidates_are_chars_and_paging_matches() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert!(
        frame
            .candidates
            .iter()
            .all(|c| c.kind == CandidateKind::Char)
    );
    assert_eq!(engine.candidates(1, 2), frame.candidates[1..3].to_vec());
    assert!(engine.candidates(10, 5).is_empty());
}

#[test]
fn unreadable_keys_become_a_raw_candidate() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "iu");
    assert_eq!(texts(&engine, &frame), ["iu"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Raw);
    // 词图对每个不可解释的按键各起一条占位弧（lattice::arcs::placeholder，每条恰好一键），
    // sentence::Bound 逐弧记录，build_preedit 逐 bound 出段：连续 Raw 键当前不合并成一段。
    assert_eq!(
        frame.preedit,
        vec![
            PreeditSegment {
                text: "i".into(),
                kind: PreeditKind::Raw
            },
            PreeditSegment {
                text: "u".into(),
                kind: PreeditKind::Raw
            }
        ]
    );
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("iu"));
    assert!(engine.predictions(3).is_empty());
}

#[test]
fn language_model_flips_woxian() {
    let mut with = engine_lm("quanpin");
    let frame = type_keys(&mut with, "woxian");
    assert_eq!(texts(&with, &frame)[0], "我线");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert_eq!(frame.candidates[0].key_span, 6);
    assert!(matches!(frame.candidates[0].text, TextRef::Owned(_)));
    let mut without = engine("quanpin");
    let frame = type_keys(&mut without, "woxian");
    assert_eq!(texts(&without, &frame)[0], "我先");
}

#[test]
fn sentence_woaibeijing_and_preedit_follows_best_path() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "woaibeijing");
    assert_eq!(texts(&engine, &frame)[0], "我爱北京");
    assert_eq!(
        preedit(&frame),
        [
            ("wo", PreeditKind::Pending),
            ("ai", PreeditKind::Pending),
            ("bei", PreeditKind::Pending),
            ("jing", PreeditKind::Pending)
        ]
    );
    // 其后保留其余有效整句；Raw＋Word 路径已被过滤，再往后是前缀词「我」。
    let first_word = frame
        .candidates
        .iter()
        .position(|c| c.kind != CandidateKind::Sentence)
        .unwrap();
    assert!((1..=3).contains(&first_word), "{first_word}");
    assert_eq!(texts(&engine, &frame)[first_word], "我");
}

#[test]
fn partial_commit_then_space_commits_whole_text() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    let frame = engine.handle(KeyEvent::Select(4)); // 你（K=4 后 `nihao` 的候选是 你好 / 你号 / 你豪 / 你浩 / 你 / 泥）
    assert!(frame.commit.is_none());
    assert_eq!(engine.segment_count(), 1);
    assert_eq!(engine.keys(), b"hao");
    assert_eq!(
        preedit(&frame),
        [
            ("你", PreeditKind::Committed),
            ("hao", PreeditKind::Pending)
        ]
    );
    // 精确层 5 个 hao 同音字之后是简拼层：h 作声母简拼命中「行」的 hang 读音（跟
    // `quanpin_xian_exact_tier_first` 里 x 简拼命中「行」的 xing 读音是同一机制，见
    // candidates/prefix.rs 的 `exact_tier_precedes_abbreviated_matches`）。
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗", "行"]);
    assert_eq!(frame.candidates[0].key_span, 3);
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
    assert_eq!(engine.segment_count(), 0);
}

#[test]
fn backspace_restores_the_segment() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(4)); // 你（K=4 后 `nihao` 的候选是 你好 / 你号 / 你豪 / 你浩 / 你 / 泥）
    for _ in 0..3 {
        engine.handle(KeyEvent::Backspace);
    }
    assert!(engine.keys().is_empty() && engine.segment_count() == 1);
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"ni");
    assert_eq!(engine.segment_count(), 0);
    assert_eq!(preedit(&frame), [("ni", PreeditKind::Pending)]);
    assert_eq!(texts(&engine, &frame)[0], "你");
    let frame = engine.handle(KeyEvent::Backspace);
    let frame2 = engine.handle(KeyEvent::Backspace);
    assert_eq!(frame.preedit.len(), 1);
    assert!(frame2.preedit.is_empty() && frame2.commit.is_none());
}

#[test]
fn enter_commits_segments_plus_raw_keys() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(4)); // 你（K=4 后 `nihao` 的候选是 你好 / 你号 / 你豪 / 你浩 / 你 / 泥）
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("你hao"));
    assert!(engine.keys().is_empty() && engine.segment_count() == 0);
    assert!(engine.predictions(3).is_empty());
    assert!(engine.handle(KeyEvent::Enter).commit.is_none());
}

#[test]
fn predictions_follow_last_commit_escape_keeps_it_reset_clears_it() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "wo");
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("我"));
    let top3 = engine.predictions(3);
    let predicted: Vec<&str> = top3.iter().map(|c| engine.resolve(&c.text)).collect();
    assert_eq!(predicted, ["线", "是", "爱"]);
    assert!(engine.predictions(3).iter().all(|c| c.key_span == 0));
    // 上下文延续到下一次合成：我→爱 命中 bigram
    let frame = type_keys(&mut engine, "ai");
    assert_eq!(texts(&engine, &frame)[0], "爱");
    engine.handle(KeyEvent::Escape);
    assert!(engine.keys().is_empty());
    assert_eq!(engine.predictions(1).len(), 1);
    engine.reset();
    assert!(engine.predictions(1).is_empty());
}

#[test]
fn select_out_of_range_and_space_without_candidates_echo() {
    let mut engine = engine("xiaohe");
    let before = type_keys(&mut engine, "hc");
    assert_eq!(engine.handle(KeyEvent::Select(50)), before);
    engine.handle(KeyEvent::Escape);
    let empty = engine.handle(KeyEvent::Space);
    assert_eq!(empty, Frame::default());
}

#[test]
fn no_language_model_still_converts_sentences() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "woshizhongguo");
    assert_eq!(texts(&engine, &frame)[0], "我是中国");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert!(engine.predictions(3).is_empty());
}

fn engine_lm_tuned(scheme: &str, tunes: &[(&str, &str)]) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    for (name, value) in tunes {
        config.set(name, value).unwrap();
    }
    Engine::new(sample_base_with_lm(), config)
}

#[test]
fn dadande_middle_abbreviation_does_not_steal_full_pinyin() {
    // 大道(da d) 安 的 的 bigram 链比 大胆 的 高 0.3，但中间的 d 是简拼：扣默认简拼惩罚（-3.5）后全拼整句仍居首。
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(texts(&engine, &frame)[0], "大胆的");
    assert_eq!(
        preedit(&frame),
        [
            ("da", PreeditKind::Pending),
            ("dan", PreeditKind::Pending),
            ("de", PreeditKind::Pending)
        ]
    );
    assert_eq!(&texts(&engine, &frame)[..2], ["大胆的", "大胆得"]);
}

#[test]
fn sentence_n_best_all_listed_exact_first() {
    // 简拼惩罚置 0：「大道安的」分数最高但含简拼；有界多历史保留新的全精确「大胆的」
    // 路径，并继续经现有句子通道排序。
    let mut engine = engine_lm_tuned("quanpin", &[("abbrev_penalty", "0")]);
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(
        &texts(&engine, &frame)[..3],
        ["大胆的", "大胆得", "大道安的"]
    );
    assert!(
        frame.candidates[..3]
            .iter()
            .all(|c| c.kind == CandidateKind::Sentence && c.key_span == 7)
    );
    assert_eq!(frame.candidates[3].kind, CandidateKind::Sentence);
}

#[test]
fn sentence_budget_keeps_a_fourth_distinct_path() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "woxian");
    assert!(
        frame.candidates[..4]
            .iter()
            .all(|c| c.kind == CandidateKind::Sentence && c.key_span == 6),
        "{:?}",
        texts(&engine, &frame)
    );
}

#[test]
fn selecting_a_later_sentence_remembers_its_own_last_word() {
    // 与 sentence_n_best_all_listed_exact_first 同一情形：第 3 条整句「大道安的」末词是「的」，
    // 固定件里只有「的」有后继（的→大道），首条「大胆得」的末词「得」没有
    let mut engine = engine_lm_tuned("quanpin", &[("abbrev_penalty", "0")]);
    let frame = type_keys(&mut engine, "dadande");
    assert_eq!(texts(&engine, &frame)[2], "大道安的");
    let frame = engine.handle(KeyEvent::Select(2));
    assert_eq!(frame.commit.as_deref(), Some("大道安的"));
    let predictions = engine.predictions(3);
    let predicted: Vec<&str> = predictions
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect();
    assert_eq!(predicted, ["大道"]);
}

#[test]
fn fuzzy_z_zh_lets_zi_reach_zhi_words() {
    let mut plain = engine_lm("quanpin");
    let frame = type_keys(&mut plain, "zi");
    let zhi = |engine: &Engine, frame: &Frame| {
        frame
            .candidates
            .iter()
            .find(|c| engine.resolve(&c.text) == "知")
            .map(|c| c.key_span)
    };
    // 不开模糊音：「知」只能经 z 简拼覆盖 1 键
    assert_eq!(zhi(&plain, &frame), Some(1));
    let mut fuzzy = engine_lm_tuned("quanpin", &[("fuzzy_z_zh", "1")]);
    let frame = type_keys(&mut fuzzy, "zi");
    assert_eq!(texts(&fuzzy, &frame)[0], "知");
    assert_eq!(zhi(&fuzzy, &frame), Some(2));
}

#[test]
fn fuzzy_z_zh_exact_reading_precedes_fuzzy_sentence() {
    // 固定件有「总 zong」：zongguo 既能全精确读成「总国」，也能经 z→zh 模糊读成「中国」。
    // 不开模糊音时「中国」不在整句层
    let mut plain = engine_lm("quanpin");
    let frame = type_keys(&mut plain, "zongguo");
    assert!(!sentence_tier(&plain, &frame).contains(&"中国"));
    let mut fuzzy = engine_lm_tuned("quanpin", &[("fuzzy_z_zh", "1")]);
    let frame = type_keys(&mut fuzzy, "zongguo");
    let tier = sentence_tier(&fuzzy, &frame);
    // Exact reading evidence outranks a fuzzy-reading rival, regardless of sentence score.
    assert_eq!(tier[0], "总国", "{tier:?}");
}

#[test]
fn one_neighbor_key_typo_still_converts() {
    // 纠错默认关，这里显式打开；错键在声母位（b→v）。vei 不是合法音节，没有全精确的竞争句
    let (typed, expected) = ("woaiveijing", "我爱北京");
    let mut engine = engine_lm_tuned("quanpin", &[("correction_enabled", "1")]);
    let frame = type_keys(&mut engine, typed);
    assert_eq!(texts(&engine, &frame)[0], expected);
    assert_eq!(usize::from(frame.candidates[0].key_span), typed.len());
    let mut off = engine_lm("quanpin");
    let frame = type_keys(&mut off, typed);
    assert_ne!(texts(&off, &frame)[0], expected);
}

#[test]
fn one_neighbor_key_typo_exact_reading_precedes_corrected_sentence() {
    // 固定件有「高 gao」：nigao 既能全精确读成「你高」，也能经 g→h 纠错读成「你好」
    let mut off = engine_lm("quanpin");
    let frame = type_keys(&mut off, "nigao");
    assert_ne!(texts(&off, &frame)[0], "你好");
    assert!(!sentence_tier(&off, &frame).contains(&"你好"));
    let mut engine = engine_lm_tuned("quanpin", &[("correction_enabled", "1")]);
    let frame = type_keys(&mut engine, "nigao");
    let tier = sentence_tier(&engine, &frame);
    // Exact reading evidence outranks a corrected-reading rival, regardless of sentence score.
    assert_eq!(tier[0], "你高", "{tier:?}");
    assert!(tier.contains(&"你高"), "{tier:?}");
}

/// 整句层：首帧开头覆盖全部剩余键的候选，至多 K=4 条（2026-11-09 终点预算修订）。
fn sentence_tier<'a>(engine: &'a Engine, frame: &'a Frame) -> Vec<&'a str> {
    let span = engine.keys().len();
    frame
        .candidates
        .iter()
        .take_while(|c| usize::from(c.key_span) == span && c.kind != CandidateKind::Completion)
        .take(4)
        .map(|c| engine.resolve(&c.text))
        .collect()
}

#[test]
fn zhonghuarenmin_offers_the_completion_and_commits_it() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "zhonghuarenmin");
    assert_eq!(texts(&engine, &frame)[0], "中华人民");
    let (index, completion) = frame
        .candidates
        .iter()
        .enumerate()
        .find(|(_, c)| c.kind == CandidateKind::Completion)
        .unwrap();
    assert_eq!(engine.resolve(&completion.text), "中华人民共和国");
    assert_eq!(completion.key_span, 14);
    // R2（spec §7.3，2026-09-24 修订（分期 4））：补全并入前缀归并，紧跟同覆盖键数的完整候选
    // （这里是整句）之后，进首页
    let same_span = frame
        .candidates
        .iter()
        .take_while(|c| usize::from(c.key_span) == 14 && c.kind != CandidateKind::Completion)
        .count();
    assert_eq!(index, same_span);
    assert!(index < 64);
    assert!(
        frame.candidates[..index]
            .iter()
            .all(|c| c.kind != CandidateKind::Completion)
    );
    let frame = engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()));
    assert_eq!(frame.commit.as_deref(), Some("中华人民共和国"));
    assert!(engine.keys().is_empty() && engine.segment_count() == 0);
}

#[test]
fn completion_commits_after_a_partial_segment() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "wozhonghua");
    let frame = engine.handle(KeyEvent::Select(
        u32::try_from(frame_index(&engine, "我").unwrap()).unwrap(),
    ));
    assert_eq!(engine.keys(), b"zhonghua");
    let index = frame
        .candidates
        .iter()
        .position(|c| c.kind == CandidateKind::Completion)
        .unwrap();
    let frame = engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()));
    assert_eq!(frame.commit.as_deref(), Some("我中华人民共和国"));
}

fn frame_index(engine: &Engine, text: &str) -> Option<usize> {
    engine
        .candidates(0, 64)
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
}
