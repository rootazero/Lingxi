//! Auxiliary-code contracts through the real engine and an original, in-memory lexicon.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    AuxiliaryConfig, AuxiliaryError, AuxiliaryIndex, AuxiliaryWordRule, Base, Dictionary, Engine,
    EngineConfig, Frame, InputScheme, KeyEvent,
};

const TABLE: &str = "星\tns\n行\tss\n型\ths\n醒\tssq\n河\tds\n星河\tnd\n";

fn engine(scheme: InputScheme) -> Engine {
    let dict = Dictionary::parse_tsv("星河\txing he\t10000\n星\txing\t9000\n行\txing\t8000\n型\txing\t7000\n醒\txing\t6000\n河\the\t5000\n").unwrap();
    let mut engine = Engine::new(Base::from_dictionary(dict), EngineConfig::new(scheme));
    engine.set_auxiliary_index(Some(
        AuxiliaryIndex::parse(TABLE, AuxiliaryWordRule::None).unwrap(),
    ));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    engine
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    keys.bytes().fold(Frame::default(), |_, key| {
        engine.handle(KeyEvent::Char(key))
    })
}

fn texts(engine: &Engine, frame: &Frame) -> Vec<String> {
    frame
        .candidates
        .iter()
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .collect()
}

#[test]
fn auxiliary_filters_the_selection_index_space_without_changing_raw_keys() {
    let mut engine = engine(InputScheme::QuanPin);
    let baseline = type_keys(&mut engine, "xing");
    let original = texts(&engine, &baseline);
    let entered = type_keys(&mut engine, ";");
    assert_eq!(texts(&engine, &entered), original);
    assert!(engine.auxiliary_snapshot().active);
    assert!(engine.l2_request_pinyin().is_none());
    let filtered = type_keys(&mut engine, "s");
    assert_eq!(texts(&engine, &filtered), ["行", "醒"]);
    assert_eq!(engine.keys(), b"xing");
    assert!(
        filtered
            .candidates
            .iter()
            .all(|candidate| candidate.key_span == 4)
    );
    assert_eq!(engine.auxiliary_annotation("行").as_deref(), Some("ss"));
    let paged = engine.candidates(1, 1);
    assert_eq!(engine.resolve(&paged[0].text), "醒");
    let selected = engine.handle(KeyEvent::Select(1));
    assert_eq!(selected.commit.as_deref(), Some("醒"));
    assert!(!engine.auxiliary_snapshot().active);
}

#[test]
fn backspace_escape_enter_and_no_match_preserve_the_underlying_composition() {
    let mut engine = engine(InputScheme::QuanPin);
    let baseline = type_keys(&mut engine, "xing");
    let original = texts(&engine, &baseline);
    let no_match = type_keys(&mut engine, ";zz");
    assert!(no_match.candidates.is_empty());
    assert!(engine.handle(KeyEvent::Space).commit.is_none());
    engine.handle(KeyEvent::Backspace);
    let empty = engine.handle(KeyEvent::Backspace);
    assert!(engine.auxiliary_snapshot().active);
    assert_eq!(texts(&engine, &empty), original);
    engine.handle(KeyEvent::Escape);
    assert!(!engine.auxiliary_snapshot().active);
    assert_eq!(engine.keys(), b"xing");
    type_keys(&mut engine, ";s");
    assert_eq!(
        engine.handle(KeyEvent::Enter).commit.as_deref(),
        Some("xing")
    );
}

#[test]
fn reapplying_the_same_configuration_is_a_true_noop() {
    let mut engine = engine(InputScheme::QuanPin);
    type_keys(&mut engine, "xing;s");
    let before = engine.auxiliary_snapshot();
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    assert_eq!(engine.auxiliary_snapshot(), before);
}

