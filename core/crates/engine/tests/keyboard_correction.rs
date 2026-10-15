//! 键盘纠错证据的本地核验（设计 §2.1/§2.3，计划 Task 1）：编辑脚本按原坐标重放、
//! 受限 DP 核对声明音节、`Lexicon::find` 核验文本读音。拒绝一律按错误类别断言。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::correction::{CorrectionError, CorrectionProposal, KeyboardEdit};
use engine::testkit::correction_engine;
use engine::{Engine, KeyEvent, syllable_id};

/// 往引擎里键入原始剩余键串（纠错只认 ASCII 小写与撇号之外的键，测试只用小写）。
fn typed(scheme: &str, keys: &[u8]) -> Engine {
    let mut engine = correction_engine(scheme);
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
    assert_eq!(engine.keys(), keys, "键入的剩余键串与预期一致");
    engine
}

fn syllables(names: &[&str]) -> Vec<u16> {
    names.iter().map(|n| syllable_id(n).unwrap()).collect()
}

fn proposal(
    original: &[u8],
    corrected: &[u8],
    text: &str,
    syllables: Vec<u16>,
    edits: Vec<KeyboardEdit>,
) -> CorrectionProposal {
    CorrectionProposal {
        original_keys: original.to_vec(),
        corrected_keys: corrected.to_vec(),
        text: text.to_string(),
        syllables,
        edits,
    }
}

fn replace(at: u16, from: u8, to: u8) -> KeyboardEdit {
    KeyboardEdit {
        at,
        from: Some(from),
        to: Some(to),
    }
}

fn insert(at: u16, to: u8) -> KeyboardEdit {
    KeyboardEdit {
        at,
        from: None,
        to: Some(to),
    }
}

fn delete(at: u16, from: u8) -> KeyboardEdit {
    KeyboardEdit {
        at,
        from: Some(from),
        to: None,
    }
}

/// 「你好」读音。
fn ni_hao() -> Vec<u16> {
    syllables(&["ni", "hao"])
}

/// 标准成功提案：把 `nihap` 的末字节 p→o 换成 `nihao`。
fn nihao_proposal() -> CorrectionProposal {
    proposal(
        b"nihap",
        b"nihao",
        "你好",
        ni_hao(),
        vec![replace(4, b'p', b'o')],
    )
}

#[test]
fn replay_uses_original_byte_offsets() {
    // 替换：nihap 的最后字节 p→o 还原 nihao
    let engine = typed("quanpin", b"nihap");
    assert!(engine.prepare_correction(&nihao_proposal()).is_ok());

    // 插入：niao 在偏移 2 插入 h 还原 nihao
    let engine = typed("quanpin", b"niao");
    let by_insert = proposal(b"niao", b"nihao", "你好", ni_hao(), vec![insert(2, b'h')]);
    assert!(engine.prepare_correction(&by_insert).is_ok());

    // 删除：nihaoo 删除末尾多出的 o 还原 nihao
    let engine = typed("quanpin", b"nihaoo");
    let by_delete = proposal(b"nihaoo", b"nihao", "你好", ni_hao(), vec![delete(5, b'o')]);
    assert!(engine.prepare_correction(&by_delete).is_ok());
}

#[test]
fn wrong_text_reading_is_rejected() {
    // 相同音节 [ni hao] 与不对应文本「好的」（hao de）配对
    let engine = typed("quanpin", b"nihap");
    let wrong = proposal(
        b"nihap",
        b"nihao",
        "好的",
        ni_hao(),
        vec![replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&wrong),
        Err(CorrectionError::Reading)
    ));
}

#[test]
fn xiaohe_wrong_reading_is_rejected() {
    // 全拼键串 nihao 在小鹤下解不出 [ni hao] 的 exact 路径（小鹤不借全拼规则兜底）
    let engine = typed("xiaohe", b"nihap");
    assert!(matches!(
        engine.prepare_correction(&nihao_proposal()),
        Err(CorrectionError::Reading)
    ));
}

