//! 各内建双拼表的仓库级验收（阶段 B）。
//!
//! 这里不重复每张表的「键位与公开表一致」断言（那些在各表模块里），而是检查**每张表的
//! 完整音节空间**：每个音节都能编码成两键、两键都能解回同一音节，唯一的例外是与别的音节
//! 共用同一对键的**真实冲突**——冲突必须逐个列举，不允许静默跳过，也不允许在冲突时随便
//! 选一个当答案。
//!
//! 声明：本测试只覆盖 pinyin crate 内的键位 → 音节映射。宿主是否把 `;` 送给输入法、
//! 引擎如何组边，都不在这里断言，本 crate 不声称 `;` 方案端到端可用。

use pinyin::shuangpin::{BUILTIN_TABLES, table_for_name};
use pinyin::{
    Edge, EdgeOptions, InputScheme, SYLLABLE_COUNT, SYLLABLES, SpellingKind, SyllableSpec,
    syllable_id,
};

/// 与另一个音节共用同一对键的音节：(本音节, 该键对实际解出的音节)。
///
/// 目前只有 `lo`：它的韵母 `o` 与 `uo` 共用一个键，而 `uo` 在音节表里优先，于是 `lo`
/// 的键对总是解成 `luo`。这是「两键一音节」在真实键位上的固有歧义，不是可以靠换键位
/// 消除的 bug；若要区分只能改方案（例如给 `lo` 单独开零声母式写法），本阶段不做。
const SHARED_KEY_PAIRS: &[(&str, &str)] = &[("lo", "luo")];

fn must_syllable(text: &str) -> u16 {
    syllable_id(text).unwrap_or_else(|| panic!("missing syllable fixture: {text}"))
}

fn must_scheme(name: &str) -> InputScheme {
    InputScheme::by_name(name).unwrap_or_else(|| panic!("missing scheme fixture: {name}"))
}

#[test]
fn every_syllable_round_trips_or_is_a_declared_key_share() {
    assert_eq!(SYLLABLES.len(), SYLLABLE_COUNT);
    for (name, table) in BUILTIN_TABLES {
        let mut shares = Vec::new();
        for id in 0..SYLLABLE_COUNT as u16 {
            let text = SYLLABLES[usize::from(id)];
            let keys = table
                .encode(id)
                .unwrap_or_else(|| panic!("{name}: 音节 {text} 无法编码成两键"));
            assert!(
                table.is_legal_key(keys[0]) && table.is_legal_key(keys[1]),
                "{name}: {text} 编码用了非法键 {:?}",
                String::from_utf8_lossy(&keys)
            );
            match table.decode_pair(keys[0], keys[1]) {
                Some(back) if back == id => {}
                Some(other) => {
                    let other_text = SYLLABLES[usize::from(other)];
                    shares.push((text, other_text));
                    assert!(
                        SHARED_KEY_PAIRS.contains(&(text, other_text)),
                        "{name}: {text}({}) 与 {other_text} 共用键对 {}，未在 SHARED_KEY_PAIRS 声明",
                        String::from_utf8_lossy(&keys),
                        String::from_utf8_lossy(&keys),
                    );
                    continue;
                }
                None => panic!(
                    "{name}: {text} 编码成 {} 后解不出音节",
                    String::from_utf8_lossy(&keys)
                ),
            }
            // 反过来：从键对出发必须能落到音节，且是同一个。
            assert!(table.decode_pair(keys[0], keys[1]).is_some());
        }
        // 每个方案都要真的撞上那个真实冲突，否则说明这张表的键位根本不是公开表。
        assert_eq!(shares, SHARED_KEY_PAIRS.to_vec(), "{name} 的冲突集合不对");
    }
}

#[test]
fn zero_initial_spellings_are_unique_per_syllable() {
    // 零声母表里的「键对 → 音节」必须一一对应：同一键对写两个音节就无法解码。
    for (name, table) in BUILTIN_TABLES {
        let mut pairs: Vec<[u8; 2]> = Vec::new();
        let mut texts: Vec<&str> = Vec::new();
        for (keys, text) in table.zero_initial {
            assert!(
                !pairs.contains(keys),
                "{name}: 零声母键对 {} 重复",
                String::from_utf8_lossy(keys)
            );
            // 同一音节允许登记多条写法（第一条为 encode 主写法）；键对必须唯一，
            // 否则解码会永远落到第一条上，后面的写法就是死的。
            pairs.push(*keys);
            if !texts.contains(text) {
                texts.push(*text);
                let id = must_syllable(text);
                assert_eq!(
                    table.encode(id),
                    Some(*keys),
                    "{name}: {text} 的 encode 主写法不是零声母表里的第一条"
                );
            }
            assert_eq!(
                table.decode_pair(keys[0], keys[1]),
                syllable_id(text),
                "{name}: 零声母 {} 解不出 {text}",
                String::from_utf8_lossy(keys)
            );
        }
        // 12 个零声母音节：a ai an ang ao e ei en eng er o ou
        for text in [
            "a", "ai", "an", "ang", "ao", "e", "ei", "en", "eng", "er", "o", "ou",
        ] {
            assert!(texts.contains(&text), "{name}: 零声母音节 {text} 没有键位");
        }
    }
}

