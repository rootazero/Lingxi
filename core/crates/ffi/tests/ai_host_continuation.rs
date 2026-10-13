//! Task 4 切片 4d：ContinuationAccept 先消费 nonce、Engine 恰一次选择并逐字节核对实际 commit、
//! suffix 不进 Learner、L1Commit 回执不重放、四参 deliver 用物理 now_ms。
//!
//! 契约：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` §4.1、§6
//! （ContinuationAccept / L1Commit）、§9（deliver 物理时间）、§11.3。实际 commit 与
//! expected_commit 不等（Mismatch）在公开 ABI 下不可构造，白盒测试在 `ai_host::accept`。
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use std::path::Path;

use ffi::abi::LxStatus;
use ffi::host::lx_host_persist;

use ai_host_support::{
    APPLY_DECISION_KIND, CONTINUATION_ACCEPT_KIND, CONTINUATION_READY_KIND,
    CONTINUATION_REQUEST_KIND, HostHandle, L1_COMMIT_KIND, OwnedEffect, RANK_DEADLINE_TIMER,
    RANK_PREPARED_KIND, RANK_WAKE_KIND, RESULT_CONTINUATION, RESULT_RANK, STALE_DROPPED_KIND,
    STATUS_FAILURE, STATUS_SUCCESS, TIMER_KIND, ai_process, continuation_success, deliver,
    failure_payload, fire, frame_commit, frame_texts, key_input_wake, l1_commit_payload,
    noop_refresh, only, rank_requests, rank_snapshot, rank_success, select_event, space_event,
    track_a, type_keys, typed_host, typed_host_with,
};

const SUFFIX: &str = "吗";

/// 续写已就绪的 host：nihao → 选「你」部分上屏 → KeyInput → wake → rank 失败 →
/// 续写请求 → 续写成功 → ContinuationReady。
struct Ready {
    host: HostHandle,
    ready: OwnedEffect,
    top: String,
}

fn ready_after_partial_commit(host: HostHandle) -> Ready {
    let (host, _) = typed_host_with(host, b"nihao", true);
    let texts = unsafe { frame_texts(track_a(host.0, &noop_refresh())) };
    let ni = texts
        .iter()
        .position(|t| t == "你")
        .expect("nihao 候选含 你") as u32;
    let frame = track_a(host.0, &select_event(ni));
    let frame_generation = unsafe { (*frame).generation };
    let effects = fire(&host, &key_input_wake(&host, 2, frame_generation, 50));
    let request = rank_requests(&effects)[0].clone();
    let top = rank_snapshot(&request).candidates[0].text.clone();
    let failure = failure_payload(1);
    let (_, effects) = deliver(
        host.0,
        &request,
        RESULT_RANK,
        STATUS_FAILURE,
        1,
        &failure,
        200,
    );
    let cont = only(&effects, CONTINUATION_REQUEST_KIND);
    let success = continuation_success(SUFFIX);
    let (status, effects) = deliver(
        host.0,
        &cont,
        RESULT_CONTINUATION,
        STATUS_SUCCESS,
        0,
        &success,
        300,
    );
    assert_eq!(status, LxStatus::Ok);
    let ready = only(&effects, CONTINUATION_READY_KIND);
    Ready { host, ready, top }
}

impl Ready {
    fn nonce(&self) -> u64 {
        self.ready.continuation().nonce
    }

    fn accept_with(&self, nonce: u64) -> Vec<OwnedEffect> {
        let mut identity = self.ready.identity;
        identity.apply_nonce = nonce;
        let payload = self.ready.accept_payload(nonce);
        let (status, effects) = ai_process(
            self.host.0,
            identity,
            CONTINUATION_ACCEPT_KIND,
            400,
            &payload,
        );
        assert_eq!(status, LxStatus::Ok);
        effects
    }

    fn accept(&self) -> Vec<OwnedEffect> {
        self.accept_with(self.nonce())
    }

    fn composing(&self) -> bool {
        let frame = track_a(self.host.0, &noop_refresh());
        unsafe { (*frame).preedit_count > 0 }
    }
}

fn decisions(effects: &[OwnedEffect]) -> usize {
    effects
        .iter()
        .filter(|e| e.kind == APPLY_DECISION_KIND)
        .count()
}

#[test]
fn accept_selects_once_and_publishes_the_actual_commit_with_suffix() {
    let r = ready_after_partial_commit(HostHandle::new());
    let expected = format!("你{}", r.top);
    assert_eq!(r.ready.continuation().anchor.expected_commit, expected);
    assert!(r.composing());
    let decision = only(&r.accept(), APPLY_DECISION_KIND);
    assert_eq!(decision.arg0, 1, "PublicationMode::Continuation");
    assert_eq!(decision.arg1, r.nonce(), "arg1 是被消费的 nonce");
    let record = decision.continuation();
    assert_eq!(
        record.anchor.expected_commit, expected,
        "实际 Engine commit（含已选前缀）"
    );
    assert_eq!(record.suffix, SUFFIX);
    assert!(!r.composing(), "Engine 正常选择结束组成");
}

#[test]
fn unknown_nonce_is_rejected_before_any_selection() {
    let r = ready_after_partial_commit(HostHandle::new());
    let effects = r.accept_with(r.nonce() + 1);
    assert_eq!(decisions(&effects), 0);
    assert!(r.composing(), "未知 nonce 在选择前拒绝，组成不动");
    assert_eq!(decisions(&r.accept()), 1, "被拒的伪 nonce 不消耗真 nonce");
}

