//! 纠错候选 commit + 学习验收（Task 2）。
//!
//! 覆盖：
//! - 选中的纠错只上屏一次，学习的是规范词与规范读音（绝不学习错键串/纠正键串等 AI 原始材料）；
//! - 仅登记 / 失效 token / 跨 Engine token 不产生任何 commit 与 on_commit；
//! - 前缀已上屏时，纠错候选接着消费**原始**剩余键，最终文本 = 实际前缀 + 纠正词；
//! - install 原子性（一个失效则全部不登记）、登记表容量与回收、截断满键不失效、epoch 变化使旧 token 失效。
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use engine::correction::{CorrectionError, CorrectionProposal, CorrectionToken, KeyboardEdit};
use engine::testkit::{CORRECTION_TSV, FakeLearner, LearnLog, correction_engine, user_dictionary};
use engine::{
    Base, Commit, Dictionary, Engine, EngineConfig, InputScheme, KeyEvent, SegmentSource,
    syllable_id,
};

fn replace(at: u16, from: u8, to: u8) -> KeyboardEdit {
    KeyboardEdit {
        at,
        from: Some(from),
        to: Some(to),
    }
}

fn syllables(names: &[&str]) -> Vec<u16> {
    names
        .iter()
        .map(|name| syllable_id(name).expect("valid syllable"))
        .collect()
}

/// 全拼：把 `nihap` 的末位 `p` 改成 `o`（错键 → 正确键），规范词 你好 / 规范读音 ni hao。
fn nihao_proposal() -> CorrectionProposal {
    CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".to_string(),
        syllables: syllables(&["ni", "hao"]),
        edits: vec![replace(4, b'p', b'o')],
    }
}

/// `niha` 末尾插入 `o` → `nihao`（用于 backspace 之后的有效 prepare）。
fn niha_insert_proposal() -> CorrectionProposal {
    CorrectionProposal {
        original_keys: b"niha".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".to_string(),
        syllables: syllables(&["ni", "hao"]),
        edits: vec![KeyboardEdit {
            at: 4,
            from: None,
            to: Some(b'o'),
        }],
    }
}

/// 剩余键 `hapo` 删第 3 位 `p` → `hao`，纠正词 好（前缀 你 已上屏的场景）。
fn hapo_delete_proposal() -> CorrectionProposal {
    CorrectionProposal {
        original_keys: b"hapo".to_vec(),
        corrected_keys: b"hao".to_vec(),
        text: "好".to_string(),
        syllables: syllables(&["hao"]),
        edits: vec![KeyboardEdit {
            at: 2,
            from: Some(b'p'),
            to: None,
        }],
    }
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

/// 带学习日志句柄的纠错引擎（log 克隆共享，装箱后仍可断言 on_commit）。
fn engine_with_log() -> (Engine, LearnLog) {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    (
        correction_engine("quanpin").with_learner(Box::new(learner)),
        log,
    )
}

fn commit_shape(commit: &Commit, expected: &[(&str, &[&str])], selected: bool) {
    let segments = &commit.segments;
    assert_eq!(
        segments.len(),
        expected.len(),
        "segment count must match: {segments:?}"
    );
    for (seg, (text, syllables)) in segments.iter().zip(expected) {
        assert_eq!(&seg.text, text);
        assert_eq!(seg.syllables, self::syllables(syllables));
        assert_eq!(seg.selected, selected);
        assert!(
            matches!(seg.source, SegmentSource::Static(_)),
            "correction commit must use the existing static candidate, got {:?}",
            seg.source
        );
    }
}

fn correction_engine_with_max_keys(max: &str) -> Engine {
    let dict = Dictionary::parse_tsv(CORRECTION_TSV).expect("fixture parses");
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.set("max_keys", max).expect("max_keys applies");
    Engine::new(Base::from_dictionary(dict), config)
}

/// 选中的纠错只上屏一次，学习的是规范词与规范读音；同一 token 复用不再产生新的 commit。
#[test]
fn selected_correction_learns_canonical_reading_once() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihap");

    let prepared = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare succeeds");
    let tokens = engine
        .install_corrections(vec![prepared])
        .expect("install succeeds");
    assert_eq!(tokens.len(), 1);
    let token: CorrectionToken = tokens[0];

    let frame = engine.select_correction(token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));

    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    let commit = &commits[0];
    commit_shape(commit, &[("你好", &["ni", "hao"])], true);
    assert!(commit.context.is_none());
    assert!(commit.joined.is_none());
    assert!(
        !commit.segments.iter().any(|seg| seg.text.contains("nihap")),
        "commit must not contain the wrong-key string"
    );

    // 同一 token 复用：不再产生 commit，也不再触发 on_commit。
    let replay = engine.select_correction(token);
    assert!(replay.commit.is_none());
    assert_eq!(log.commits().len(), 1);
}

