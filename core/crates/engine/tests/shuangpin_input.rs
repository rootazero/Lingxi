//! 双拼按键进入引擎的端到端事实（`;` 键路由）：磁盘上的方案表与 `Engine` 的键校验必须一致，
//! 且不影响既有的七方案选词与原始上屏路径。
//!
//! 分号只在用它的方案（微软 / 搜狗 / 紫光）里、且正好落在一个未配对的首键之后、并且这对键
//! 真能解出音节时才进入合成；其余一切位置（起始、已成键对之后再按、全拼与不用 `;` 的方案）
//! 都必须原样留给宿主，引擎状态不动。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::lattice::arcs::arcs_into;
use engine::testkit::FakeLearner;
use engine::{
    Base, CandidateKind, Dictionary, EMOJI_RESOURCE_HEADER, ENGLISH_RESOURCE_HEADER, EmojiIndex,
    Engine, EngineConfig, EnglishIndex, Frame, InputScheme, KeyEvent, Lexicon, syllable_id,
};
use pinyin::shuangpin::table_for_name;

/// 只用这几个词：`明`/`名`/`命` 同音（ming），`你好`/`你`/`好` 覆盖二级与部分选择。
const TSV: &str = "\
明\tming\t9000
名\tming\t3000
命\tming\t1000
你好\tni hao\t8500
你\tni\t8000
好\thao\t7000
";

/// 七个内建双拼 + 全拼，供「都还能用」的回归断言遍历。
const ALL_SCHEMES: [&str; 8] = [
    "quanpin",
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
];

