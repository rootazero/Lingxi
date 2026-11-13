//! 请求样例的生产路径回归（设计 2026-11-12-l1-candidate-evidence §3，计划 Task 1）。
//!
//! 只表达用户给出的短词、句子和英文条目：小型可审计 fixture、`QuanPin`、无 learner、
//! 无网络/用户数据。断言覆盖候选文本与原始按键 span、部分选择的剩余 raw 后缀、Enter 的
//! 原始按键上屏，以及逐键输入中的候选不消失。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Dictionary, Engine, EngineConfig, EnglishIndex, Frame, InputScheme,
    KeyEvent,
};

/// 用户请求样例所需的最小词库；权重只为让目标顺序有意义，不复制任何外部词库。
const REQUESTED_TSV: &str = "\
想去字节上班\txiang qu zi jie shang ban\t9000
想去字节商办\txiang qu zi jie shang ban\t8000
想去自解上班\txiang qu zi jie shang ban\t7000
想去字节\txiang qu zi jie\t6000
想去\txiang qu\t5000
字节\tzi jie\t4000
上班\tshang ban\t5000
横向候选词\theng xiang hou xuan ci\t9000
横向后选词\theng xiang hou xuan ci\t8000
横向\theng xiang\t7000
横\theng\t6000
哼\theng\t5000
衡\theng\t4000
候选词\thou xuan ci\t3000
后选词\thou xuan ci\t2000
中国\tzhong guo\t9000
中共\tzhong gong\t8000
忠告\tzhong gao\t7000
中高\tzhong gao\t6000
重工\tzhong gong\t5000
微信\twei xin\t9000
完全可以用\twan quan ke yi\t9000
用中文\tyong zhong wen\t8000
北京大学\tbei jing da xue\t9000
深圳\tshen zhen\t9000
";

fn english() -> EnglishIndex {
    let mut resource = String::from(engine::ENGLISH_RESOURCE_HEADER);
    for (key, display) in [("github", "GitHub"), ("wechat", "WeChat")] {
        resource.push_str(&format!(
            "\n{key}\t{display}\t9000\tfixture\tfixture\tfixture"
        ));
    }
    EnglishIndex::from_bytes(resource.as_bytes()).unwrap()
}

fn base() -> Base {
    Base::from_dictionary(Dictionary::parse_tsv(REQUESTED_TSV).unwrap()).with_english(english())
}

/// 全拼引擎；`correction` 显式控制一次纠错是否参与候选。
fn engine(correction: bool) -> Engine {
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = correction;
    Engine::new(base(), config)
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
        .map(|candidate| engine.resolve(&candidate.text).to_string())
        .collect()
}

/// 逐键探针记录一条候选：解析后的文本、覆盖按键数与来源类型。
#[derive(Clone, Debug, PartialEq, Eq)]
struct ProbeCandidate {
    text: String,
    key_span: u16,
    kind: CandidateKind,
}

/// 逐键记录每个按键状态下的候选快照；只读 `Engine::handle` 的公共结果。
fn probe_states(engine: &mut Engine, keys: &str) -> Vec<Vec<ProbeCandidate>> {
    keys.bytes()
        .map(|key| {
            let frame = engine.handle(KeyEvent::Char(key));
            frame
                .candidates
                .iter()
                .map(|candidate| ProbeCandidate {
                    text: engine.resolve(&candidate.text).to_string(),
                    key_span: candidate.key_span,
                    kind: candidate.kind,
                })
                .collect()
        })
        .collect()
}

/// 逐键记录当时的候选文本，用于「出现后不无理由消失」的探针。
fn type_each_key(engine: &mut Engine, keys: &str) -> Vec<Vec<String>> {
    probe_states(engine, keys)
        .into_iter()
        .map(|state| state.into_iter().map(|candidate| candidate.text).collect())
        .collect()
}

/// 一次逐键稳定性窗口。
///
/// `stable_from` 是目标读法首次被完整覆盖的按键数（全拼，或最后一两个音节用简拼），
/// 从该状态到序列末尾，目标候选必须一直可见，覆盖按键数只能增长不能回退，来源类型不变。
/// 窗口之前允许临时出现后消失：末尾停在半个音节或无法切分成词弧时，词补全路径本来就不成立
/// （`core/crates/engine/src/candidates/completion.rs:8-12`）。
struct StabilityWindow {
    keys: &'static str,
    target: &'static str,
    stable_from: usize,
    kind: CandidateKind,
}

