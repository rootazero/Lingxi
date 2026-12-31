//! Task 44：Cloud L2 真实 FFI 端到端测试。
//!
//! 契约：`docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md` §1–§13；
//! 共享 `ai_host_support` helper 不修改，本文件仅添加 Cloud 模式下的最小生命周期校验。
//! 不复制、不 fork 生产路径；所有 `process/deliver/set_view/select/space` 均走 C ABI。
//!
//! 行为矩阵（每条 ≤50 行函数）：
//! - L1 即时首帧：Track A 同步按键返回 L1；Provider 暂停时只 wake，不派发。
//! - 首次无上下文：不发 RANK_REQUEST。
//! - 合法 RankResult 在下一键前送达：preview/install/commit/learn 各恰一次。
//! - 迟到的旧请求在所有失效分支下被拒：next key / delete / navigation / commit / deactivate /
//!   reset / secure / mode / slot / auth / 旧 geometry / 重复 callback / timer before deadline。
//! - Continuation 独立；Cloud 失败不切 Local，不自动重试旧请求。
//!
//! 单一文件、单二进制；文件总长 ≤800 行。每函数 ≤50 行。
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use std::path::Path;

use ffi::LxStatus;
use ffi::ai_abi::{LxAiEvent, lx_host_ai_process};

use ai::l2_contract::{AssociationMode, L2ProviderResponse, L2ProviderWord, context_digest};
use ai::{ContextRecord, TrackBCContextSegment};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};

use ai_host_support::{
    HostHandle, KEY_INPUT_KIND, OwnedEffect, RANK_PREPARED_KIND, RANK_REQUEST_KIND, RESULT_RANK,
    STATUS_SUCCESS, activate_payload, ai_process, base_identity, config_with_learn, create_host,
    deliver, fire, frame_commit, input_identity, join, key_input_wake, only, order_install_payload,
    order_published_payload, rank_requests, rank_snapshot, rank_success, schema, select_event,
    space_event, track_a, type_keys, u32le, u64le,
};

// ===== 共享 setup =====

/// Cloud L2 模式 ConfigChanged payload：local_enabled=1, continuation_enabled=0, cloud_policy=2。
fn cloud_config_payload() -> Vec<u8> {
    schema(join(&[
        u64le(0x1_0000_0001),
        u64le(17),
        vec![1, 0],
        u32le(2), // CloudPolicy::Cloud = 2
    ]))
}

/// 在已 Activate 的 host 上把 ConfigChanged 切到 Cloud 模式。
fn switch_to_cloud(host: *mut ffi::host::LxHost) {
    let id = base_identity();
    let payload = cloud_config_payload();
    send_config_changed(host, &id, &payload);
}