fn engine(scheme: &str) -> Engine {
    let dict = Dictionary::parse_tsv(TSV).expect("fixture tsv parses");
    let which = InputScheme::by_name(scheme).expect("known scheme");
    Engine::new(Base::from_dictionary(dict), EngineConfig::new(which))
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn texts(engine: &Engine, frame: &Frame) -> Vec<String> {
    frame
        .candidates
        .iter()
        .map(|candidate| engine.resolve(&candidate.text).to_string())
        .collect()
}

fn first_text(engine: &Engine) -> Option<String> {
    let frame = engine.frame();
    frame
        .candidates
        .first()
        .map(|candidate| engine.resolve(&candidate.text).to_string())
}

/// 该方案下 `name` 的两键（表驱动，测试里不硬编码任何方案键位）。
fn pair_keys(scheme: &str, name: &str) -> Vec<u8> {
    let table = table_for_name(scheme).expect("builtin table");
    table
        .encode(syllable_id(name).expect("known syllable"))
        .expect("syllable encodable in scheme")
        .to_vec()
}

fn typed_keys(scheme: &str, names: &[&str]) -> Vec<u8> {
    // 全拼没有表：输入即拼音本身。
    if scheme == "quanpin" {
        return names.concat().into_bytes();
    }
    names
        .iter()
        .flat_map(|name| pair_keys(scheme, name))
        .collect()
}

#[test]
fn microsoft_semicolon_is_the_second_key_of_ing() {
    let mut engine = engine("microsoft");
    engine.handle(KeyEvent::Char(b'm'));
    assert!(
        engine.can_accept_input_key(b';'),
        "`m` 之后的分号是合法的第二键"
    );
    engine.handle(KeyEvent::Char(b';'));
    assert_eq!(engine.keys(), b"m;", "分号进了剩余键");
    assert_eq!(engine.display_pinyin(), "ming", "显示拼音解码成 ming");
    assert!(
        texts(&engine, &engine.frame()).contains(&"明".to_string()),
        "解出的音节能查到同音候选：{:?}",
        texts(&engine, &engine.frame())
    );
    assert_eq!(first_text(&engine).as_deref(), Some("明"));
}

#[test]
fn every_semicolon_scheme_takes_it_only_after_an_unpaired_first_key() {
    for scheme in ["microsoft", "sogou", "ziguang"] {
        let mut engine = engine(scheme);
        // 起始位置：不接受，状态一动不动。
        let before = engine.frame();
        assert!(
            !engine.can_accept_input_key(b';'),
            "{scheme}: 起始不接受分号"
        );
        let after = engine.handle(KeyEvent::Char(b';'));
        assert_eq!(after, before, "{scheme}: 起始分号不改变任何东西");
        assert!(engine.keys().is_empty());
        // `;` 也带不动 `;a`：分号被丢，`a` 照常进入。
        engine.handle(KeyEvent::Char(b'a'));
        assert_eq!(engine.keys(), b"a", "{scheme}: 分号被丢后 `a` 正常进入");
        engine.handle(KeyEvent::Backspace);
        assert!(engine.keys().is_empty());
        // `m` 之后：接受，且解出 ing。
        engine.handle(KeyEvent::Char(b'm'));
        assert!(engine.can_accept_input_key(b';'), "{scheme}: `m` 之后接受");
        engine.handle(KeyEvent::Char(b';'));
        assert_eq!(engine.keys(), b"m;", "{scheme}: 剩余键含分号");
        assert_eq!(engine.display_pinyin(), "ming", "{scheme}: 解码成 ming");
        assert!(
            texts(&engine, &engine.frame()).contains(&"明".to_string()),
            "{scheme}: 候选含明"
        );
        // 已成完整键对之后再按：不接受（不产生 `;;`）。
        assert!(
            !engine.can_accept_input_key(b';'),
            "{scheme}: 完整键对之后不再接受分号"
        );
        let before = engine.frame();
        let after = engine.handle(KeyEvent::Char(b';'));
        assert_eq!(after, before, "{scheme}: 第二个分号不改变任何东西");
        assert_eq!(engine.keys(), b"m;");
    }
}

#[test]
fn semicolon_schemes_and_others_never_take_it_elsewhere() {
    // 不用 `;` 的方案（含全拼）一律不接受：分号根本到不了剩键里。
    for scheme in ["quanpin", "xiaohe", "ziranma", "abc", "jiajia"] {
        let mut engine = engine(scheme);
        type_keys(&mut engine, b"ni");
        assert!(!engine.can_accept_input_key(b';'), "{scheme}: 不接受分号");
        let before = engine.frame();
        let after = engine.handle(KeyEvent::Char(b';'));
        assert_eq!(after, before, "{scheme}: 分号不改变任何东西");
        assert_eq!(engine.keys(), b"ni", "{scheme}: 原剩余键不变");
    }
    // 用 `;` 的方案里，解不出音节的前键也不接受（`a` 不是声母，`a;` 无音节）。
    let mut engine = engine("microsoft");
    engine.handle(KeyEvent::Char(b'a'));
    assert!(
        !engine.can_accept_input_key(b';'),
        "解不出音节的前键后面不接受分号"
    );
    engine.handle(KeyEvent::Char(b';'));
    assert_eq!(engine.keys(), b"a", "分号被丢");
}

#[test]
fn separator_starts_a_new_pair_for_the_semicolon_check() {
    let mut engine = engine("microsoft");
    type_keys(&mut engine, b"ni'm");
    assert!(
        engine.can_accept_input_key(b';'),
        "最后一个分隔符之后的单键重新算首键"
    );
    engine.handle(KeyEvent::Char(b';'));
    assert_eq!(engine.keys(), b"ni'm;");
    // 分隔符之后的完整键对同样不接受。
    assert!(!engine.can_accept_input_key(b';'));
}

#[test]
fn raw_enter_still_commits_the_original_keys() {
    // 分号方案：`m;` 原样上屏，不写解码后的 `ming`。
    let mut engine = engine("microsoft");
    type_keys(&mut engine, b"m;");
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("m;"));
    assert!(engine.keys().is_empty());
}

#[test]
fn separator_spans_produce_candidates_and_preserve_raw_enter() {
    let mut e = engine("xiaohe");
    type_keys(&mut e, b"ni'hc");
    assert_eq!(e.display_pinyin(), "ni'hao");
    assert!(texts(&e, &e.frame()).contains(&"你好".to_string()));
    assert_eq!(e.handle(KeyEvent::Enter).commit.as_deref(), Some("ni'hc"));
}