const STABILITY_WINDOWS: &[StabilityWindow] = &[
    // zhongg = zhong + g（g 是 guo 的简拼）；后续 uo 只是同一读法的合法延续。
    StabilityWindow {
        keys: "zhongguo",
        target: "中国",
        stable_from: 6,
        kind: CandidateKind::Word,
    },
    StabilityWindow {
        keys: "zhongguo",
        target: "中共",
        stable_from: 6,
        kind: CandidateKind::Word,
    },
    StabilityWindow {
        keys: "zhongguo",
        target: "忠告",
        stable_from: 6,
        kind: CandidateKind::Word,
    },
    StabilityWindow {
        keys: "zhongguo",
        target: "中高",
        stable_from: 6,
        kind: CandidateKind::Word,
    },
    StabilityWindow {
        keys: "zhongguo",
        target: "重工",
        stable_from: 6,
        kind: CandidateKind::Word,
    },
    // xiangqu = 想去 已完整；整句输入中它作为最短前缀一直保留。
    StabilityWindow {
        keys: "xiangquzijieshangban",
        target: "想去",
        stable_from: 7,
        kind: CandidateKind::Word,
    },
    // xiangquzijie = 想去字节 全拼完整；之后追加 shangban 不得丢掉该前缀。
    StabilityWindow {
        keys: "xiangquzijieshangban",
        target: "想去字节",
        stable_from: 12,
        kind: CandidateKind::Word,
    },
    // xiangquzijieshangb：shang 全拼 + b 简拼 ban，整句读法已完整；a/n 只是延长同一读法。
    StabilityWindow {
        keys: "xiangquzijieshangban",
        target: "想去字节上班",
        stable_from: 18,
        kind: CandidateKind::Word,
    },
    // hengxiang = 横向 全拼完整；houxuanci 追加后短词仍作前缀候选。
    StabilityWindow {
        keys: "hengxianghouxuanci",
        target: "横向",
        stable_from: 9,
        kind: CandidateKind::Word,
    },
    // 单字候选与词候选一样不得随追加键回退。
    StabilityWindow {
        keys: "hengxianghouxuanci",
        target: "横",
        stable_from: 4,
        kind: CandidateKind::Char,
    },
];

fn find(engine: &Engine, frame: &Frame, text: &str) -> Option<usize> {
    frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == text)
}

#[test]
fn xiangquzijieshangban_keeps_sentence_and_prefix_candidates() {
    let mut subject = engine(false);
    let frame = type_keys(&mut subject, "xiangquzijieshangban");
    let all = texts(&subject, &frame);
    assert_eq!(
        &all[..5],
        [
            "想去字节上班",
            "想去字节",
            "想去字节商办",
            "想去自解上班",
            "想去"
        ],
        "{all:?}"
    );

    let full = frame
        .candidates
        .iter()
        .find(|candidate| subject.resolve(&candidate.text) == "想去字节上班")
        .expect("整句候选存在");
    // 相同整词在文本去重后保留更强的静态身份。
    assert_eq!(full.kind, CandidateKind::Word);
    assert_eq!(usize::from(full.key_span), "xiangquzijieshangban".len());

    let prefix = frame
        .candidates
        .iter()
        .find(|candidate| subject.resolve(&candidate.text) == "想去字节")
        .expect("前半句候选存在");
    assert_eq!(usize::from(prefix.key_span), "xiangquzijie".len());
}

#[test]
fn selecting_xiangquzijieshangban_prefix_preserves_raw_suffix() {
    let mut subject = engine(false);
    let frame = type_keys(&mut subject, "xiangquzijieshangban");
    let at = find(&subject, &frame, "想去字节").expect("前半句候选存在");

    let frame = subject.handle(KeyEvent::Select(at as u32));
    assert!(frame.commit.is_none(), "部分候选不立即上屏");
    assert_eq!(subject.keys(), b"shangban", "剩余原始按键保持为后缀");

    // 后缀的正常候选结果由同一 fixture 的独立引擎给出，不写死排序。
    let suffix = {
        let mut probe = engine(false);
        let frame = type_keys(&mut probe, "shangban");
        texts(&probe, &frame).first().cloned().expect("后缀有候选")
    };
    assert_eq!(
        subject.handle(KeyEvent::Space).commit.as_deref(),
        Some(format!("想去字节{suffix}").as_str())
    );
}

#[test]
fn hengxianghouxuanci_orders_sentence_prefix_and_character_candidates() {
    let mut subject = engine(false);
    let frame = type_keys(&mut subject, "hengxianghouxuanci");
    let all = texts(&subject, &frame);
    assert_eq!(
        &all[..6],
        ["横向候选词", "横向", "横向后选词", "横", "哼", "衡"],
        "{all:?}"
    );
}

#[test]
fn zhongg_completion_remains_visible_as_keys_are_added() {
    let mut subject = engine(false);
    let states = type_each_key(&mut subject, "zhongg");
    let all = states.last().expect("至少一个按键状态");
    for target in ["中国", "中共", "忠告", "中高", "重工"] {
        assert!(
            all.contains(&target.to_string()),
            "{target} 在 zhongg 缺失：{all:?}"
        );
    }

    // 一旦出现，后续合法键状态不得无理由消失。
    for target in ["中国", "中共", "忠告", "中高", "重工"] {
        let first = states
            .iter()
            .position(|state| state.contains(&target.to_string()))
            .unwrap_or_else(|| panic!("{target} 从未出现，最终候选 {all:?}"));
        assert!(
            states[first..]
                .iter()
                .all(|state| state.contains(&target.to_string())),
            "{target} 在第 {first} 键后消失：{states:?}"
        );
    }
}