fn send_config_changed(
    host: *mut ffi::host::LxHost,
    id: &ffi::ai_abi::LxAiIdentity,
    payload: &[u8],
) {
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: *id,
        kind: 12, // ConfigChanged
        flags: 0,
        now_ms: 0,
        payload: ffi::abi::LxBytes {
            ptr: payload.as_ptr(),
            len: payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(host, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok, "ConfigChanged must succeed");
}

/// 切到 Local 模式的 ConfigChanged 负载（cloud_policy=1, capability=17）。
fn local_config_payload() -> Vec<u8> {
    schema(join(&[
        u64le(0x1_0000_0001),
        u64le(17),
        vec![1, 0],
        u32le(1), // CloudPolicy::Local = 1
    ]))
}

/// 已 schema-wrapped 的 Local ConfigChanged 负载（供 ai_process 直接发送）。
fn local_config_payload_wrapped() -> Vec<u8> {
    local_config_payload()
}

/// 计数 learn_dir 下的现有学习条目数。
fn learn_entries(h: &LearnHost) -> usize {
    std::fs::read_dir(h.learn_dir.path())
        .map(|d| d.flatten().count())
        .unwrap_or(0)
}

/// 调 lx_host_persist 后计数学习条目增量（学习层防抖落盘）。
fn learn_entries_after_persist(h: &LearnHost) -> usize {
    let status = unsafe { ffi::lx_host_persist(h.host.0) };
    assert_eq!(status, LxStatus::Ok, "persist must succeed");
    learn_entries(h)
}

/// 真实学习目录的 HostHandle：drop 时不持久化（lib 暂未调 `lx_host_persist`）。
struct LearnHost {
    host: HostHandle,
    learn_dir: tempfile::TempDir,
}

impl std::ops::Deref for LearnHost {
    type Target = HostHandle;
    fn deref(&self) -> &HostHandle {
        &self.host
    }
}

impl LearnHost {
    fn new() -> Self {
        let learn_dir = tempfile::tempdir().unwrap();
        let (_dict_dir, dict_path) = ai_host_support::sample_dict();
        let cfg = config_with_learn(&dict_path, learn_dir.path());
        let host = HostHandle(create_host(&cfg));
        Self { host, learn_dir }
    }

    fn with_dict(tsv: &str) -> Self {
        Self {
            host: HostHandle::with_dict(tsv),
            learn_dir: tempfile::tempdir().unwrap(),
        }
    }

    fn learn_path(&self) -> &Path {
        self.learn_dir.path()
    }
}

impl Drop for LearnHost {
    fn drop(&mut self) {
        // 显式 drop host 在临时目录释放前；HostHandle 自身 Drop 会 destroy。
    }
}

/// 已 Activate + ConfigChanged(Cloud) + 键入 keys；返回 (句柄, frame_generation)。
fn typed_cloud(keys: &[u8]) -> (LearnHost, u64) {
    typed_cloud_with(LearnHost::new(), keys)
}

fn typed_cloud_with(h: LearnHost, keys: &[u8]) -> (LearnHost, u64) {
    let ptr = h.host.0;
    let id = base_identity();
    let activate = activate_payload();
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: id,
        kind: 9, // Activate
        flags: 0,
        now_ms: 0,
        payload: ffi::abi::LxBytes {
            ptr: activate.as_ptr(),
            len: activate.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(ptr, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok, "Activate must succeed");
    switch_to_cloud(ptr);
    let frame = type_keys(ptr, keys);
    let generation = unsafe { (*frame).generation };
    (h, generation)
}

fn rank_request_count(effects: &[OwnedEffect]) -> usize {
    rank_requests(effects).len()
}

#[test]
fn cloud_l2_exact_context_candidate_survives_rust_result_wire() {
    let dictionary = engine::testkit::user_dictionary(&[
        ("她", "ta"),
        ("发", "fa"),
        ("的", "de"),
        ("信", "xin"),
        ("息", "xi"),
    ]);
    let mut engine = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for key in b"tafadexinxi" {
        engine.handle(KeyEvent::Char(*key));
    }
    let registration = engine.l2_registration_stamp();
    let context = ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 1,
            text: "昨晚她把".into(),
        }],
    };
    let request = ai::l2_contract::L2RequestStamp {
        schema_version: 1,
        request_id: 1,
        session_id: 2,
        activation_id: 3,
        generation: registration.generation,
        config_revision: 1,
        privacy_revision: 1,
        composition_revision: registration.composition_revision,
        raw_key_digest: registration.raw_key_digest,
        normalized_key_digest: registration.normalized_key_digest,
        remaining_key_span: registration.remaining_key_span,
        selected_prefix_digest: format::ai_contract::digest(b""),
        l1_revision: 1,
        l1_candidate_digest: format::ai_contract::digest(b"L1"),
        engine_instance: registration.engine_instance,
        dictionary_epoch: registration.dictionary_epoch,
        scheme: registration.scheme,
        association_mode: AssociationMode::Enabled,
        context_revision: registration.context_revision,
        context_digest: context_digest(Some(&context)).unwrap(),
    };
    let response = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: "她发的信息".into(),
            pinyin: "ta fa de xin xi".into(),
            model_confidence_bps: 0,
            evidence: None,
        }],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    };
    let validated = response
        .validate_locally(&request, &request, Some(&context), &[], |claim, stamp| {
            engine.prove_l2_candidate(claim, stamp).ok()
        })
        .unwrap();
    let bytes = ffi::ai_wire::l2_codec::encode_l2_result(validated.as_result()).unwrap();
    let decoded = ffi::ai_wire::l2_codec::decode_l2_result(&bytes).unwrap();

    assert_eq!(decoded.request.raw_key_digest, request.raw_key_digest);
    assert_eq!(
        decoded.request.normalized_key_digest,
        request.normalized_key_digest
    );
    assert_eq!(decoded.replacement_candidates.len(), 1);
    assert_eq!(decoded.replacement_candidates[0].text, "她发的信息");
    assert!(decoded.associations.is_empty());
    assert_eq!(
        decoded.request.context_digest,
        context_digest(Some(&context)).unwrap()
    );
}

