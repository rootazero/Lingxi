//! Task 4 切片 4c：OrderInstall 原子安装、publication ack 闸门与真实 display→base 选择。
//!
//! 契约：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` §4.1、§6
//! （OrderInstall/OrderPublished）、§7（RankPrepared/RankInstalled）、§11.3；安装不推进
//! host generation 的裁决见 `docs/decisions/2026-10-12-macos-track-bc-t4-scope-exception.md`
//! 「补充：4c」。
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use ffi::abi::LxStatus;

use ai_host_support::{
    CONTINUATION_REQUEST_KIND, HostHandle, ORDER_INSTALL_KIND, ORDER_PUBLISHED_KIND, OwnedEffect,
    RANK_INSTALLED_KIND, RANK_PREPARED_KIND, RESULT_RANK, STATUS_FAILURE, STATUS_SUCCESS,
    WireSnapshot, ai_process, all_slice_texts, deliver, failure_payload, fire, frame_commit,
    frame_texts, join, key_input_wake, move_selection_event, noop_refresh, only,
    order_install_payload, order_published_payload, rank_requests, rank_snapshot, rank_success,
    schema, select_event, set_view, space_event, track_a, typed_host_with, u32le, u64le,
};

/// 已键入 ni 并完成 wake 的 host：返回句柄、KeyInput 时的帧 generation、RankRequest 与其 snapshot。
struct Ranked {
    host: HostHandle,
    frame_generation: u64,
    request: OwnedEffect,
    snapshot: WireSnapshot,
}

fn ranked(continuation: bool) -> Ranked {
    let (host, frame_generation) = typed_host_with(HostHandle::new(), b"ni", continuation);
    ranked_on(host, frame_generation)
}

fn ranked_on(host: HostHandle, frame_generation: u64) -> Ranked {
    let wake = key_input_wake(&host, 2, frame_generation, 50);
    let effects = fire(&host, &wake);
    let request = rank_requests(&effects)[0].clone();
    let snapshot = rank_snapshot(&request);
    assert!(snapshot.candidates.len() >= 2, "夹具前提：ni 至少两个候选");
    Ranked {
        host,
        frame_generation,
        request,
        snapshot,
    }
}

impl Ranked {
    fn base_texts(&self) -> Vec<String> {
        self.snapshot
            .candidates
            .iter()
            .map(|c| c.text.clone())
            .collect()
    }

    /// Provider 把 base 顺序整体反转（改变首选）。
    fn reversed_ids(&self) -> Vec<u64> {
        self.snapshot
            .candidates
            .iter()
            .rev()
            .map(|c| c.stable_id)
            .collect()
    }

    fn reversed_texts(&self) -> Vec<String> {
        self.base_texts().into_iter().rev().collect()
    }

    fn prepare_reversed(&self) -> OwnedEffect {
        let payload = rank_success(&self.reversed_ids());
        let (status, effects) = deliver(
            self.host.0,
            &self.request,
            RESULT_RANK,
            STATUS_SUCCESS,
            0,
            &payload,
            200,
        );
        assert_eq!(status, LxStatus::Ok);
        only(&effects, RANK_PREPARED_KIND)
    }

    fn install(&self, prepared: &OwnedEffect, payload: &[u8]) -> Vec<OwnedEffect> {
        let (status, effects) = ai_process(
            self.host.0,
            prepared.identity,
            ORDER_INSTALL_KIND,
            201,
            payload,
        );
        assert_eq!(status, LxStatus::Ok);
        effects
    }

    /// 反转重排并安装，返回 RankInstalled。
    fn installed(&self) -> OwnedEffect {
        let prepared = self.prepare_reversed();
        let effects = self.install(&prepared, &order_install_payload(&prepared));
        assert!(
            effects.iter().all(|e| e.kind != CONTINUATION_REQUEST_KIND),
            "安装本身不派发续写，须等 OrderPublished: {effects:?}"
        );
        only(&effects, RANK_INSTALLED_KIND)
    }
}

