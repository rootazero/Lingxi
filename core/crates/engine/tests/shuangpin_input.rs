//! 双拼按键进入引擎的端到端事实（`;` 键路由）：磁盘上的方案表与 `Engine` 的键校验必须一致，
//! 且不影响既有的七方案选词与原始上屏路径。
//!
//! 分号只在用它的方案（微软 / 搜狗 / 紫光）里、且正好落在一个未配对的首键之后、并且这对键
//! 真能解出音节时才进入合成；其余一切位置（起始、已成键对之后再按、全拼与不用 `;` 的方案）
//! 都必须原样留给宿主，引擎状态不动。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{Base, Dictionary, Engine, EngineConfig, Frame, InputScheme, KeyEvent, syllable_id};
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