#[test]
fn repeated_separator_preserves_l1_candidates_and_raw_enter() {
    let mut e = engine("xiaohe");
    type_keys(&mut e, b"ni''hc");
    assert_eq!(e.display_pinyin(), "ni''hao");
    assert!(
        texts(&e, &e.frame()).contains(&"你好".to_string()),
        "L1 may cross the redundant interior separator"
    );
    assert_eq!(e.handle(KeyEvent::Enter).commit.as_deref(), Some("ni''hc"));
}

#[test]
fn leading_separator_has_no_normal_chinese_arc_and_never_panics() {
    let dict = Dictionary::parse_tsv(TSV).expect("fixture tsv parses");
    let config = EngineConfig::new(InputScheme::by_name("xiaohe").unwrap());
    let arcs = arcs_into(&Lexicon::new(&dict, None), &config, b"'ni'hc", 6);
    assert!(
        arcs.iter().all(|arc| arc.start != 0),
        "a leading separator cannot start a normal Chinese arc: {arcs:?}"
    );

    let mut e = engine("xiaohe");
    type_keys(&mut e, b"'ni'hc");
    assert_eq!(e.display_pinyin(), "'ni'hao");
    let _frame = e.frame();
    assert_eq!(e.handle(KeyEvent::Enter).commit.as_deref(), Some("'ni'hc"));
}

#[test]
fn xiaohe_separator_and_invalid_inputs_preserve_display_and_raw_enter() {
    for (keys, display) in [("hc'", "hao'"), ("'hc", "'hao"), ("ap", "ap")] {
        let mut e = engine("xiaohe");
        type_keys(&mut e, keys.as_bytes());
        assert_eq!(e.display_pinyin(), display, "{keys}: display");
        assert_eq!(e.keys(), keys.as_bytes(), "{keys}: remaining raw keys");
        assert_eq!(
            e.handle(KeyEvent::Enter).commit.as_deref(),
            Some(keys),
            "{keys}: Enter commits the original bytes"
        );
    }
}

#[test]
fn all_schemes_still_select_and_enter_words() {
    for scheme in ALL_SCHEMES {
        let keys = typed_keys(scheme, &["ni", "hao"]);
        // 选词：空格上屏首选（这里正是 `你好`，无语言模型时按词权重排）。
        let mut select = engine(scheme);
        type_keys(&mut select, &keys);
        assert_eq!(
            select.keys(),
            keys.as_slice(),
            "{scheme}: 剩余键就是键入的键"
        );
        let frame = select.handle(KeyEvent::Space);
        assert_eq!(frame.commit.as_deref(), Some("你好"), "{scheme}: 空格上屏");
        assert!(select.keys().is_empty(), "{scheme}: 上屏后剩余键清空");
        // 原始上屏：Enter 不读解码结果。
        let mut raw = engine(scheme);
        type_keys(&mut raw, &keys);
        let frame = raw.handle(KeyEvent::Enter);
        let expected = String::from_utf8(keys.clone()).expect("ascii keys");
        assert_eq!(frame.commit.as_deref(), Some(expected.as_str()), "{scheme}");
        assert!(raw.keys().is_empty(), "{scheme}: 原始上屏后剩余键清空");
    }
}

#[test]
fn every_shuangpin_scheme_integrates_separator_display_candidates_and_raw_enter() {
    for scheme in ALL_SCHEMES.iter().skip(1) {
        let mut keys = pair_keys(scheme, "ni");
        keys.push(b'\'');
        keys.extend(pair_keys(scheme, "hao"));
        let raw = String::from_utf8(keys.clone()).expect("ascii keys");

        let mut select = engine(scheme);
        type_keys(&mut select, &keys);
        let display = select.display_pinyin();
        assert!(
            display.contains("ni") && display.contains("hao"),
            "{scheme}: readable display {display:?}"
        );
        assert!(
            texts(&select, &select.frame()).contains(&"你好".to_string()),
            "{scheme}: separator input has the ordinary candidate"
        );
        assert_eq!(
            select.handle(KeyEvent::Space).commit.as_deref(),
            Some("你好"),
            "{scheme}: Space"
        );

        let mut enter = engine(scheme);
        type_keys(&mut enter, &keys);
        assert_eq!(
            enter.handle(KeyEvent::Enter).commit.as_deref(),
            Some(raw.as_str()),
            "{scheme}: Enter preserves every original key byte"
        );
    }
}