#[test]
fn install_atomically_reorders_and_receipt_is_the_post_install_generation() {
    let r = ranked(false);
    let prepared = r.prepare_reversed();
    let (ids, anchor) = prepared.prepared_order();
    assert_eq!(ids, r.reversed_ids());
    assert_eq!(
        anchor.map(|a| a.expected_commit),
        Some(r.reversed_texts()[0].clone()),
        "prepared anchor 跟随新首选"
    );
    let effects = r.install(&prepared, &order_install_payload(&prepared));
    let installed = only(&effects, RANK_INSTALLED_KIND);
    let receipt = installed.receipt();
    assert_eq!(receipt.prepared_request_id, r.request.identity.request_id);
    assert_eq!(receipt.publication_revision, prepared.arg1 + 1);
    assert_eq!(installed.arg1, receipt.publication_revision);
    assert_eq!(
        receipt.frame_generation, r.frame_generation,
        "安装不推进 generation"
    );
    let frame = set_view(r.host.0, receipt.frame_generation, 0, 0).expect("同 tuple 取帧");
    unsafe {
        assert_eq!(
            (*frame).generation,
            receipt.frame_generation,
            "同 tuple 不推进"
        );
        assert_eq!(((*frame).window_start, (*frame).highlight), (0, 0));
        assert_eq!(frame_commit(frame), "", "纯展示帧不带 commit");
        assert_eq!(
            frame_texts(frame),
            r.reversed_texts(),
            "帧按安装后的 display 顺序"
        );
    }
    let (total, texts) = all_slice_texts(r.host.0, receipt.frame_generation);
    assert_eq!(total as usize, r.snapshot.candidates.len());
    assert_eq!(texts, r.reversed_texts(), "切片查询同一 display 顺序");
}

#[test]
fn install_resets_a_nonzero_tuple_without_advancing_generation() {
    let (host, typed_generation) = typed_host_with(HostHandle::new(), b"ni", false);
    let moved = set_view(host.0, typed_generation, 0, 1).expect("移动高亮");
    let moved_generation = unsafe { (*moved).generation };
    assert_ne!(
        moved_generation, typed_generation,
        "tuple 变化推进 generation"
    );
    let r = ranked_on(host, moved_generation);
    let receipt = r.installed().receipt();
    assert_eq!(receipt.frame_generation, moved_generation);
    let frame = set_view(r.host.0, receipt.frame_generation, 0, 0).expect("同 tuple 取帧");
    unsafe {
        assert_eq!((*frame).generation, moved_generation);
        assert_eq!(
            ((*frame).window_start, (*frame).highlight),
            (0, 0),
            "安装原子置 (0,0)"
        );
    }
}

#[test]
fn user_navigation_after_prepare_blocks_install_and_keeps_the_tuple() {
    let r = ranked(false);
    let prepared = r.prepare_reversed();
    let navigated = track_a(r.host.0, &move_selection_event(1));
    let navigated_generation = unsafe { (*navigated).generation };
    let effects = r.install(&prepared, &order_install_payload(&prepared));
    assert!(
        effects.iter().all(|e| e.kind != RANK_INSTALLED_KIND),
        "用户导航后不得自动安装: {effects:?}"
    );
    let frame = track_a(r.host.0, &noop_refresh());
    unsafe {
        assert_eq!((*frame).generation, navigated_generation);
        assert_eq!((*frame).highlight, 1, "保留用户选择");
        assert_eq!(frame_texts(frame), r.base_texts(), "顺序不变");
    }
}

#[test]
fn mismatched_order_is_rejected_without_touching_the_view() {
    let r = ranked(false);
    let prepared = r.prepare_reversed();
    let base_ids: Vec<u64> = r.snapshot.candidates.iter().map(|c| c.stable_id).collect();
    let mut order = vec![u32le(base_ids.len().try_into().unwrap())];
    order.extend(base_ids.iter().map(|id| u64le(*id)));
    order.push(vec![0]);
    let mut payload = schema(join(&order));
    payload.extend(u64le(prepared.identity.request_id));
    payload.extend(u64le(prepared.arg1));
    let effects = r.install(&prepared, &payload);
    assert!(effects.iter().all(|e| e.kind != RANK_INSTALLED_KIND));
    let frame = track_a(r.host.0, &noop_refresh());
    unsafe {
        assert_eq!((*frame).generation, r.frame_generation);
        assert_eq!(frame_texts(frame), r.base_texts());
    }
}

#[test]
fn space_after_install_commits_the_ai_top_through_engine_select() {
    let r = ranked(false);
    let receipt = r.installed().receipt();
    set_view(r.host.0, receipt.frame_generation, 0, 0).expect("同 tuple 取帧");
    let frame = track_a(r.host.0, &space_event());
    assert_eq!(unsafe { frame_commit(frame) }, r.reversed_texts()[0]);
}

#[test]
fn number_select_after_install_maps_display_to_base() {
    let r = ranked(false);
    r.installed();
    let frame = track_a(r.host.0, &select_event(1));
    assert_eq!(
        unsafe { frame_commit(frame) },
        r.reversed_texts()[1],
        "display 下标 1 经 display→base 选中原 base 0"
    );
}