/// 仅登记不产生 commit / on_commit；输入推进后旧 token 失效，select 也不产生 commit。
#[test]
fn install_only_and_stale_token_commit_nothing() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihap");

    let prepared = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare succeeds");
    let token = engine.install_corrections(vec![prepared]).expect("install")[0];

    // 登记本身不上屏、不学习。
    assert!(log.commits().is_empty());

    // 真实键入推进 revision，旧 token 失效。
    engine.handle(KeyEvent::Char(b'x'));
    assert_eq!(engine.keys(), b"nihapx");
    let frame = engine.select_correction(token);
    assert!(frame.commit.is_none());
    assert!(log.commits().is_empty());
    assert_eq!(
        engine.keys(),
        b"nihapx",
        "stale select must not touch composition"
    );
}

/// Prepared 与签发 Engine 绑定：跨实例 install 报 Binding；另一个 Engine 的 token
/// 在本 Engine 上选不中任何候选（Arc 身份 + 进程内唯一 token 双重保证）。
#[test]
fn prepared_and_token_are_bound_to_the_issuing_engine() {
    let (mut local, log) = engine_with_log();
    let mut other = correction_engine("quanpin");
    type_keys(&mut local, b"nihap");
    type_keys(&mut other, b"nihap");

    let local_prepared = local
        .prepare_correction(&nihao_proposal())
        .expect("local prepare");
    let other_prepared = other
        .prepare_correction(&nihao_proposal())
        .expect("other prepare");

    // 同样的键 / 同 revision / 同方案，但 Prepared 属于另一个实例：install 必须拒绝。
    let err = local
        .install_corrections(vec![other_prepared])
        .expect_err("foreign prepared must be rejected");
    assert!(matches!(err, CorrectionError::Binding));

    let local_token = local
        .install_corrections(vec![local_prepared])
        .expect("local install")[0];
    let other_token = other
        .install_corrections(vec![
            other
                .prepare_correction(&nihao_proposal())
                .expect("re-prepare"),
        ])
        .expect("other install")[0];
    assert_ne!(
        local_token.id(),
        other_token.id(),
        "tokens must be unique across Engine instances"
    );

    // 另一个 Engine 的真 token 在本 Engine 上选不中本地登记项。
    let frame = local.select_correction(other_token);
    assert!(frame.commit.is_none());
    assert!(log.commits().is_empty());
    let frame = other.select_correction(local_token);
    assert!(frame.commit.is_none());

    // 本地 token 正常上屏一次。
    let frame = local.select_correction(local_token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(log.commits().len(), 1);
}

/// 前缀已上屏时，纠错候选接着消费**原始**剩余键，最终文本 = 实际前缀 + 纠正词。
#[test]
fn preserves_selected_prefix_and_consumes_original_span() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihapo");

    // 部分上屏 `你`（消费前 2 键 ni），剩余键 hapo。
    let index = {
        let frame = engine.frame();
        frame
            .candidates
            .iter()
            .position(|c| c.key_span == 2 && engine.resolve(&c.text) == "你")
            .expect("prefix candidate 你 (span 2) must exist")
    };
    let frame = engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()));
    assert!(
        frame.commit.is_none(),
        "partial select does not finish commit"
    );
    assert_eq!(engine.keys(), b"hapo");

    let prepared = engine
        .prepare_correction(&hapo_delete_proposal())
        .expect("prepare for remaining keys");
    let token = engine.install_corrections(vec![prepared]).expect("install")[0];
    let frame = engine.select_correction(token);
    assert_eq!(
        frame.commit.as_deref(),
        Some("你好"),
        "final text must be the actual prefix plus the corrected word"
    );
    assert!(engine.keys().is_empty());

    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    let commit = &commits[0];
    commit_shape(commit, &[("你", &["ni"]), ("好", &["hao"])], true);
    // 本次合成之前没有上屏过词：context 为 None（前缀 你 是同一次 commit 的首段，不是上下文）。
    assert!(commit.context.is_none());
    let joined = commit.joined.as_ref().expect("joined word recorded");
    assert_eq!(joined.text, "你好");
    assert_eq!(joined.syllables, syllables(&["ni", "hao"]));
    assert!(joined.exists);
}

/// install 原子性：一批里有一个失效（prepare 后发生真实键状态变化），整批都不登记；
/// 之后用新 prepare 重试可以正常登记并上屏。
#[test]
fn install_is_atomic_when_any_prepared_is_stale() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihap");
    let stale = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare before edit");

    // 真实状态变化：backspace 删掉 p，剩余 niha。
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"niha");
    let fresh = engine
        .prepare_correction(&niha_insert_proposal())
        .expect("prepare after edit");

    let err = engine
        .install_corrections(vec![stale, fresh.clone()])
        .expect_err("one stale prepared must fail the whole batch");
    assert!(matches!(err, CorrectionError::Stale));

    // 整批未登记：用 fresh 单独 install 应成功并正常上屏。
    let token = engine
        .install_corrections(vec![fresh])
        .expect("retry with fresh prepared")[0];
    let frame = engine.select_correction(token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    commit_shape(&commits[0], &[("你好", &["ni", "hao"])], true);
}