#[test]
fn partial_selection_then_raw_enter_keeps_committed_text() {
    let mut engine = engine("microsoft");
    let ni = pair_keys("microsoft", "ni");
    let hao = pair_keys("microsoft", "hao");
    let keys: Vec<u8> = ni.iter().chain(hao.iter()).copied().collect();
    type_keys(&mut engine, &keys);
    // 部分候选 `你`（覆盖前两键）成段，其余键留下重放。
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "你")
        .expect("候选含你");
    assert_eq!(frame.candidates[index].key_span as usize, ni.len());
    let frame = engine.handle(KeyEvent::Select(index as u32));
    assert_eq!(frame.commit, None, "部分选择不上屏，只成段");
    assert_eq!(engine.segment_count(), 1);
    assert_eq!(engine.keys(), hao.as_slice());
    let frame = engine.handle(KeyEvent::Enter);
    let expected = format!("你{}", String::from_utf8(hao).expect("ascii"));
    assert_eq!(frame.commit.as_deref(), Some(expected.as_str()));
    assert!(engine.keys().is_empty());
    assert_eq!(engine.segment_count(), 0);
}

#[test]
fn switching_scheme_clears_composition_and_keeps_last_commit() {
    let mut engine = engine("microsoft");
    type_keys(&mut engine, &typed_keys("microsoft", &["ni", "hao"]));
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    let last = engine.last_commit().map(|word| word.text.clone());
    assert_eq!(last.as_deref(), Some("你好"));
    // 半截的 `m;` 在切换方案时被清掉，末词上下文保留。
    type_keys(&mut engine, b"m;");
    assert_eq!(engine.keys(), b"m;");
    let frame = engine.set_scheme(InputScheme::by_name("xiaohe").unwrap());
    assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
    assert!(engine.keys().is_empty(), "切换方案清空未提交合成");
    assert!(!engine.can_accept_input_key(b';'), "切换到小鹤后不接受分号");
    assert_eq!(
        engine
            .last_commit()
            .map(|word| word.text.clone())
            .as_deref(),
        Some("你好"),
        "`last_commit` 不因切换方案丢失"
    );
}

const FALLBACK_TSV: &str = "\
阿婆\ta po\t9000
阿潘\ta pan\t8000
阿片\ta pian\t7000
啊\ta\t6000
常年\tchang nian\t9000
承诺\tcheng nuo\t8000
车内\tche nei\t7000
成年\tcheng nian\t6000
吃奶\tchi nai\t5000
潮男\tchao nan\t4000
产品\tchan pin\t9500
回程\thui cheng\t9000
你好\tni hao\t8500
你\tni\t8000
";

fn fallback_engine() -> Engine {
    let dict = Dictionary::parse_tsv(FALLBACK_TSV).expect("fallback fixture tsv parses");
    Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
    )
}

#[test]
fn zero_chinese_candidates_fall_back_for_jianpin_on_and_off() {
    for enabled in [false, true] {
        let mut engine = fallback_engine();
        engine.set_jianpin_enabled(enabled);
        type_keys(&mut engine, b"ap");
        let frame = engine.frame();
        let candidates = texts(&engine, &frame);
        assert!(
            candidates.contains(&"阿婆".to_string()),
            "{enabled}: {candidates:?}"
        );
        assert!(
            candidates.contains(&"阿潘".to_string()),
            "{enabled}: {candidates:?}"
        );
        assert_eq!(candidates.first().map(String::as_str), Some("阿婆"));
        assert_eq!(frame.candidates[0].key_span, 2);

        engine.handle(KeyEvent::Escape);
        type_keys(&mut engine, b"in");
        let frame = engine.frame();
        let candidates = texts(&engine, &frame);
        assert!(
            candidates.contains(&"常年".to_string()),
            "{enabled}: {candidates:?}"
        );
        assert!(
            candidates.contains(&"承诺".to_string()),
            "{enabled}: {candidates:?}"
        );
        assert_eq!(candidates.first().map(String::as_str), Some("常年"));
        assert_eq!(frame.candidates[0].key_span, 2);
    }
}