/// Reset wire tag 19 + PublicationFailed reason 12（不新增 ABI）。
fn publication_failed(r: &Ranked, mut identity: ffi::ai_abi::LxAiIdentity, now: u64) {
    // Reset 是宿主 idle 元数据，不携带 retained request/cohort 身份。
    identity.request_id = 0;
    identity.cohort_id = 0;
    let (status, effects) = ai_process(r.host.0, identity, 19, now, &schema(u32le(12)));
    assert_eq!(status, LxStatus::Ok);
    assert!(effects.iter().all(|e| e.kind != CONTINUATION_REQUEST_KIND));
}

fn preedit(frame: *const ffi::abi::LxFrame) -> Vec<(u32, String)> {
    // SAFETY: 只在返回该帧的调用后立即读取；复制字节，不跨同 handle 调用保留借用。
    unsafe {
        let frame = &*frame;
        (0..frame.preedit_count as usize)
            .map(|i| {
                let segment = &*frame.preedit_ptr.add(i);
                let bytes =
                    core::slice::from_raw_parts(segment.text.ptr, segment.text.len as usize);
                (segment.kind, String::from_utf8(bytes.to_vec()).unwrap())
            })
            .collect()
    }
}

#[test]
fn publication_failure_restores_l1_view_and_space_without_clearing_composition() {
    let r = ranked(true);
    let before = preedit(track_a(r.host.0, &noop_refresh()));
    let installed = r.installed();
    let old_generation = installed.receipt().frame_generation;
    all_slice_texts(r.host.0, old_generation); // 先物化 AI 顺序的切片。
    publication_failed(&r, installed.identity, 202);
    let frame = track_a(r.host.0, &noop_refresh());
    let generation = unsafe { (*frame).generation };
    assert!(generation > old_generation);
    assert_eq!(preedit(frame), before, "恢复不能丢组成");
    unsafe {
        assert_eq!(frame_texts(frame), r.base_texts());
        assert_eq!(frame_commit(frame), "", "恢复帧不重放 commit");
        assert_eq!(((*frame).window_start, (*frame).highlight), (0, 0));
    }
    assert_eq!(all_slice_texts(r.host.0, generation).1, r.base_texts());
    assert!(
        set_view(r.host.0, old_generation, 0, 0).is_err(),
        "旧帧身份失效"
    );
    assert!(
        publish(&r, &installed, old_generation).is_empty(),
        "旧 ack 不派发续写"
    );
    publication_failed(&r, installed.identity, 203);
    assert_eq!(
        unsafe { (*track_a(r.host.0, &noop_refresh())).generation },
        generation,
        "重复失败终态不推进帧或重做选择"
    );
    let committed = track_a(r.host.0, &space_event());
    assert_eq!(unsafe { frame_commit(committed) }, r.base_texts()[0]);
}

#[test]
fn publication_failure_keeps_partial_selected_prefix_and_number_selection() {
    let (host, generation) = typed_host_with(HostHandle::new(), b"nihao", false);
    let (_, texts) = all_slice_texts(host.0, generation);
    let ni = texts.iter().position(|t| t == "你").unwrap() as u32;
    let partial = track_a(host.0, &select_event(ni));
    assert_eq!(unsafe { frame_commit(partial) }, "");
    let generation = unsafe { (*partial).generation };
    let before = preedit(partial);
    assert!(before.iter().any(|(_, text)| text == "你"));
    let r = ranked_on(host, generation);
    let installed = r.installed();
    publication_failed(&r, installed.identity, 202);
    let frame = track_a(r.host.0, &noop_refresh());
    assert_eq!(preedit(frame), before, "已选前缀与剩余拼音完整保留");
    assert_eq!(unsafe { frame_texts(frame) }, r.base_texts());
    let committed = track_a(r.host.0, &select_event(1));
    assert_eq!(
        unsafe { frame_commit(committed) },
        format!("你{}", r.base_texts()[1])
    );
}

#[test]
fn rejected_publication_failure_never_changes_installed_mapping_or_navigation() {
    for mismatch in 0..4 {
        let r = ranked(false);
        let installed = r.installed();
        let frame = set_view(r.host.0, installed.receipt().frame_generation, 1, 1).unwrap();
        let generation = unsafe { (*frame).generation };
        let mut identity = installed.identity;
        let now = match mismatch {
            0 => {
                identity.session_id += 1;
                202
            }
            1 => {
                identity.activation_token += 1;
                202
            }
            2 => {
                identity.client_token += 1;
                202
            }
            _ => 200, // OrderInstall 已接受 201；倒退时间须拒收。
        };
        publication_failed(&r, identity, now);
        let frame = track_a(r.host.0, &noop_refresh());
        unsafe {
            assert_eq!((*frame).generation, generation);
            assert_eq!(((*frame).window_start, (*frame).highlight), (1, 1));
        }
        assert_eq!(all_slice_texts(r.host.0, generation).1, r.reversed_texts());
        assert_eq!(
            unsafe { frame_commit(track_a(r.host.0, &space_event())) },
            r.reversed_texts()[1],
            "拒收事件不得改变 display→base"
        );
    }
}