#[test]
fn candidate_probe_keeps_targets_visible_across_appended_keys() {
    for window in STABILITY_WINDOWS {
        let mut subject = engine(false);
        let states = probe_states(&mut subject, window.keys);
        assert_eq!(
            states.len(),
            window.keys.len(),
            "{}：每个按键应记录一个状态",
            window.target
        );
        for (typed, state) in states
            .iter()
            .enumerate()
            .map(|(index, state)| (index + 1, state))
            .skip(window.stable_from - 1)
        {
            let keys = &window.keys[..typed];
            let Some(candidate) = state
                .iter()
                .find(|candidate| candidate.text == window.target)
            else {
                panic!("{} 在 {typed} 键（{keys}）后消失：{state:?}", window.target);
            };
            assert_eq!(
                candidate.kind, window.kind,
                "{} 在 {typed} 键（{keys}）后来源类型改变",
                window.target,
            );
            assert!(
                usize::from(candidate.key_span) <= typed,
                "{} 在 {typed} 键（{keys}）后覆盖 {} 个按键",
                window.target,
                candidate.key_span,
            );
            if typed == window.stable_from {
                continue;
            }
            let Some(previous) = states[typed - 2]
                .iter()
                .find(|previous| previous.text == window.target)
            else {
                panic!("{} 在 {} 键后消失", window.target, typed - 1);
            };
            assert!(
                candidate.key_span >= previous.key_span,
                "{} 在 {typed} 键（{keys}）后覆盖从 {} 回退到 {}",
                window.target,
                previous.key_span,
                candidate.key_span,
            );
        }
    }
}

#[test]
fn english_display_spelling_is_used_for_exact_and_prefix_candidates() {
    let mut exact = engine(false);
    let frame = type_keys(&mut exact, "wechat");
    let at = find(&exact, &frame, "WeChat")
        .unwrap_or_else(|| panic!("wechat 未召回 WeChat：{:?}", texts(&exact, &frame)));
    assert_eq!(frame.candidates[at].kind, CandidateKind::English);
    assert_eq!(usize::from(frame.candidates[at].key_span), "wechat".len());
    assert_eq!(exact.keys(), b"wechat", "原始按键保持小写");
    assert_eq!(
        exact.handle(KeyEvent::Select(at as u32)).commit.as_deref(),
        Some("WeChat")
    );

    let mut prefix = engine(false);
    let frame = type_keys(&mut prefix, "githu");
    let at = find(&prefix, &frame, "GitHub")
        .unwrap_or_else(|| panic!("githu 未召回 GitHub：{:?}", texts(&prefix, &frame)));
    assert_eq!(frame.candidates[at].kind, CandidateKind::English);
    assert_eq!(usize::from(frame.candidates[at].key_span), "githu".len());
    assert_eq!(prefix.keys(), b"githu", "原始按键保持小写");
    assert_eq!(
        prefix.handle(KeyEvent::Select(at as u32)).commit.as_deref(),
        Some("GitHub")
    );
}

#[test]
fn swapped_full_pinyin_recovers_weixni_and_zhognguo() {
    for (keys, text) in [("weixni", "微信"), ("zhognguo", "中国")] {
        let mut subject = engine(true);
        let frame = type_keys(&mut subject, keys);
        let at = find(&subject, &frame, text)
            .unwrap_or_else(|| panic!("{keys} 未召回 {text}：{:?}", texts(&subject, &frame)));
        assert_eq!(
            usize::from(frame.candidates[at].key_span),
            keys.len(),
            "纠错候选仍用原始按键 span"
        );

        // Enter 必须上屏原始按键，不静默提交纠正文本。
        let mut raw = engine(true);
        type_keys(&mut raw, keys);
        let commit = raw.handle(KeyEvent::Enter).commit;
        assert_eq!(commit.as_deref(), Some(keys));
        assert_ne!(commit.as_deref(), Some(text));
    }
}

#[test]
fn mixed_full_pinyin_and_initials_recall_wanqky_and_yongzwen() {
    for (keys, text) in [("wanqky", "完全可以用"), ("yongzwen", "用中文")] {
        let mut subject = engine(false);
        let frame = type_keys(&mut subject, keys);
        let at = find(&subject, &frame, text)
            .unwrap_or_else(|| panic!("{keys} 未召回 {text}：{:?}", texts(&subject, &frame)));
        assert_eq!(
            usize::from(frame.candidates[at].key_span),
            keys.len(),
            "混合输入候选覆盖全部原始键"
        );
    }
}

#[test]
fn initials_recall_bjdx_and_sz() {
    for (keys, text) in [("bjdx", "北京大学"), ("sz", "深圳")] {
        let mut subject = engine(false);
        let frame = type_keys(&mut subject, keys);
        let at = find(&subject, &frame, text)
            .unwrap_or_else(|| panic!("{keys} 未召回 {text}：{:?}", texts(&subject, &frame)));
        assert_eq!(
            usize::from(frame.candidates[at].key_span),
            keys.len(),
            "简拼候选覆盖全部原始键"
        );
    }
}