#[test]
fn partial_selection_exits_auxiliary_before_the_remaining_pinyin_is_selected() {
    let mut engine = engine(InputScheme::QuanPin);
    let filtered = type_keys(&mut engine, "xinghe;n");
    let index = filtered
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "星")
        .unwrap();
    assert!(
        engine
            .handle(KeyEvent::Select(index as u32))
            .commit
            .is_none()
    );
    assert_eq!(engine.keys(), b"he");
    assert!(!engine.auxiliary_snapshot().active);
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("星河")
    );
}

#[test]
fn semicolon_completes_the_syllable_before_it_can_open_auxiliary() {
    // Generalizes the original Microsoft-only case: every registered table that spells `ing` with
    // `;` must consume it as a syllable key first and only treat the next `;` as the trigger.
    let mut covered = 0;
    for builtin in pinyin::BuiltinDoublePinyin::ALL {
        let scheme = pinyin::DoublePinyinScheme::builtin(builtin).unwrap();
        let keys = scheme.encode(engine::syllable_id("xing").unwrap()).unwrap();
        if !keys.contains(&b';') {
            continue;
        }
        covered += 1;

        let mut engine = engine(InputScheme::DoublePinyin(scheme));
        for key in keys {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(engine.keys(), &keys, "{builtin:?}: raw bytes keep `;`");
        assert_eq!(engine.display_pinyin(), "xing", "{builtin:?}");
        assert!(!engine.auxiliary_snapshot().active, "{builtin:?}");

        engine.handle(KeyEvent::Char(b';'));
        assert!(engine.auxiliary_snapshot().active, "{builtin:?}");
        assert_eq!(
            engine.keys(),
            &keys,
            "{builtin:?}: the trigger is not part of the span"
        );

        let filtered = type_keys(&mut engine, "ns");
        assert_eq!(texts(&engine, &filtered), ["星"], "{builtin:?}");
        assert_eq!(filtered.candidates[0].key_span, 2, "{builtin:?}");
        assert_eq!(
            engine.keys(),
            &keys,
            "{builtin:?}: auxiliary codes stay out of the raw keys"
        );
    }
    assert_eq!(
        covered, 3,
        "microsoft, sogou and ziguang spell `ing` with `;`"
    );
}

#[test]
fn all_builtin_double_pinyin_schemes_keep_auxiliary_codes_out_of_the_raw_span() {
    for builtin in pinyin::BuiltinDoublePinyin::ALL {
        let scheme = pinyin::DoublePinyinScheme::builtin(builtin).unwrap();
        let keys = scheme.encode(engine::syllable_id("xing").unwrap()).unwrap();
        let mut engine = engine(InputScheme::DoublePinyin(scheme));
        for key in keys {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(engine.display_pinyin(), "xing", "{builtin:?}");
        assert!(engine.can_accept_input_key(b';'), "{builtin:?}");
        let filtered = type_keys(&mut engine, ";ns");
        assert_eq!(texts(&engine, &filtered), ["星"], "{builtin:?}");
        assert_eq!(filtered.candidates[0].key_span, 2, "{builtin:?}");
        assert_eq!(engine.keys(), keys, "{builtin:?}");
        assert_eq!(engine.handle(KeyEvent::Space).commit.as_deref(), Some("星"));
    }
}

#[test]
fn switching_scheme_table_and_focus_reset_clears_auxiliary_state() {
    let mut engine = engine(InputScheme::QuanPin);
    type_keys(&mut engine, "xing;s");
    engine.set_scheme(InputScheme::by_name("xiaohe").unwrap());
    assert!(!engine.auxiliary_snapshot().active);
    engine.set_scheme(InputScheme::QuanPin);
    engine.reset();
    type_keys(&mut engine, "xing;s");
    engine.set_auxiliary_index(None);
    assert!(!engine.auxiliary_snapshot().active);
    assert!(!engine.auxiliary_snapshot().available);
    engine.set_auxiliary_index(Some(
        AuxiliaryIndex::parse(TABLE, AuxiliaryWordRule::None).unwrap(),
    ));
    type_keys(&mut engine, ";s");
    assert!(engine.auxiliary_snapshot().active);
    engine.reset();
    assert!(!engine.auxiliary_snapshot().active);
    assert!(engine.keys().is_empty());
}

#[test]
fn derivation_requires_every_scalar_to_be_a_covered_han_character() {
    let input = "一\th\n二\ts\n三\tp\n𠀀\tn\n";
    for rule in [AuxiliaryWordRule::FirstLast, AuxiliaryWordRule::Stroke] {
        let index = AuxiliaryIndex::parse(input, rule).unwrap();
        for text in ["一A二", "一河二", "一二三A二", "一二三河二", "一\u{fe0f}二"] {
            assert_eq!(index.first_code(text), None, "{rule:?}: {text}");
        }
        assert_eq!(index.first_code("一𠀀").as_deref(), Some("hn"));
        for (text, stroke) in [("一二三", "hsp"), ("一二三一𠀀", "hspn")] {
            let expected = match (rule, text) {
                (AuxiliaryWordRule::Stroke, _) => stroke,
                (_, "一二三") => "hp",
                _ => "hn",
            };
            assert_eq!(index.first_code(text).as_deref(), Some(expected));
            assert!(index.any_code_starts_with(text, expected.as_bytes()));
            assert_eq!(
                index
                    .matching_code(text, &expected.as_bytes()[..1])
                    .as_deref(),
                Some(expected)
            );
            assert!(!index.any_code_starts_with(text, b"z"));
        }
    }
    let explicit = AuxiliaryIndex::parse("一A二\taa\n", AuxiliaryWordRule::Stroke).unwrap();
    assert_eq!(explicit.first_code("一A二").as_deref(), Some("aa"));
}

/// 多码字：首末规则下首字与末字的任一码组合都必须匹配。
#[test]
fn first_last_matches_every_code_of_the_first_and_last_character() {
    let index = AuxiliaryIndex::parse(
        "甲\tab\n甲\tcd\n乙\tef\n乙\tgh\n",
        AuxiliaryWordRule::FirstLast,
    )
    .unwrap();
    for code in ["ae", "ag", "ce", "cg"] {
        assert!(index.any_code_starts_with("甲乙", code.as_bytes()));
        assert_eq!(
            index.matching_code("甲乙", code.as_bytes()).as_deref(),
            Some(code)
        );
    }
    assert!(index.any_code_starts_with("甲乙", b"c"));
    assert_eq!(index.matching_code("甲乙", b"c").as_deref(), Some("ce"));
    assert_eq!(index.first_code("甲乙").as_deref(), Some("ae"));
    assert!(!index.any_code_starts_with("甲乙", b"ax"));
    assert!(!index.any_code_starts_with("甲乙", b"aea"));
    assert!(!index.any_code_starts_with("甲丙乙", b"ae")); // 中间字缺码仍不派生
}

/// 笔画规则仍只用每个字的首码，不枚举多码组合。
#[test]
fn stroke_rule_keeps_using_the_canonical_first_code() {
    let index = AuxiliaryIndex::parse(
        "甲\tab\n甲\tcd\n乙\tef\n乙\tgh\n",
        AuxiliaryWordRule::Stroke,
    )
    .unwrap();
    assert!(index.any_code_starts_with("甲乙", b"ae"));
    assert_eq!(index.matching_code("甲乙", b"ae").as_deref(), Some("ae"));
    assert_eq!(index.first_code("甲乙").as_deref(), Some("ae"));
    for code in ["ag", "ce", "cg"] {
        assert!(!index.any_code_starts_with("甲乙", code.as_bytes()));
        assert_eq!(index.matching_code("甲乙", code.as_bytes()), None);
    }
}

#[test]
fn imports_report_invalid_and_duplicate_records_and_reject_all_invalid_input() {
    let table = AuxiliaryIndex::parse(
        "# comment\n行=ss\n星\tns\n星\tns\n醒\tS\n坏行\n",
        AuxiliaryWordRule::None,
    )
    .unwrap();
    let stats = table.stats();
    assert_eq!((stats.read, stats.usable, stats.skipped), (5, 2, 3));
    assert!(matches!(
        AuxiliaryIndex::parse("坏行\n醒\tS\n", AuxiliaryWordRule::None),
        Err(AuxiliaryError::NoUsableRecords)
    ));
    let too_long_text = format!("{}\tns\n", "一".repeat(65));
    assert!(matches!(
        AuxiliaryIndex::parse(&too_long_text, AuxiliaryWordRule::None),
        Err(AuxiliaryError::RecordTooLarge)
    ));
    assert!(matches!(
        AuxiliaryIndex::parse("星\tnsabcdefghijklmnopq\n", AuxiliaryWordRule::None),
        Err(AuxiliaryError::RecordTooLarge)
    ));
}

#[test]
fn auxiliary_backspace_exit_refreshes_candidates_after_code_edit_and_pop() {
    let mut engine = engine(InputScheme::QuanPin);
    let original = type_keys(&mut engine, "xing");
    let original_texts = texts(&engine, &original);
    type_keys(&mut engine, ";s");
    engine.handle(KeyEvent::Backspace);
    assert!(engine.auxiliary_snapshot().active);
    let exited = engine.handle(KeyEvent::Backspace);
    assert!(!engine.auxiliary_snapshot().active);
    assert_eq!(texts(&engine, &exited), original_texts);

    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            keep_empty: false,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    type_keys(&mut engine, ";s");
    let exited_after_final_code = engine.handle(KeyEvent::Backspace);
    assert!(!engine.auxiliary_snapshot().active);
    assert_eq!(texts(&engine, &exited_after_final_code), original_texts);
}

#[test]
fn disabled_missing_table_and_incomplete_pinyin_leave_trigger_to_the_host() {
    let mut engine = engine(InputScheme::QuanPin);
    type_keys(&mut engine, "x");
    assert!(!engine.can_accept_input_key(b';'));
    engine.reset();
    type_keys(&mut engine, "xing");
    engine
        .configure_auxiliary(AuxiliaryConfig::default())
        .unwrap();
    assert!(!engine.can_accept_input_key(b';'));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    engine.set_auxiliary_index(None);
    assert!(!engine.can_accept_input_key(b';'));
    assert_eq!(engine.keys(), b"xing");
}

#[test]
fn alternate_trigger_repeat_length_limit_and_delete_last_code_follow_configuration() {
    let mut engine = engine(InputScheme::QuanPin);
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            trigger: b'/',
            keep_empty: false,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    type_keys(&mut engine, "xing//s");
    assert_eq!(engine.auxiliary_snapshot().code, "s");
    engine.handle(KeyEvent::Backspace);
    assert!(!engine.auxiliary_snapshot().active);
    type_keys(&mut engine, "/ssssssssssssssssssss");
    assert_eq!(engine.auxiliary_snapshot().code, "ssssssssssssssss");
    assert!(engine.can_accept_input_key(b's'));
    assert_eq!(engine.keys(), b"xing");
}

#[test]
fn words_can_derive_from_supplementary_characters_in_the_packaged_han_blocks() {
    let index = AuxiliaryIndex::parse(
        "一\th\n\u{31350}\tp\n\u{2ebf0}\tn\n",
        AuxiliaryWordRule::Stroke,
    )
    .unwrap();
    assert_eq!(index.first_code("一\u{31350}").as_deref(), Some("hp"));
    assert_eq!(index.first_code("一\u{2ebf0}").as_deref(), Some("hn"));
}

#[test]
fn complete_exact_auxiliary_admission_is_independent_of_candidate_path_quota() {
    let mut engine = engine(InputScheme::QuanPin);
    type_keys(&mut engine, "sengongzengmianyin");
    assert!(engine.can_accept_input_key(b';'));
    type_keys(&mut engine, ";");
    assert!(engine.auxiliary_snapshot().active);
    assert_eq!(engine.keys(), b"sengongzengmianyin");
}

#[test]
fn explicit_import_preserves_boundary_whitespace_as_part_of_the_text_identity() {
    let index = AuxiliaryIndex::parse(" 星河 \tns\n星河\thh\n", AuxiliaryWordRule::None).unwrap();
    assert_eq!(index.first_code(" 星河 ").as_deref(), Some("ns"));
    assert_eq!(index.first_code("星河").as_deref(), Some("hh"));
}

#[test]
fn backspace_exit_then_ordinary_typing_matches_fresh_sentence_evidence() {
    fn sentence_engine(keep_empty: bool) -> Engine {
        let base = Base::from_tsv("你\tni\t10000\n好\thao\t9000\n哈\tha\t8000\n").unwrap();
        let mut result = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
        result.set_auxiliary_index(Some(
            AuxiliaryIndex::parse("你\th\n好\tn\n", AuxiliaryWordRule::Stroke).unwrap(),
        ));
        result
            .configure_auxiliary(AuxiliaryConfig {
                enabled: true,
                keep_empty,
                ..AuxiliaryConfig::default()
            })
            .unwrap();
        result
    }
    fn evidence(engine: &Engine, frame: &Frame) -> Vec<(String, u16, engine::CandidateKind)> {
        frame
            .candidates
            .iter()
            .map(|item| {
                (
                    engine.resolve(&item.text).to_owned(),
                    item.key_span,
                    item.kind,
                )
            })
            .collect()
    }
    for keep_empty in [true, false] {
        for pop in [false, true] {
            let mut used = sentence_engine(keep_empty);
            let initial = type_keys(&mut used, "nihao");
            assert!(
                initial
                    .candidates
                    .iter()
                    .any(|item| item.kind == engine::CandidateKind::Sentence)
            );
            type_keys(&mut used, if keep_empty { ";" } else { ";h" });
            used.handle(KeyEvent::Backspace);
            assert!(!used.auxiliary_snapshot().active);
            let mut actual = type_keys(&mut used, "h");
            if pop {
                actual = used.handle(KeyEvent::Backspace);
            }
            let mut fresh = sentence_engine(keep_empty);
            let expected = type_keys(&mut fresh, if pop { "nihao" } else { "nihaoh" });
            assert_eq!(
                evidence(&used, &actual),
                evidence(&fresh, &expected),
                "keep_empty={keep_empty}, pop={pop}"
            );
            let expected_commit = fresh.handle(KeyEvent::Select(0));
            let actual_commit = used.handle(KeyEvent::Select(0));
            assert_eq!(actual_commit.commit, expected_commit.commit);
            assert_eq!(used.keys(), fresh.keys());
            assert_eq!(
                evidence(&used, &actual_commit),
                evidence(&fresh, &expected_commit)
            );
        }
    }
}

#[test]
fn mixed_valid_and_oversized_records_reject_the_entire_table() {
    for row in [
        format!("{}\th", "一".repeat(65)),
        "坏\tabcdefghijklmnopq".to_owned(),
        "\tabcdefghijklmnopq".to_owned(),
    ] {
        assert!(matches!(
            AuxiliaryIndex::parse(&format!("好\th\n{row}\n"), AuxiliaryWordRule::None),
            Err(AuxiliaryError::RecordTooLarge)
        ));
    }
    let stats = AuxiliaryIndex::parse("好\th\n坏行\n", AuxiliaryWordRule::None)
        .unwrap()
        .stats();
    assert_eq!((stats.read, stats.usable, stats.skipped), (2, 1, 1));
}

// --- Auxiliary codes and the span budget (Task 3) ------------------------------------------
//
// Original fixture: six base homophones of one exact reading plus a seventh record that carries the
// documented code. `span_candidates = 6` drops the seventh from `Lexicon::lookup`, yet the candidate
// pool still contains it because the prefix path looks exact spans up without a budget. The tests
// below pin that measured behaviour instead of the plan's assumed "pruned means invisible".

const PRUNED_HOMOPHONES: &str = "\
星\txing\t900
行\txing\t800
型\txing\t700
醒\txing\t600
幸\txing\t500
杏\txing\t400
猩\txing\t1
";

const PRUNED_TABLE: &str = "星\ths\n猩\ths\n";

fn pruned_engine(span_candidates: usize) -> Engine {
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config
        .set("span_candidates", &span_candidates.to_string())
        .unwrap();
    let mut engine = Engine::new(Base::from_tsv(PRUNED_HOMOPHONES).unwrap(), config);
    engine.set_auxiliary_index(Some(
        AuxiliaryIndex::parse(PRUNED_TABLE, AuxiliaryWordRule::None).unwrap(),
    ));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    engine
}

#[test]
fn explicit_aux_selects_a_record_the_span_budget_pruned_out_of_the_lattice() {
    for span in [6, 7] {
        let mut engine = pruned_engine(span);
        let baseline = type_keys(&mut engine, "xing");
        let before = texts(&engine, &baseline);
        assert_eq!(before.last().map(String::as_str), Some("猩"));
        assert_eq!(before.len(), 7);

        let triggered = type_keys(&mut engine, ";");
        assert_eq!(texts(&engine, &triggered), before);
        let expected: Vec<_> = before
            .iter()
            .filter(|text| matches!(text.as_str(), "星" | "猩"))
            .cloned()
            .collect();
        assert_eq!(expected, ["星", "猩"]);
        let filtered = type_keys(&mut engine, "hs");
        assert_eq!(texts(&engine, &filtered), expected);
        assert_eq!(engine.keys(), b"xing");
        assert!(filtered.candidates.iter().all(|item| item.key_span == 4));
        assert_eq!(
            engine.handle(KeyEvent::Select(1)).commit.as_deref(),
            Some("猩")
        );

        let mut zero = pruned_engine(span);
        let frame = type_keys(&mut zero, "xing;zz");
        assert!(frame.candidates.is_empty());
        assert!(zero.auxiliary_snapshot().active);
    }
}

#[test]
fn imported_multicode_and_derived_words_share_the_frozen_candidate_order() {
    let base = Base::from_tsv(
        "星河\txing he\t10000\n星和\txing he\t8000\n星\txing\t7000\n河\the\t6000\n和\the\t5000\n",
    )
    .unwrap();
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
    // Deliberately unsorted: the canonical explicit code is `aa`, but `hd` must
    // still match. The explicit codes also suppress the otherwise derived `hs`.
    let table = AuxiliaryIndex::parse(
        "星=hs\n河=ss\n和=ds\n星河\thd\n星河\taa\n",
        AuxiliaryWordRule::FirstLast,
    )
    .unwrap();
    assert_eq!(table.stats().usable, 5);
    engine.set_auxiliary_index(Some(table));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            show_annotations: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();

    let baseline = type_keys(&mut engine, "xinghe");
    let original = texts(&engine, &baseline);
    let expected: Vec<_> = original
        .iter()
        .filter(|text| matches!(text.as_str(), "星河" | "星和"))
        .map(String::as_str)
        .collect();
    assert_eq!(expected.len(), 2);
    assert_eq!(engine.auxiliary_annotation("星河").as_deref(), Some("aa"));
    assert_eq!(engine.auxiliary_annotation("星和").as_deref(), Some("hd"));
    let filtered = type_keys(&mut engine, ";hd");
    assert_eq!(texts(&engine, &filtered), expected);
    assert_eq!(engine.auxiliary_annotation("星河").as_deref(), Some("hd"));
    assert_eq!(engine.auxiliary_annotation("星和").as_deref(), Some("hd"));
    assert_eq!(engine.keys(), b"xinghe");
    let restored = engine.handle(KeyEvent::Escape);
    assert_eq!(texts(&engine, &restored), original);
    let no_match = type_keys(&mut engine, ";hs");
    assert!(!texts(&engine, &no_match).iter().any(|text| text == "星河"));
    assert_eq!(engine.auxiliary_annotation("星河"), None);
}