#[test]
fn publication_failure_without_an_install_preserves_the_user_view() {
    let r = ranked(false);
    let prepared = r.prepare_reversed();
    let frame = track_a(r.host.0, &move_selection_event(1));
    let generation = unsafe { (*frame).generation };
    publication_failed(&r, prepared.identity, 202);
    let frame = track_a(r.host.0, &noop_refresh());
    unsafe {
        assert_eq!((*frame).generation, generation);
        assert_eq!((*frame).highlight, 1);
        assert_eq!(frame_texts(frame), r.base_texts());
    }
}

fn publish(r: &Ranked, installed: &OwnedEffect, frame_generation: u64) -> Vec<OwnedEffect> {
    let receipt = installed.receipt();
    let payload = order_published_payload(
        receipt.prepared_request_id,
        receipt.publication_revision,
        frame_generation,
    );
    let (status, effects) = ai_process(
        r.host.0,
        installed.identity,
        ORDER_PUBLISHED_KIND,
        202,
        &payload,
    );
    assert_eq!(status, LxStatus::Ok);
    effects
}

#[test]
fn ack_on_the_installed_frame_dispatches_continuation_on_the_new_top() {
    let r = ranked(true);
    let installed = r.installed();
    let frame = set_view(r.host.0, installed.receipt().frame_generation, 0, 0).unwrap();
    let effects = publish(&r, &installed, unsafe { (*frame).generation });
    let anchor = only(&effects, CONTINUATION_REQUEST_KIND).continuation_anchor();
    assert_eq!(anchor.candidate.text, r.reversed_texts()[0]);
    assert_eq!(anchor.expected_commit, r.reversed_texts()[0]);
}

#[test]
fn stale_ack_after_user_navigation_is_dropped_by_the_host() {
    let r = ranked(true);
    let installed = r.installed();
    let frame_generation = installed.receipt().frame_generation;
    track_a(r.host.0, &move_selection_event(1));
    let effects = publish(&r, &installed, frame_generation);
    assert!(
        effects.iter().all(|e| e.kind != CONTINUATION_REQUEST_KIND),
        "ack 的帧已不是当前帧，不得派发续写: {effects:?}"
    );
}

#[test]
fn rank_failure_continues_on_the_l1_anchor_without_install() {
    let r = ranked(true);
    let (status, effects) = deliver(
        r.host.0,
        &r.request,
        RESULT_RANK,
        STATUS_FAILURE,
        1,
        &failure_payload(1),
        200,
    );
    assert_eq!(status, LxStatus::Ok);
    let anchor = only(&effects, CONTINUATION_REQUEST_KIND).continuation_anchor();
    assert_eq!(
        anchor.candidate.text,
        r.base_texts()[0],
        "失败分支用已发布 L1 anchor"
    );
}

/// 600 个同音单字：L1 全表超 512，rank 整体跳过但分页完整、anchor 仍可续写。
fn six_hundred_dict() -> String {
    (0..600u32)
        .map(|i| {
            let ch = char::from_u32(0x4E00 + i).unwrap();
            format!("{ch}\ta\t{}\n", 10_000 - i)
        })
        .collect()
}

#[test]
fn six_hundred_candidates_skip_rank_and_page_without_truncation() {
    let (host, frame_generation) =
        typed_host_with(HostHandle::with_dict(&six_hundred_dict()), b"a", true);
    let wake = key_input_wake(&host, 2, frame_generation, 50);
    let effects = fire(&host, &wake);
    assert!(rank_requests(&effects).is_empty(), "超 512 不派发 rank");
    let anchor = only(&effects, CONTINUATION_REQUEST_KIND).continuation_anchor();
    assert_eq!(anchor.phonetic_len, 1);
    let (total, texts) = all_slice_texts(host.0, frame_generation);
    assert!(total >= 600, "L1 全表 {total}");
    assert_eq!(texts.len(), total as usize, "分页不裁剪");
    assert_eq!(texts[0], anchor.candidate.text);
}