#[test]
fn distinguishing_keys_differ_by_scheme() {
    // 同一音节在不同方案里的键位不同——证明这些表不是同一张表换了名字。
    let cases = [
        // 顺序＝BUILTIN_TABLES：小鹤 / 自然码 / 微软 / 搜狗 / ABC / 加加 / 紫光
        ("zha", ["va", "va", "va", "va", "aa", "va", "ua"]),
        ("chi", ["ii", "ii", "ii", "ii", "ei", "ui", "ai"]),
        ("shi", ["ui", "ui", "ui", "ui", "vi", "ii", "ii"]),
        ("jue", ["jt", "jt", "jt", "jt", "jm", "jx", "jn"]),
        ("lve", ["lt", "lt", "lt", "lt", "lm", "lx", "ln"]),
        ("lv", ["lv", "lv", "ly", "ly", "lv", "lv", "lv"]),
    ];
    for (text, per_scheme) in cases {
        let id = must_syllable(text);
        for ((name, table), keys) in BUILTIN_TABLES.iter().zip(per_scheme) {
            assert_eq!(
                table
                    .encode(id)
                    .map(|k| String::from_utf8_lossy(&k).into_owned()),
                Some(keys.to_string()),
                "{name}: {text} 的键位不对"
            );
        }
    }
}

#[test]
fn odd_and_unreachable_keys_fall_back_without_guessing() {
    for (name, table) in BUILTIN_TABLES {
        // 单键：不是完整音节，只给声母范围（`decode_single`），不成对解码。
        assert!(table.decode_single(b'h').is_some(), "{name}");
        // 空白 / 数字 / 未登记标点一律非法，不管方案是否用分号。
        for bad in *b" 1A',." {
            assert!(!table.is_legal_key(bad), "{name}: {bad:?} 不该是合法键");
            assert_eq!(table.decode_pair(bad, b'a'), None, "{name}");
            assert_eq!(table.decode_pair(b'a', bad), None, "{name}");
            assert_eq!(table.decode_single(bad), None, "{name}");
        }
        // 每张表都存在解不出的键对（不得把什么两键都硬塞成音节）。
        assert!(
            (b'a'..=b'z').any(|a| (b'a'..=b'z').any(|b| table.decode_pair(a, b).is_none())),
            "{name}: 没有任何非法键对？"
        );
    }
}

#[test]
fn semicolon_is_a_legal_key_only_where_the_scheme_uses_it() {
    for (name, table) in BUILTIN_TABLES {
        let expected = matches!(*name, "microsoft" | "sogou" | "ziguang");
        assert_eq!(table.uses_semicolon(), expected, "{name}");
        assert_eq!(table.is_legal_key(b';'), expected, "{name}");
        // 分号单独按键永远不是音节：宿主要么把它当自己的按键，要么当无效键，
        // 不能被静默吞进某个音节。
        assert_eq!(table.decode_single(b';'), None, "{name}");
        // `;` 开头的两键只有 `;` + 韵母 的形态；`;;` 不是音节。
        assert_eq!(table.decode_pair(b';', b';'), None, "{name}");
        if expected {
            assert_eq!(table.decode_pair(b';', b'a'), None, "{name}");
            assert!(table.decode_pair(b'm', b';').is_some(), "{name}");
        } else {
            assert_eq!(table.decode_pair(b'm', b';'), None, "{name}");
        }
    }
}

#[test]
fn input_scheme_by_name_covers_all_tables_and_unknown_is_none() {
    for (name, _) in BUILTIN_TABLES {
        let scheme = InputScheme::by_name(name)
            .unwrap_or_else(|| panic!("{name} 未注册到 InputScheme::by_name"));
        assert_eq!(scheme.canonical_name(), Some(*name));
        assert_eq!(scheme.protocol_key(), *name);
    }
    assert_eq!(
        InputScheme::by_name("quanpin").and_then(|s| s.canonical_name()),
        Some("quanpin")
    );
    for unknown in ["", "nope", "XIAOHE", "xiaohe ", "ziguang2", "shurufa"] {
        assert!(InputScheme::by_name(unknown).is_none(), "{unknown:?}");
        assert!(table_for_name(unknown).is_none(), "{unknown:?}");
    }
}

#[test]
fn edges_are_produced_for_every_scheme_without_panicking() {
    let plain = EdgeOptions::PLAIN;
    for (name, table) in BUILTIN_TABLES {
        let scheme = must_scheme(name);
        let keys = table
            .encode(must_syllable("hao"))
            .unwrap_or_else(|| panic!("{name}: hao has no encoding"));
        let edges = scheme.edges_at(&keys, 0, &plain);
        assert_eq!(edges.len(), 1, "{name}");
        assert_eq!(edges[0].len, 2);
        assert_eq!(
            edges[0].spec,
            pinyin::SyllableSpec::exact(must_syllable("hao"))
        );
        // 末尾单键：简拼边，不是音节。
        let single = scheme.edges_at(&keys[..1], 0, &plain);
        assert_eq!(single.len(), 1, "{name}");
        assert_eq!(single[0].len, 1);
        // 越界 / 空输入不 panic。
        assert!(scheme.edges_at(&keys, keys.len(), &plain).is_empty());
        assert!(scheme.edges_at(b"", 0, &plain).is_empty());
        assert!(scheme.edges_at(&keys, usize::MAX, &plain).is_empty());
    }
}