#[test]
fn repeated_accept_never_reselects() {
    let r = ready_after_partial_commit(HostHandle::new());
    assert_eq!(decisions(&r.accept()), 1);
    let frame = type_keys(r.host.0, b"wo");
    let before = unsafe { (*frame).generation };
    assert_eq!(decisions(&r.accept()), 0, "nonce 一次性");
    let after = track_a(r.host.0, &noop_refresh());
    unsafe {
        assert_eq!(
            (*after).generation,
            before,
            "重复 accept 不触发 Engine 选择"
        );
        assert!((*after).preedit_count > 0, "新组成保持");
    }
}

fn learned_files(dir: &Path) -> Vec<(String, Vec<u8>)> {
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|entry| {
            let entry = entry.unwrap();
            let name = entry.file_name().to_string_lossy().into_owned();
            (name, std::fs::read(entry.path()).unwrap())
        })
        .collect();
    files.sort();
    files
}

#[test]
fn accept_learns_exactly_like_one_normal_selection_and_never_the_suffix() {
    let control_dir = tempfile::tempdir().unwrap();
    let control = HostHandle::with_learn(control_dir.path());
    let frame = type_keys(control.0, b"nihao");
    let texts = unsafe { frame_texts(frame) };
    let ni = texts.iter().position(|t| t == "你").unwrap() as u32;
    track_a(control.0, &select_event(ni));
    let committed = unsafe { frame_commit(track_a(control.0, &space_event())) };
    assert_eq!(unsafe { lx_host_persist(control.0) }, LxStatus::Ok);

    let accepted_dir = tempfile::tempdir().unwrap();
    let r = ready_after_partial_commit(HostHandle::with_learn(accepted_dir.path()));
    assert_eq!(committed, format!("你{}", r.top), "对照组提交同一文本");
    assert_eq!(decisions(&r.accept()), 1);
    assert_eq!(unsafe { lx_host_persist(r.host.0) }, LxStatus::Ok);

    let control_files = learned_files(control_dir.path());
    assert!(!control_files.is_empty());
    assert_eq!(
        learned_files(accepted_dir.path()),
        control_files,
        "接受续写的学习结果与一次正常选择逐字节相同"
    );
    for (name, bytes) in &control_files {
        assert!(
            !String::from_utf8_lossy(bytes).contains(SUFFIX),
            "{name} 不得含 suffix"
        );
    }
}

#[test]
fn l1_commit_receipts_never_replay_selection_or_publication() {
    let r = ready_after_partial_commit(HostHandle::new());
    assert_eq!(decisions(&r.accept()), 1);
    let frame = type_keys(r.host.0, b"wo");
    let before = unsafe { (*frame).generation };
    for outcome in [1, 2] {
        let payload = l1_commit_payload(2, outcome, 1);
        let (status, effects) =
            ai_process(r.host.0, r.ready.identity, L1_COMMIT_KIND, 500, &payload);
        assert_eq!(status, LxStatus::Ok);
        assert_eq!(decisions(&effects), 0, "失败/未知回执不重放发布");
    }
    let after = track_a(r.host.0, &noop_refresh());
    assert_eq!(unsafe { (*after).generation }, before, "回执不重做选择");
}

/// ni → wake → RankRequest 与其 rank deadline wake。
fn rank_in_flight() -> (HostHandle, OwnedEffect, OwnedEffect) {
    let (host, frame_generation) = typed_host(b"ni");
    let effects = fire(&host, &key_input_wake(&host, 2, frame_generation, 50));
    let request = rank_requests(&effects)[0].clone();
    let deadline = effects
        .iter()
        .find(|e| e.kind == RANK_WAKE_KIND && e.arg0 == RANK_DEADLINE_TIMER)
        .expect("rank deadline")
        .clone();
    (host, request, deadline)
}

fn identity_order(request: &OwnedEffect) -> Vec<u8> {
    let ids: Vec<u64> = rank_snapshot(request)
        .candidates
        .iter()
        .map(|c| c.stable_id)
        .collect();
    rank_success(&ids)
}

#[test]
fn result_delivered_at_its_deadline_is_stale_even_before_the_timer() {
    let (host, request, deadline) = rank_in_flight();
    let payload = identity_order(&request);
    let (status, effects) = deliver(
        host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        deadline.arg1,
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        only(&effects, STALE_DROPPED_KIND).arg1,
        request.identity.request_id
    );
    assert!(effects.iter().all(|e| e.kind != RANK_PREPARED_KIND));
}

#[test]
fn result_before_the_timer_publishes_and_the_late_timer_is_inert() {
    let (host, request, deadline) = rank_in_flight();
    let payload = identity_order(&request);
    let now = deadline.arg1 - 1;
    let (_, effects) = deliver(
        host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        now,
    );
    only(&effects, RANK_PREPARED_KIND);
    let (identity, timer, at) = deadline.timer();
    let (status, effects) = ai_process(host.0, identity, TIMER_KIND, at, &timer);
    assert_eq!(status, LxStatus::Ok);
    assert!(
        effects.is_empty(),
        "已交付请求的到期 Timer 不再取消或发布: {effects:?}"
    );
}