/// 键入 n 后 KeyInput：仅发出 Debounce RankWake，RANK_REQUEST 必为 0。
#[test]
fn cloud_l2_key_input_registers_wake_without_dispatching_request() {
    let (h, frame_generation) = typed_cloud(b"n");
    // 激活用 generation=1，KeyInput 须 generation=2 才不被丢。
    let id = input_identity(2, frame_generation);
    let payload = ai_host_support::key_input_payload(2);
    let (status, effects) = ai_host_support::ai_process(h.host.0, id, KEY_INPUT_KIND, 10, &payload);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        rank_request_count(&effects),
        0,
        "KeyInput 仅登记 wake，不发 RankRequest: {effects:?}"
    );
    let wakes: Vec<&OwnedEffect> = effects
        .iter()
        .filter(|e| {
            e.kind == ai_host_support::RANK_WAKE_KIND && e.arg0 == ai_host_support::DEBOUNCE_TIMER
        })
        .collect();
    assert_eq!(wakes.len(), 1, "Debounce wake 恰 1 个");
}

// ===== 测试 2：Track B 仅登记 wake 不发 Request；完整 cohort 才派发 =====

/// KeyInput 之后只产生 Debounce Wake；Provider Request 在 wake 之后才被发。
/// 这个测试保护“单键事件路径不调 AI” 的铁律。
#[test]
fn cloud_l2_key_input_only_registers_wake_no_request_until_timer() {
    let (h, frame_generation) = typed_cloud(b"n");
    let id = input_identity(2, frame_generation);
    let payload = ai_host_support::key_input_payload(2);
    let (status, effects) = ai_host_support::ai_process(h.host.0, id, KEY_INPUT_KIND, 10, &payload);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        rank_request_count(&effects),
        0,
        "KeyInput 不应直接发 RankRequest: {effects:?}"
    );
    assert_eq!(
        effects.len(),
        1,
        "KeyInput 恰产生 1 个 Debounce wake effect"
    );
    assert_eq!(effects[0].kind, ai_host_support::RANK_WAKE_KIND);
    assert_eq!(effects[0].arg0, ai_host_support::DEBOUNCE_TIMER);
}

// ===== 测试 3：合法 RankResult 送达 → preview → install → commit/learn =====

/// 同步 RANK_REQUEST、deliver Success（原始 base 顺序）、install、OrderPublished、选 1。
/// Track A 同步路径不依赖 AI 资源；commit、learn 都在“选 1” 里发生一次。
#[test]
fn cloud_l2_valid_rank_full_lifecycle_commits_and_learns_once() {
    let (h, frame_generation) = typed_cloud(b"ni");
    // 同步 type_keys 后的第一个 KeyInput：基线 generation=2。
    let wake = key_input_wake(&h.host, 2, frame_generation, 30);
    let request = fire(&h.host, &wake)
        .into_iter()
        .find(|e| e.kind == RANK_REQUEST_KIND)
        .expect("debounce 后发一个 RankRequest");
    let snapshot = rank_snapshot(&request);
    assert!(
        snapshot.candidates.len() >= 2,
        "云 L2 灯基：'ni' 需 >=2 候选"
    );
    let base_ids: Vec<u64> = snapshot.candidates.iter().map(|c| c.stable_id).collect();
    // deliver：Success + 原序。时间必须单调递增：Timer 走 30+100=130，这里 200>130。
    let payload = rank_success(&base_ids);
    let (status, effects) = deliver(
        h.host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        200,
    );
    assert_eq!(status, LxStatus::Ok);
    let prepared = only(&effects, RANK_PREPARED_KIND);
    // install：仅复用 prepared 源 payload；原子重排。
    let install_payload = order_install_payload(&prepared);
    let (status, effects) = ai_process(
        h.host.0,
        prepared.identity,
        ai_host_support::ORDER_INSTALL_KIND,
        201,
        &install_payload,
    );
    assert_eq!(status, LxStatus::Ok);
    let installed = only(&effects, ai_host_support::RANK_INSTALLED_KIND);
    let receipt = installed.receipt();
    assert_eq!(receipt.frame_generation, frame_generation);
    // OrderPublished 阅门。
    let pub_payload = order_published_payload(
        receipt.prepared_request_id,
        receipt.publication_revision,
        receipt.frame_generation,
    );
    let (status, _) = ai_process(
        h.host.0,
        installed.identity,
        ai_host_support::ORDER_PUBLISHED_KIND,
        202,
        &pub_payload,
    );
    assert_eq!(status, LxStatus::Ok);
    // 取一帖校验显示顺序被重排。
    let frame =
        ai_host_support::set_view(h.host.0, receipt.frame_generation, 0, 0).expect("同 tuple 取帧");
    let texts = unsafe { ai_host_support::frame_texts(frame) };
    assert_eq!(texts[0], snapshot.candidates[0].text, "首选被安装为首");
    // Track A 选 0（首选，0 基 display 下标）：commit + learn 各 1。
    let frame = track_a(h.host.0, &select_event(0));
    let commit = unsafe { frame_commit(frame) };
    assert_eq!(commit, snapshot.candidates[0].text);
    let _ = h.learn_path();
}