#[test]
fn edges_preserve_separator_and_pair_raw_spans() {
    let xiaohe = must_scheme("xiaohe");
    let plain = EdgeOptions::PLAIN;

    let ni = xiaohe.edges_at(b"ni'hc", 0, &plain);
    assert_eq!(ni.len(), 1);
    assert_eq!(ni[0].spec, SyllableSpec::exact(must_syllable("ni")));
    assert_eq!(ni[0].kind, SpellingKind::Exact);
    assert_eq!(ni[0].len, 3, "ni must consume its trailing separator");

    let hao = xiaohe.edges_at(b"ni'hc", 3, &plain);
    assert_eq!(hao.len(), 1);
    assert_eq!(hao[0].spec, SyllableSpec::exact(must_syllable("hao")));
    assert_eq!(hao[0].kind, SpellingKind::Exact);
    assert_eq!(hao[0].len, 2);
    assert!(
        xiaohe
            .edges_at(b"ni'hc", 2, &plain)
            .iter()
            .all(|edge| edge.spec.is_separator()),
        "the absorbed separator at offset 2 cannot start a syllable arc"
    );

    let trailing = xiaohe.edges_at(b"hc'", 0, &plain);
    assert_eq!(trailing.len(), 1);
    assert_eq!(trailing[0].spec, SyllableSpec::exact(must_syllable("hao")));
    assert_eq!(trailing[0].len, 3);

    assert_eq!(
        xiaohe.edges_at(b"'", 0, &plain),
        vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }]
    );
}

#[test]
fn edges_keep_invalid_pair_correction_with_the_same_raw_span() {
    let xiaohe = must_scheme("xiaohe");
    assert!(xiaohe.edges_at(b"ap", 0, &EdgeOptions::PLAIN).is_empty());
    assert!(xiaohe.edges_at(b"ap'", 0, &EdgeOptions::PLAIN).is_empty());

    let correction = EdgeOptions {
        correction: true,
        ..EdgeOptions::PLAIN
    };
    for (keys, consumed) in [(b"ap".as_slice(), 2), (b"ap'".as_slice(), 3)] {
        let edges = xiaohe.edges_at(keys, 0, &correction);
        assert!(
            edges.iter().all(|edge| edge.kind != SpellingKind::Exact),
            "invalid exact pair must not invent an Exact edge: {edges:?}"
        );
        let ao = edges
            .iter()
            .find(|edge| edge.spec == SyllableSpec::exact(must_syllable("ao")))
            .unwrap_or_else(|| panic!("p → o correction must produce ao: {edges:?}"));
        assert_eq!(ao.kind, SpellingKind::Correction);
        assert_eq!(ao.len, consumed);
    }
}

#[test]
fn display_decoding_keeps_raw_keys_for_odd_and_invalid_input() {
    // 显示只做解码展示；不合法 / 落单的按键原样保留，且不改变上屏用的原始按键语义。
    for (name, _) in BUILTIN_TABLES {
        let scheme = must_scheme(name);
        assert_eq!(scheme.display_pinyin(b""), "", "{name}");
        assert_eq!(scheme.display_pinyin(b"h"), "h", "{name}");
        assert_eq!(scheme.display_pinyin(b"1"), "1", "{name}");
        assert_eq!(scheme.display_pinyin(b"  "), "  ", "{name}");
        // 奇数长度：成对的解码，落单的原样保留。
        let half = scheme.display_pinyin(b"hch");
        assert!(half.ends_with('h'), "{name}: {half}");
        // 全拼方案不受影响。
        assert_eq!(InputScheme::QuanPin.display_pinyin(b"ni'hao"), "ni'hao");
    }
    // 小鹤保持历史行为：uu = shu；显式分隔符保留，但不能参与机械两键分组。
    let xiaohe = must_scheme("xiaohe");
    assert_eq!(xiaohe.display_pinyin(b"uurufa"), "shurufa");
    assert_eq!(xiaohe.display_pinyin(b"uuruf"), "shuruf");
    assert_eq!(xiaohe.display_pinyin(b"ni'hc"), "ni'hao");
    assert_eq!(xiaohe.display_pinyin(b"hc'"), "hao'");
    assert_eq!(xiaohe.display_pinyin(b"ni''hc"), "ni''hao");
    assert_eq!(xiaohe.display_pinyin(b"'hc"), "'hao");
    assert_eq!(xiaohe.display_pinyin(b"hch"), "haoh");
    assert_eq!(xiaohe.display_pinyin(b"ap"), "ap");
}