/// 登记表容量上限 2；失效项在下一次 install 时回收后可继续登记。
#[test]
fn registry_capacity_and_reclaim_on_install() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihap");

    let first = engine.prepare_correction(&nihao_proposal()).expect("p1");
    let second = engine.prepare_correction(&nihao_proposal()).expect("p2");
    let third = engine.prepare_correction(&nihao_proposal()).expect("p3");

    // 单次 install 超过上限直接拒绝。
    let err = engine
        .install_corrections(vec![first.clone(), second.clone(), third.clone()])
        .expect_err("more than two proposals per install");
    assert!(matches!(err, CorrectionError::Capacity));

    let tokens = engine
        .install_corrections(vec![first, second])
        .expect("install two");
    assert_eq!(tokens.len(), 2);
    assert_ne!(tokens[0].id(), tokens[1].id());

    // 登记表已满：再登记一个报 Capacity。
    let err = engine
        .install_corrections(vec![third])
        .expect_err("registry is full");
    assert!(matches!(err, CorrectionError::Capacity));

    // 状态变化使已登记项失效；下一次 install 先回收，随后可以登记。
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"niha");
    let fourth = engine
        .prepare_correction(&niha_insert_proposal())
        .expect("p4");
    let token = engine
        .install_corrections(vec![fourth])
        .expect("reclaimed install")[0];
    let frame = engine.select_correction(token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(log.commits().len(), 1);
}

/// 满键截断不算键状态变化：revision 不推进，已登记 token 仍有效（不引入静默作废）。
#[test]
fn truncated_full_keys_do_not_invalidate_installed_token() {
    let (mut engine, log) = {
        let learner = FakeLearner::default();
        let log = learner.log.clone();
        (
            correction_engine_with_max_keys("5").with_learner(Box::new(learner)),
            log,
        )
    };
    type_keys(&mut engine, b"nihap");
    assert_eq!(engine.keys(), b"nihap");

    let prepared = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare at full keys");
    let token = engine.install_corrections(vec![prepared]).expect("install")[0];

    // 已满：第 6 键被截断（未消费），不推进 revision。
    let frame = engine.handle(KeyEvent::Char(b'x'));
    assert!(frame.truncated);
    assert_eq!(engine.keys(), b"nihap");

    let frame = engine.select_correction(token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(log.commits().len(), 1);
}

/// 用户词典 epoch 变化（学习侧换词典）推进 revision，使尚未使用的登记项失效；
/// 已发生的那次上屏不受影响（恰好一次 commit / on_commit）。
#[test]
fn user_dictionary_epoch_change_invalidates_remaining_tokens() {
    let learner = FakeLearner {
        on_commit_swap: Some(user_dictionary(&[("你好", "ni hao")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    let mut engine = correction_engine("quanpin").with_learner(Box::new(learner));
    type_keys(&mut engine, b"nihap");

    let first = engine.prepare_correction(&nihao_proposal()).expect("p1");
    let second = engine.prepare_correction(&nihao_proposal()).expect("p2");
    let tokens = engine
        .install_corrections(vec![first, second])
        .expect("install");

    let frame = engine.select_correction(tokens[0]);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(log.commits().len(), 1, "exactly one on_commit");

    // on_commit 期间 epoch+1 → revision 推进 → 第二个 token 失效。
    let frame = engine.select_correction(tokens[1]);
    assert!(frame.commit.is_none());
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn usage_select_correction_is_same_event_and_no_leak() {
    let (mut engine, _) = engine_with_log();
    type_keys(&mut engine, b"nihap");
    let prepared = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare");
    let token = engine
        .install_corrections(vec![prepared])
        .expect("install")
        .remove(0);
    let frame = engine.select_correction(token);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(frame.usage.as_ref().unwrap().usage.commits, 1);
    assert_eq!(engine.handle(KeyEvent::Escape).usage, None);
}

#[test]
fn no_commit_reaches_the_learner_without_a_real_select() {
    let (mut engine, log) = engine_with_log();
    type_keys(&mut engine, b"nihap");
    let prepared = engine
        .prepare_correction(&nihao_proposal())
        .expect("prepare");
    let tokens = engine.install_corrections(vec![prepared]).expect("install");
    engine.handle(KeyEvent::Escape);
    let frame = engine.select_correction(tokens[0]);
    assert!(frame.commit.is_none());
    assert!(log.commits().is_empty());
}