#[test]
fn every_shuangpin_scheme_uses_its_own_single_key_fallback() {
    for scheme in ALL_SCHEMES.iter().skip(1) {
        let dict = Dictionary::parse_tsv(FALLBACK_TSV).unwrap();
        let mut engine = Engine::new(
            Base::from_dictionary(dict),
            EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
        );
        engine.set_jianpin_enabled(false);
        type_keys(&mut engine, b"ap");
        assert_eq!(first_text(&engine).as_deref(), Some("阿婆"), "{scheme}");
    }
}

#[test]
fn valid_pair_without_dictionary_result_uses_fallback() {
    let mut engine = fallback_engine();
    type_keys(&mut engine, b"hc");
    assert_eq!(first_text(&engine).as_deref(), Some("回程"));
}

#[test]
fn zero_candidate_fallback_remains_limited_to_two_unseparated_keys() {
    for keys in ["ap'", "a'p", "apz"] {
        let mut engine = fallback_engine();
        type_keys(&mut engine, keys.as_bytes());
        let candidates = texts(&engine, &engine.frame());
        assert!(
            !candidates.contains(&"阿婆".to_string()),
            "{keys}: the two-key zero-candidate fallback must not run: {candidates:?}"
        );
    }
}

#[test]
fn normal_chinese_candidates_suppress_fallback() {
    let mut complete = fallback_engine();
    type_keys(&mut complete, b"nihc");
    assert_eq!(texts(&complete, &complete.frame()), ["你好", "你"]);

    let dict = Dictionary::parse_tsv("你\tni\t8000\n回程\thui cheng\t9000\n").unwrap();
    let mut partial = Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
    );
    type_keys(&mut partial, b"nihc");
    assert_eq!(texts(&partial, &partial.frame()), ["nihc", "你"]);
}

#[test]
fn fallback_chinese_precedes_english_and_quanpin_stays_unchanged() {
    let resource = format!("{ENGLISH_RESOURCE_HEADER}\nin\tin\t5000\tfixture\tfixture\tfixture\n");
    let dict = Dictionary::parse_tsv(FALLBACK_TSV).unwrap();
    let mut engine = Engine::new(
        Base::from_dictionary(dict)
            .with_english(EnglishIndex::from_bytes(resource.as_bytes()).unwrap()),
        EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
    );
    type_keys(&mut engine, b"in");
    let candidates = texts(&engine, &engine.frame());
    let chinese = candidates.iter().position(|text| text == "常年").unwrap();
    let english = candidates.iter().position(|text| text == "in").unwrap();
    assert!(chinese < english, "{candidates:?}");

    let dict = Dictionary::parse_tsv(FALLBACK_TSV).unwrap();
    let mut quanpin = Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::QuanPin),
    );
    quanpin.set_jianpin_enabled(false);
    type_keys(&mut quanpin, b"nh");
    assert!(!texts(&quanpin, &quanpin.frame()).contains(&"你好".to_string()));
}