#[test]
fn zero_edits_rejected() {
    let engine = typed("quanpin", b"nihap");
    let zero = proposal(b"nihap", b"nihap", "你好", ni_hao(), vec![]);
    assert!(matches!(
        engine.prepare_correction(&zero),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn too_many_edits_rejected() {
    // 3 次编辑超过上限 2；原始键长 12 满足比例，只有编辑数超限
    let engine = typed("quanpin", b"nihapabcdefg");
    let many = proposal(
        b"nihapabcdefg",
        b"nihaoxycdefg",
        "你好",
        ni_hao(),
        vec![
            replace(4, b'p', b'o'),
            replace(5, b'a', b'x'),
            replace(6, b'b', b'y'),
        ],
    );
    assert!(matches!(
        engine.prepare_correction(&many),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn out_of_bounds_edit_rejected() {
    let engine = typed("quanpin", b"nihap");
    // 替换/删除的偏移必须落在原始键串内
    let past_end = proposal(
        b"nihap",
        b"nihao",
        "你好",
        ni_hao(),
        vec![replace(5, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&past_end),
        Err(CorrectionError::Edit)
    ));
    // 插入允许 at == len（追加），不允许更大
    let insert_past_end = proposal(b"nihap", b"nihapo", "你好", ni_hao(), vec![insert(6, b'o')]);
    assert!(matches!(
        engine.prepare_correction(&insert_past_end),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn overlapping_edits_rejected() {
    // 原始键长 8 让密度检查通过，只有重叠本身非法
    let engine = typed("quanpin", b"nihapxyz");
    // 同一原坐标上的两次编辑（替换 + 删除）重叠
    let overlap = proposal(
        b"nihapxyz",
        b"nihaoxyz",
        "你好",
        ni_hao(),
        vec![replace(4, b'p', b'o'), delete(4, b'p')],
    );
    assert!(matches!(
        engine.prepare_correction(&overlap),
        Err(CorrectionError::Edit)
    ));
    // 完全重复的两个插入同样拒绝
    let duplicate = proposal(
        b"nihapxyz",
        b"nihapooyz",
        "你好",
        ni_hao(),
        vec![insert(5, b'o'), insert(5, b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&duplicate),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn from_mismatch_rejected() {
    let engine = typed("quanpin", b"nihap");
    // from 必须匹配原字节：偏移 4 是 p 不是 x
    let wrong_from = proposal(
        b"nihap",
        b"nihao",
        "你好",
        ni_hao(),
        vec![replace(4, b'x', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&wrong_from),
        Err(CorrectionError::Edit)
    ));
    // 替换的 from 与 to 相同是无效果编辑
    let no_op = proposal(
        b"nihap",
        b"nihap",
        "你好",
        ni_hao(),
        vec![replace(4, b'p', b'p')],
    );
    assert!(matches!(
        engine.prepare_correction(&no_op),
        Err(CorrectionError::Edit)
    ));
    // 编辑结果必须等于声明的纠正键串
    let mismatch = proposal(
        b"nihap",
        b"nihoo",
        "你好",
        ni_hao(),
        vec![replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&mismatch),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn edit_ratio_rejected() {
    // 4 × 2 次编辑 > 5 个原始键，比例超限
    let engine = typed("quanpin", b"nihap");
    let dense = proposal(
        b"nihap",
        b"ihao",
        "你好",
        ni_hao(),
        vec![delete(0, b'n'), replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&dense),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn prefix_mismatch_rejected() {
    // 声明的原始键串必须等于当前剩余键
    let engine = typed("quanpin", b"nihap");
    let drifted = proposal(
        b"nihan",
        b"nihao",
        "你好",
        ni_hao(),
        vec![replace(4, b'n', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&drifted),
        Err(CorrectionError::Binding)
    ));
    // 没有剩余键时任何非空原始键串都绑定不上
    let engine = correction_engine("quanpin");
    assert!(matches!(
        engine.prepare_correction(&nihao_proposal()),
        Err(CorrectionError::Binding)
    ));
}

#[test]
fn non_lowercase_keys_rejected() {
    // 撇号/音节边界操作不支持：原始键串含撇号即拒绝
    let engine = typed("quanpin", b"nih'p");
    let apostrophe = proposal(
        b"nih'p",
        b"nihao",
        "你好",
        ni_hao(),
        vec![replace(3, b'\'', b'a'), insert(4, b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&apostrophe),
        Err(CorrectionError::Edit)
    ));
    // 编辑写入的字节必须是 ASCII 小写
    let engine = typed("quanpin", b"nihap");
    let upper = proposal(
        b"nihap",
        b"nihaO",
        "你好",
        ni_hao(),
        vec![replace(4, b'p', b'O')],
    );
    assert!(matches!(
        engine.prepare_correction(&upper),
        Err(CorrectionError::Edit)
    ));
}

#[test]
fn half_syllable_rejected() {
    // 纠正键串 nih 只能切成 [ni] + 声母简拼 h，没有全 Exact 的 [ni hao] 路径
    let engine = typed("quanpin", b"nihx");
    let half = proposal(b"nihx", b"nih", "你好", ni_hao(), vec![delete(3, b'x')]);
    assert!(matches!(
        engine.prepare_correction(&half),
        Err(CorrectionError::Reading)
    ));
}

#[test]
fn oov_rejected() {
    // 重放与音节都对，但「昵昊」不在当前静态/用户词典
    let engine = typed("quanpin", b"nihap");
    let oov = proposal(
        b"nihap",
        b"nihao",
        "昵昊",
        ni_hao(),
        vec![replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&oov),
        Err(CorrectionError::Reading)
    ));
}

#[test]
fn capacity_limits_rejected() {
    // 纠正文本超过 1024 字节
    let engine = typed("quanpin", b"nihap");
    let long_text = proposal(
        b"nihap",
        b"nihao",
        &"你".repeat(342),
        ni_hao(),
        vec![replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&long_text),
        Err(CorrectionError::Capacity)
    ));
    // 声明音节超过 32 个
    let engine = typed("quanpin", b"nihap");
    let many_syllables = proposal(
        b"nihap",
        b"nihao",
        "你好",
        vec![syllable_id("ni").unwrap(); 33],
        vec![replace(4, b'p', b'o')],
    );
    assert!(matches!(
        engine.prepare_correction(&many_syllables),
        Err(CorrectionError::Capacity)
    ));
    // 纠正键串受 Engine max_keys（默认 48）限制：48 键插入 1 键后超长
    let engine = typed(
        "quanpin",
        b"nihapaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    );
    assert_eq!(engine.keys().len(), 48);
    let too_long = proposal(
        b"nihapaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        b"nihapaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "你好",
        ni_hao(),
        vec![insert(48, b'a')],
    );
    assert!(matches!(
        engine.prepare_correction(&too_long),
        Err(CorrectionError::Capacity)
    ));
}