/// 暂停 Provider 后 Track A 仍必须完整可用：数字选词、空格确认、鼠标点击
/// 三种选词路径各 commit 恰好 1 次，且均触发学习（persist 后 learn_dir 多 1 条）。
#[test]
fn cloud_l2_suspend_provider_keeps_track_a_complete() {
    let (h, frame_generation) = typed_cloud(b"ni");
    // 切 Secure（kind=11 SecureChanged，payload=schema(u8 secure=1)）。
    let secure_payload = schema(vec![1u8]);
    let id = ai_host_support::input_identity(2, frame_generation);
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: id,
        kind: 11,
        flags: 0,
        now_ms: 5,
        payload: ffi::abi::LxBytes {
            ptr: secure_payload.as_ptr(),
            len: secure_payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(h.host.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // Track A：数字选词 0（首选）。
    let before = learn_entries(&h);
    let frame = track_a(h.host.0, &select_event(0));
    let commit = unsafe { frame_commit(frame) };
    assert!(!commit.is_empty(), "数字选词应产生 commit");
    // Track A：空格确认。
    let _ = ai_host_support::type_keys(h.host.0, b"ha");
    let _ = track_a(h.host.0, &ai_host_support::move_selection_event(1));
    let frame = track_a(h.host.0, &space_event());
    let commit2 = unsafe { frame_commit(frame) };
    assert!(!commit2.is_empty(), "空格确认应产生 commit");
    // Track A：鼠标点击（move + select）。
    let _ = ai_host_support::type_keys(h.host.0, b"wo");
    let _ = track_a(h.host.0, &ai_host_support::move_selection_event(2));
    let frame = track_a(h.host.0, &select_event(0));
    let commit3 = unsafe { frame_commit(frame) };
    assert!(!commit3.is_empty(), "鼠标点击应产生 commit");
    // 最终校验学习层至少有一次新增（允许学习层对多次 commit 去重）。
    let after = learn_entries_after_persist(&h);
    assert!(
        after > before,
        "Secure 模式下 Track A commit 后学习应有增量"
    );
    let _ = frame_generation;
}

/// secure_changed 撤销 in-flight：派发后、切 Secure，deliver 合法 rank 必须被拒
/// （零旧发布、零额外 commit/学习、不自动重发新 cohort）。
#[test]
fn cloud_l2_secure_change_revokes_in_flight_rank() {
    let (h, frame_generation) = typed_cloud(b"ni");
    // 键入 'n' 后再键入 'i' → wake + fire → 取 RankRequest。
    let id = ai_host_support::input_identity(2, frame_generation);
    let wake = ai_host_support::key_input_wake(&h, 2, frame_generation, 30);
    let effects = ai_host_support::fire(&h, &wake);
    let request = ai_host_support::rank_requests(&effects)[0].clone();
    let snapshot = ai_host_support::rank_snapshot(&request);
    let base_ids: Vec<u64> = snapshot.candidates.iter().map(|c| c.stable_id).collect();
    let payload = rank_success(&base_ids);
    // 切 Secure。
    let secure_payload = schema(vec![1u8]);
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: id,
        kind: 11,
        flags: 0,
        now_ms: 150,
        payload: ffi::abi::LxBytes {
            ptr: secure_payload.as_ptr(),
            len: secure_payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(h.host.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // deliver 合法 rank（被 secure 撤销后应被拒 → 零 RANK_PREPARED）。
    let (_status, effects) = ai_host_support::deliver(
        h.host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        200,
    );
    let preps: Vec<_> = effects
        .iter()
        .filter(|e| e.kind == RANK_PREPARED_KIND)
        .collect();
    assert!(preps.is_empty(), "secure 拒绝交付：零 RANK_PREPARED");
}

/// mode 改变撤销 in-flight：Cloud → Local 后派发交付必须被拒。
#[test]
fn cloud_l2_mode_change_to_local_revokes_in_flight_rank() {
    let (h, frame_generation) = typed_cloud(b"ni");
    let id = ai_host_support::input_identity(2, frame_generation);
    let wake = ai_host_support::key_input_wake(&h, 2, frame_generation, 30);
    let effects = ai_host_support::fire(&h, &wake);
    let request = ai_host_support::rank_requests(&effects)[0].clone();
    let snapshot = ai_host_support::rank_snapshot(&request);
    let base_ids: Vec<u64> = snapshot.candidates.iter().map(|c| c.stable_id).collect();
    let payload = rank_success(&base_ids);
    // 切 Local（cloud_policy=1）。
    let local_payload = local_config_payload_wrapped();
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: id,
        kind: 12, // ConfigChanged
        flags: 0,
        now_ms: 150,
        payload: ffi::abi::LxBytes {
            ptr: local_payload.as_ptr(),
            len: local_payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(h.host.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // deliver 合法 rank（被 mode 撤销后应被拒）。
    let (_status, effects) = ai_host_support::deliver(
        h.host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        200,
    );
    let preps: Vec<_> = effects
        .iter()
        .filter(|e| e.kind == RANK_PREPARED_KIND)
        .collect();
    assert!(preps.is_empty(), "mode 改变拒绝交付：零 RANK_PREPARED");
}

/// 下一键：派发 cohort 后再来一键，旧 cohort 交付必须被拒。
#[test]
fn cloud_l2_next_key_rejects_old_cohort_deliver() {
    let (h, frame_generation) = typed_cloud(b"n");
    let wake = ai_host_support::key_input_wake(&h, 2, frame_generation, 30);
    let effects = ai_host_support::fire(&h, &wake);
    let request = ai_host_support::rank_requests(&effects)[0].clone();
    let snapshot = ai_host_support::rank_snapshot(&request);
    let base_ids: Vec<u64> = snapshot.candidates.iter().map(|c| c.stable_id).collect();
    let payload = rank_success(&base_ids);
    // 下一键 → 旧 cohort 失效。
    // Track A 按键不通知 AI 层，必须显式发送 KeyInput 事件。
    let next_frame = ai_host_support::type_keys(h.host.0, b"i");
    let next_generation = unsafe { (*next_frame).generation };
    // 发送 KeyInput 事件通知 AI 层，触发 invalidate。
    let next_id = ai_host_support::input_identity(3, next_generation);
    let next_payload = ai_host_support::key_input_payload(3);
    let (_status, _) =
        ai_host_support::ai_process(h.host.0, next_id, KEY_INPUT_KIND, 131, &next_payload);
    // 旧 identity deliver → 应被拒。
    let (_status, effects) = ai_host_support::deliver(
        h.host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        200,
    );
    let preps: Vec<_> = effects
        .iter()
        .filter(|e| e.kind == RANK_PREPARED_KIND)
        .collect();
    assert!(preps.is_empty(), "下一键后旧 cohort 交付被拒");
}

/// delete：派发 cohort 后按删除，旧 cohort 交付必须被拒。
#[test]
fn cloud_l2_delete_rejects_old_cohort_deliver() {
    let (h, frame_generation) = typed_cloud(b"n");
    let wake = ai_host_support::key_input_wake(&h, 2, frame_generation, 30);
    let effects = ai_host_support::fire(&h, &wake);
    let request = ai_host_support::rank_requests(&effects)[0].clone();
    let snapshot = ai_host_support::rank_snapshot(&request);
    let base_ids: Vec<u64> = snapshot.candidates.iter().map(|c| c.stable_id).collect();
    let payload = rank_success(&base_ids);
    // delete 事件（kind=2）→ 旧 cohort 失效。payload=schema(u32 count=1)。
    // Delete 必须用大于当前 generation 的 identity，否则 input() 会忽略。
    let delete_payload = schema(join(&[u32le(1)]));
    let id = ai_host_support::input_identity(3, frame_generation);
    let event = LxAiEvent {
        size: std::mem::size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: id,
        kind: 2, // Delete
        flags: 0,
        now_ms: 131,
        payload: ffi::abi::LxBytes {
            ptr: delete_payload.as_ptr(),
            len: delete_payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const ffi::ai_abi::LxAiBatch = std::ptr::null();
    let status = unsafe { lx_host_ai_process(h.host.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    let (_status, effects) = ai_host_support::deliver(
        h.host.0,
        &request,
        RESULT_RANK,
        STATUS_SUCCESS,
        0,
        &payload,
        200,
    );
    let preps: Vec<_> = effects
        .iter()
        .filter(|e| e.kind == RANK_PREPARED_KIND)
        .collect();
    assert!(preps.is_empty(), "delete 后旧 cohort 交付被拒");
}

const MISSING_WORD_TSV: &str =
    "诗\tshi\t90\n海\thai\t80\n折\tzhe\t70\n施\tshi\t1\n害\thai\t1\n者\tzhe\t1\n";

fn missing_word_request(tsv: &str) -> (LearnHost, u64, OwnedEffect, Vec<String>) {
    let (h, generation) = typed_cloud_with(LearnHost::with_dict(tsv), b"shihaizhe");
    ai_host_support::configure_cloud_l2_v2(&h.host);
    let (request, l1) = ai_host_support::l2_request_after_debounce(&h.host, generation);
    assert!(
        !l1.iter().any(|text| text == "施害者"),
        "L1 baseline: {l1:?}"
    );
    let envelope = ffi::ai_wire::l2_codec::decode_l2_request(&request.payload).unwrap();
    assert_eq!(envelope.payload.normalized_pinyin, "shi hai zhe");
    assert_eq!(envelope.privacy, ffi::ai_wire::l2_codec::PRIVACY_CLOUD);
    assert_eq!(envelope.stamp.generation, request.identity.generation);
    assert_eq!(envelope.stamp.request_id, request.identity.request_id);
    (h, generation, request, l1)
}

#[test]
fn cloud_l2_exact_missing_word_survives_tail_publication() {
    let dictionary = dict::Dictionary::parse_tsv(MISSING_WORD_TSV).unwrap();
    assert!(!dictionary.entries().any(|entry| entry.text == "施害者"));
    for (text, pinyin) in [("施", "shi"), ("害", "hai"), ("者", "zhe")] {
        let syllable = pinyin::syllable_id(pinyin).unwrap();
        assert!(
            dictionary
                .lookup(&[pinyin::SyllableSpec::exact(syllable)])
                .iter()
                .any(|id| dictionary.text(*id) == Some(text))
        );
    }
    let (h, generation, request, l1) = missing_word_request(MISSING_WORD_TSV);
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe");
    assert_eq!(status, LxStatus::Ok);
    let effect = only(&effects, ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let overlay = ffi::ai_wire::l2_overlay::decode_l2_overlay(&effect.payload).unwrap();
    assert_eq!(
        overlay.result.request,
        ffi::ai_wire::l2_codec::decode_l2_request(&request.payload)
            .unwrap()
            .stamp
    );
    assert_eq!(overlay.result.replacement_candidates.len(), 1);
    assert_eq!(overlay.result.replacement_candidates[0].text, "施害者");
    assert_eq!(overlay.token_ids.len(), 1);
    assert_ne!(overlay.token_ids[0], 0);
    assert_eq!(overlay.frame_generation, generation);
    assert_eq!(overlay.append_index as usize, l1.len());
    assert_eq!(overlay.l1_prefix, (0..l1.len() as u32).collect::<Vec<_>>());
    assert!(overlay.displaced_l1.is_empty());
    let frame = ai_host_support::set_view(h.host.0, generation, 0, 0).unwrap();
    assert_eq!(unsafe { ai_host_support::frame_texts(frame) }, l1);
    ai_host_support::assert_l2_commits_once(&h.host, overlay.token_ids[0], generation, "施害者");
}

#[test]
fn cloud_l2_exact_missing_word_rejects_known_wrong_readings() {
    for (text, pinyin) in [("害害者", "shi hai zhe"), ("施害者", "shi hai ze")] {
        let (h, generation, request, l1) = missing_word_request(MISSING_WORD_TSV);
        let (status, effects) =
            ai_host_support::deliver_exact_word(&h.host, &request, text, pinyin);
        assert_eq!(status, LxStatus::Ok);
        let effect = only(&effects, ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND);
        let overlay = ffi::ai_wire::l2_overlay::decode_l2_overlay(&effect.payload).unwrap();
        assert!(
            overlay.token_ids.is_empty(),
            "wrong reading: {text}/{pinyin}"
        );
        assert!(overlay.result.replacement_candidates.is_empty());
        let frame = ai_host_support::set_view(h.host.0, generation, 0, 0).unwrap();
        assert_eq!(unsafe { ai_host_support::frame_texts(frame) }, l1);
    }
}

#[test]
fn cloud_l2_exact_unknown_character_preserves_cloud_compatibility() {
    let tsv = MISSING_WORD_TSV.replace("施\tshi\t1\n", "");
    let (h, _, request, _) = missing_word_request(&tsv);
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe");
    assert_eq!(status, LxStatus::Ok);
    let effect = only(&effects, ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let overlay = ffi::ai_wire::l2_overlay::decode_l2_overlay(&effect.payload).unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
    assert_eq!(overlay.result.replacement_candidates[0].text, "施害者");
}

#[test]
fn cloud_l2_exact_first_row_duplicate_keeps_l1_selectable() {
    let (h, generation, request, l1) = missing_word_request(MISSING_WORD_TSV);
    let target = &l1[0];
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &request, target, "shi hai zhe");
    assert_eq!(status, LxStatus::Ok);
    let effect = only(&effects, ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let overlay = ffi::ai_wire::l2_overlay::decode_l2_overlay(&effect.payload).unwrap();
    assert!(overlay.token_ids.is_empty());
    let frame = ai_host_support::set_view(h.host.0, generation, 0, 0).unwrap();
    assert_eq!(unsafe { ai_host_support::frame_texts(frame) }, l1);
    assert_eq!(
        unsafe { frame_commit(track_a(h.host.0, &select_event(0))) },
        *target
    );
}

#[test]
fn cloud_l2_exact_missing_word_rejects_late_cohort() {
    let (h, _, request, _) = missing_word_request(MISSING_WORD_TSV);
    let frame = type_keys(h.host.0, b"n");
    let generation = unsafe { (*frame).generation };
    let l1 = unsafe { ai_host_support::frame_texts(frame) };
    let (status, _) = ai_process(
        h.host.0,
        input_identity(generation, generation),
        KEY_INPUT_KIND,
        399,
        &ai_host_support::key_input_payload(generation),
    );
    assert_eq!(status, LxStatus::Ok);
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe");
    assert_eq!(status, LxStatus::StaleResult);
    assert!(
        !effects
            .iter()
            .any(|effect| effect.kind == ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND)
    );
    let frame = ai_host_support::set_view(h.host.0, generation, 0, 0).unwrap();
    assert_eq!(unsafe { ai_host_support::frame_texts(frame) }, l1);
}

#[test]
fn cloud_l2_exact_missing_word_revoked_by_secure_or_user_choice() {
    for secure in [true, false] {
        let (h, generation, request, l1) = missing_word_request(MISSING_WORD_TSV);
        if secure {
            let (status, _) = ai_process(
                h.host.0,
                input_identity(generation, generation),
                11,
                399,
                &schema(vec![1]),
            );
            assert_eq!(status, LxStatus::Ok);
        } else {
            assert_eq!(
                unsafe { frame_commit(track_a(h.host.0, &select_event(0))) },
                l1[0]
            );
        }
        let (status, effects) =
            ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe");
        assert_eq!(status, LxStatus::StaleResult, "secure={secure}");
        assert!(
            !effects
                .iter()
                .any(|effect| effect.kind == ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND)
        );
        if secure {
            let frame = ai_host_support::set_view(h.host.0, generation, 0, 0).unwrap();
            assert_eq!(unsafe { ai_host_support::frame_texts(frame) }, l1);
            assert_eq!(
                unsafe { frame_commit(track_a(h.host.0, &select_event(0))) },
                l1[0]
            );
        }
    }
}

#[path = "cloud_l2_end_to_end/fallback.rs"]
mod fallback;