#[test]
fn fallback_full_span_chinese_precedes_english_and_places_its_emoji_third() {
    let english = EnglishIndex::from_bytes(
        format!("{ENGLISH_RESOURCE_HEADER}\nin\tin\t5000\tfixture\tfixture\tfixture\n").as_bytes(),
    )
    .unwrap();
    let emoji = EmojiIndex::parse(&format!("{EMOJI_RESOURCE_HEADER}\nin\t🤖\n常年\t🕰️\n")).unwrap();
    let dict = Dictionary::parse_tsv(FALLBACK_TSV).unwrap();
    let mut engine = Engine::new(
        Base::from_dictionary(dict)
            .with_english(english)
            .with_emoji(emoji),
        EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
    );
    type_keys(&mut engine, b"in");
    let frame = engine.frame();
    let candidates = texts(&engine, &frame);
    let english = candidates.iter().position(|text| text == "in").unwrap();
    assert_eq!(candidates[0], "常年");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(candidates[2], "🕰️");
    assert_eq!(frame.candidates[2].kind, CandidateKind::Emoji);
    assert!(english > 0, "{candidates:?}");
}

#[test]
fn fallback_full_span_chinese_precedes_multiple_english_completions() {
    let english = EnglishIndex::from_bytes(
        format!(
            "{ENGLISH_RESOURCE_HEADER}\nipad\tipad\t5000\tfixture\tfixture\tfixture\niphone\tiphone\t4000\tfixture\tfixture\tfixture\n"
        )
        .as_bytes(),
    )
    .unwrap();
    let dict = Dictionary::parse_tsv(FALLBACK_TSV).unwrap();
    let mut engine = Engine::new(
        Base::from_dictionary(dict).with_english(english),
        EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
    );
    type_keys(&mut engine, b"ip");
    let candidates = texts(&engine, &engine.frame());
    assert_eq!(candidates.first().map(String::as_str), Some("产品"));
    assert!(candidates.iter().position(|text| text == "ipad").unwrap() > 0);
    assert!(candidates.iter().position(|text| text == "iphone").unwrap() > 0);
}

#[test]
fn fallback_selection_learning_and_raw_enter_keep_contracts() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = fallback_engine().with_learner(Box::new(learner));
    type_keys(&mut engine, b"ap");
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("阿婆"));
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert_eq!(commits[0].segments.len(), 1);
    assert_eq!(commits[0].segments[0].text, "阿婆");
    assert_eq!(
        commits[0].segments[0].syllables,
        [syllable_id("a").unwrap(), syllable_id("po").unwrap()]
    );
    assert!(commits[0].segments[0].selected);

    type_keys(&mut engine, b"ap");
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("ap"));
    type_keys(&mut engine, b"in");
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("in"));
    assert_eq!(log.commits().len(), 1, "Raw Enter 不产生中文学习");

    type_keys(&mut engine, b"ap");
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "啊")
        .expect("回退候选含单键的啊");
    let frame = engine.handle(KeyEvent::Select(index as u32));
    assert_eq!(frame.commit, None);
    assert_eq!(engine.segment_count(), 1);
    assert_eq!(engine.keys(), b"p");
    assert_eq!(
        engine.handle(KeyEvent::Enter).commit.as_deref(),
        Some("啊p")
    );
    assert_eq!(
        log.commits().len(),
        1,
        "部分选择后 Raw Enter 不另造中文学习"
    );
}

#[test]
fn failed_fallback_preserves_raw_and_never_panics() {
    let mut engine = fallback_engine();
    type_keys(&mut engine, b"inz");
    assert!(texts(&engine, &engine.frame()).contains(&"inz".to_string()));
    engine.handle(KeyEvent::Escape);
    type_keys(&mut engine, b"'");
    assert_eq!(texts(&engine, &engine.frame()), ["'"]);
    engine.handle(KeyEvent::Escape);
    type_keys(&mut engine, b"1");
    assert!(engine.keys().is_empty());
    assert!(engine.frame().candidates.is_empty());
}

#[test]
fn can_accept_input_key_is_read_only() {
    let mut engine = engine("microsoft");
    type_keys(&mut engine, b"m");
    let before = engine.frame();
    for _ in 0..4 {
        assert!(engine.can_accept_input_key(b';'));
        assert!(engine.can_accept_input_key(b'a'));
        assert!(!engine.can_accept_input_key(b'1'));
    }
    assert_eq!(engine.frame(), before, "判定不推进 revision、不动词图");
    assert_eq!(engine.keys(), b"m");
}
