//! host 级测试流程：Track A 输入、AI 生命周期、wake 与 rank 驱动（Task 4 4b 起共享）。
use core::mem::size_of;
use core::ptr;

use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_MOVE_SELECTION, LX_EV_SELECT, LX_EV_SPACE, LxCandidate,
    LxEvent, LxFrame, LxSliceRequest, LxSliceResult, LxStatus, LxViewRequest,
};
use ffi::ai_abi::{LxAiBatch, LxAiIdentity, LxAiResult, lx_host_ai_deliver, lx_host_ai_process};
use ffi::host::{LxHost, lx_host_destroy, lx_host_process, lx_host_query_slice, lx_host_set_view};

use super::wire::{
    DEBOUNCE_TIMER, KEY_INPUT_KIND, OwnedEffect, RANK_REQUEST_KIND, RANK_WAKE_KIND, TIMER_KIND,
    key_input_payload, owned_effects,
};
use super::{
    LX_AI_RESULT_SIZE, activate_payload, base_identity, config, create_host, empty_bytes, join,
    make_event, sample_dict, schema, u32le, u64le,
};

/// host 句柄：每个测试独立 create / destroy。
pub struct HostHandle(pub *mut LxHost);

impl HostHandle {
    pub fn new() -> Self {
        let (_dir, path) = sample_dict();
        Self(create_host(&config(&path)))
    }

    /// 样例词库 + 学习目录（目录须在 host 存活期间有效）。
    pub fn with_learn(learn: &std::path::Path) -> Self {
        let (_dir, path) = sample_dict();
        Self(create_host(&super::config_with_learn(&path, learn)))
    }

    /// 以给定 TSV 词库建 host（如 600 条同音候选）。
    pub fn with_dict(tsv: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("custom.tsv");
        std::fs::write(&path, tsv).unwrap();
        Self(create_host(&config(&path)))
    }
}

impl Drop for HostHandle {
    fn drop(&mut self) {
        // 断言失败展开期间不调 destroy：ffi_guard 在 panicking 线程改 hook 会 abort，
        // 掩盖真实断言；失败测试泄漏一个 host 可接受。
        if std::thread::panicking() {
            return;
        }
        unsafe { lx_host_destroy(self.0) };
    }
}

/// Track A 字符键。
pub fn char_event(byte: u8) -> LxEvent {
    track_a_event(LX_EV_CHAR, u64::from(byte))
}

/// Track A 绝对下标选词。
pub fn select_event(index: u32) -> LxEvent {
    track_a_event(LX_EV_SELECT, u64::from(index))
}

fn track_a_event(kind: u32, arg0: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 0,
        arg0,
        arg1: 0,
    }
}

/// Track A 空格。
pub fn space_event() -> LxEvent {
    track_a_event(LX_EV_SPACE, 0)
}

/// Track A 高亮相对移动（arg1 为有符号 delta）。
pub fn move_selection_event(delta: i16) -> LxEvent {
    LxEvent {
        arg1: i64::from(delta) as u64,
        ..track_a_event(LX_EV_MOVE_SELECTION, 0)
    }
}

/// 不推进 generation 的 Track A 刷新：delta=0 的 MoveSelection 原样回显当前帧。
pub fn noop_refresh() -> LxEvent {
    move_selection_event(0)
}

/// 逐字节送 Track A 字符键，返回最后一帧。
pub fn type_keys(host: *mut LxHost, keys: &[u8]) -> *const LxFrame {
    let mut frame: *const LxFrame = ptr::null();
    for byte in keys {
        let status = unsafe { lx_host_process(host, &char_event(*byte), &mut frame) };
        assert_eq!(status, LxStatus::Ok, "Track A char must succeed");
    }
    frame
}

/// Track A 事件，返回新帧。
pub fn track_a(host: *mut LxHost, event: &LxEvent) -> *const LxFrame {
    let mut frame: *const LxFrame = ptr::null();
    let status = unsafe { lx_host_process(host, event, &mut frame) };
    assert_eq!(status, LxStatus::Ok, "Track A event must succeed");
    frame
}

/// 读帧中全部候选文本（帧须仍有效）。
pub unsafe fn frame_texts(frame: *const LxFrame) -> Vec<String> {
    let f = unsafe { &*frame };
    (0..f.candidate_count as usize)
        .map(|i| unsafe { candidate_text(&*f.candidates_ptr.add(i)) })
        .collect()
}

/// 输入摄取事件的合法 identity：组成/发布修订由 Swift 维护（非 0），frame_generation
/// 采样自旧 `LxFrame.generation`，candidate_revision 由 host 注入故必须送 0。
pub fn input_identity(generation: u64, frame_generation: u64) -> LxAiIdentity {
    LxAiIdentity {
        generation,
        input_epoch: generation,
        composition_revision: 1,
        publication_revision: 1,
        anchor_revision: 1,
        frame_generation,
        ..base_identity()
    }
}

/// Activate + ConfigChanged（local_enabled=1）。
pub fn activate_ai(host: *mut LxHost) {
    activate_ai_with(host, false);
}

/// ConfigChanged：local_enabled=1，continuation_enabled 可选，MockOnly。
pub fn config_payload(continuation: bool) -> Vec<u8> {
    schema(join(&[
        u64le(0x1_0000_0001),
        u64le(17),
        vec![1, u8::from(continuation)],
        u32le(1),
    ]))
}

/// Activate + ConfigChanged。
pub fn activate_ai_with(host: *mut LxHost, continuation: bool) {
    let id = base_identity();
    for (kind, payload) in [(9, activate_payload()), (12, config_payload(continuation))] {
        let event = make_event(id, kind, 0, 0, 0, 0, &payload);
        let mut out: *const LxAiBatch = ptr::null();
        let status = unsafe { lx_host_ai_process(host, &event, &mut out) };
        assert_eq!(status, LxStatus::Ok, "AI lifecycle event must succeed");
    }
}

/// 发送一条 AI 事件；返回 status 与 owned-copy 的 effects（失败时为空）。
pub fn ai_process(
    host: *mut LxHost,
    identity: LxAiIdentity,
    kind: u32,
    now_ms: u64,
    payload: &[u8],
) -> (LxStatus, Vec<OwnedEffect>) {
    let event = make_event(identity, kind, 0, 0, 0, now_ms, payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(host, &event, &mut out) };
    if status != LxStatus::Ok {
        return (status, Vec::new());
    }
    (status, unsafe { owned_effects(out) })
}

/// 一个已激活 AI、已键入 `keys` 的 host；返回句柄与最后一帧 generation。
pub fn typed_host(keys: &[u8]) -> (HostHandle, u64) {
    typed_host_with(HostHandle::new(), keys, false)
}

/// 在给定 host 上激活 AI（可选续写）并键入 `keys`。
pub fn typed_host_with(h: HostHandle, keys: &[u8], continuation: bool) -> (HostHandle, u64) {
    activate_ai_with(h.0, continuation);
    let frame = type_keys(h.0, keys);
    let generation = unsafe { (*frame).generation };
    (h, generation)
}

pub fn rank_requests(effects: &[OwnedEffect]) -> Vec<&OwnedEffect> {
    effects
        .iter()
        .filter(|e| e.kind == RANK_REQUEST_KIND)
        .collect()
}

/// 某 kind 的唯一 effect。
pub fn only(effects: &[OwnedEffect], kind: u32) -> OwnedEffect {
    let found: Vec<_> = effects.iter().filter(|e| e.kind == kind).collect();
    assert_eq!(found.len(), 1, "kind {kind} 恰一个: {effects:?}");
    found[0].clone()
}

/// KeyInput 后取唯一的 Debounce RankWake；按键路径不得派发 Provider 请求。
pub fn key_input_wake(
    h: &HostHandle,
    generation: u64,
    frame_generation: u64,
    now: u64,
) -> OwnedEffect {
    let id = input_identity(generation, frame_generation);
    let (status, effects) =
        ai_process(h.0, id, KEY_INPUT_KIND, now, &key_input_payload(generation));
    assert_eq!(status, LxStatus::Ok);
    assert!(
        rank_requests(&effects).is_empty(),
        "按键路径只登记 wake，不派发 Provider 请求: {effects:?}"
    );
    let wakes: Vec<_> = effects
        .iter()
        .filter(|e| e.kind == RANK_WAKE_KIND && e.arg0 == DEBOUNCE_TIMER)
        .collect();
    assert_eq!(
        wakes.len(),
        1,
        "KeyInput 恰登记一个 debounce wake: {effects:?}"
    );
    wakes[0].clone()
}

/// 回显 RankWake 发 Debounce Timer，返回 effects。
pub fn fire(h: &HostHandle, wake: &OwnedEffect) -> Vec<OwnedEffect> {
    let (identity, payload, deadline) = wake.timer();
    let (status, effects) = ai_process(h.0, identity, TIMER_KIND, deadline, &payload);
    assert_eq!(status, LxStatus::Ok);
    effects
}

/// 以 retained stamp 回送一个物理 Provider 结果（proof 恒空）。
pub fn deliver(
    host: *mut LxHost,
    request: &OwnedEffect,
    kind: u32,
    status: u32,
    error_code: u64,
    payload: &[u8],
    now_ms: u64,
) -> (LxStatus, Vec<OwnedEffect>) {
    let result = LxAiResult {
        size: LX_AI_RESULT_SIZE,
        version: 1,
        identity: request.identity,
        status,
        kind,
        error_code,
        payload: ffi::abi::LxBytes {
            ptr: payload.as_ptr(),
            len: payload.len().try_into().unwrap(),
            _pad: 0,
        },
        proof: empty_bytes(),
        reserved0: 0,
        reserved1: 0,
    };
    let mut out: *const LxAiBatch = ptr::null();
    let code = unsafe { lx_host_ai_deliver(host, &result, now_ms, &mut out) };
    if code != LxStatus::Ok {
        return (code, Vec::new());
    }
    (code, unsafe { owned_effects(out) })
}

/// 成功 Rank 结果：按 stable ID 给出完整排列。
pub fn rank_success(ids: &[u64]) -> Vec<u8> {
    let mut parts = vec![u32le(ids.len().try_into().unwrap())];
    parts.extend(ids.iter().map(|id| u64le(*id)));
    schema(join(&parts))
}

/// 失败结果 payload：schema + u64 error_code（与 header 一致）。
pub fn failure_payload(error_code: u64) -> Vec<u8> {
    schema(u64le(error_code))
}

/// OrderInstall payload：RankPrepared 的 CandidateOrder 原样回送 + prepared stamp。
pub fn order_install_payload(prepared: &OwnedEffect) -> Vec<u8> {
    let mut payload = prepared.payload.clone();
    payload.extend(u64le(prepared.identity.request_id));
    payload.extend(u64le(prepared.arg1));
    payload
}

/// OrderPublished payload。
pub fn order_published_payload(
    prepared_request_id: u64,
    publication_revision: u64,
    frame_generation: u64,
) -> Vec<u8> {
    schema(join(&[
        u64le(prepared_request_id),
        u64le(publication_revision),
        u64le(frame_generation),
        u64le(1),
    ]))
}

/// 旧 `lx_host_set_view`；成功返回帧。
pub fn set_view(
    host: *mut LxHost,
    expected_generation: u64,
    start: u32,
    highlight: u32,
) -> Result<*const LxFrame, LxStatus> {
    let request = LxViewRequest {
        size: size_of::<LxViewRequest>() as u32,
        version: LX_ABI_VERSION,
        expected_generation,
        start,
        highlight,
        flags: 0,
        reserved0: 0,
    };
    let mut frame: *const LxFrame = ptr::null();
    match unsafe { lx_host_set_view(host, &request, &mut frame) } {
        LxStatus::Ok => Ok(frame),
        status => Err(status),
    }
}

/// 经旧 `lx_host_query_slice` 分页读出完整候选文本与 total（每页 45）。
pub fn all_slice_texts(host: *mut LxHost, generation: u64) -> (u32, Vec<String>) {
    let mut texts = Vec::new();
    loop {
        let request = LxSliceRequest {
            size: size_of::<LxSliceRequest>() as u32,
            version: LX_ABI_VERSION,
            expected_generation: generation,
            start: texts.len().try_into().unwrap(),
            limit: 45,
            flags: 0,
            reserved0: 0,
        };
        let mut out: *const LxSliceResult = ptr::null();
        let status = unsafe { lx_host_query_slice(host, &request, &mut out) };
        assert_eq!(status, LxStatus::Ok, "slice query");
        let slice = unsafe { &*out };
        let items: Vec<String> = (0..slice.count as usize)
            .map(|i| unsafe { candidate_text(&*slice.items.add(i)) })
            .collect();
        texts.extend(items);
        if slice.has_more == 0 {
            return (slice.total, texts);
        }
    }
}

/// # Safety
/// `candidate` 的文本借用必须仍有效。
pub unsafe fn candidate_text(candidate: &LxCandidate) -> String {
    if candidate.text.len == 0 {
        return String::new();
    }
    let bytes =
        unsafe { core::slice::from_raw_parts(candidate.text.ptr, candidate.text.len as usize) };
    String::from_utf8(bytes.to_vec()).unwrap()
}

/// 帧的上屏文本。
///
/// # Safety
/// `frame` 必须是刚返回、期间未发生同 handle 调用的指针。
pub unsafe fn frame_commit(frame: *const LxFrame) -> String {
    let commit = unsafe { (*frame).commit };
    if commit.len == 0 {
        return String::new();
    }
    let bytes = unsafe { core::slice::from_raw_parts(commit.ptr, commit.len as usize) };
    String::from_utf8(bytes.to_vec()).unwrap()
}

pub fn exact_l2_result(
    request: &ffi::ai_wire::l2_codec::L2RequestEnvelope,
    text: &str,
    pinyin: &str,
) -> Vec<u8> {
    use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, ValidatedL2Candidate};
    let stamp = request.stamp.registration_stamp();
    let syllables: Vec<String> = pinyin.split_whitespace().map(str::to_owned).collect();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: syllables.clone(),
        normalized_syllables: syllables,
        continuation_syllables: vec![],
        key_span: stamp.remaining_key_span,
        proof_digest: [1; 32],
        proof_kind: ProofKind::Exact,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    ffi::ai_wire::l2_codec::encode_l2_result(&ai::l2_contract::L2Result {
        schema_version: 1,
        request: request.stamp.clone(),
        replacement_candidates: vec![ValidatedL2Candidate::from_wire(claim).unwrap()],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    })
    .unwrap()
}

pub fn configure_cloud_l2_v2(h: &HostHandle) {
    let config = ai::L2ConfigV2 {
        config_revision: 0x1_0000_0002,
        capability_revision: 18,
        ai_enabled: true,
        mode: ai::L2ProviderMode::Cloud,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 2,
        consent_revision: 1,
        cloud_ready: true,
        local_model_identity: None,
    };
    let payload =
        ffi::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(config)).unwrap();
    assert_eq!(
        ai_process(h.0, base_identity(), 21, 1, &payload).0,
        LxStatus::Ok
    );
}

pub fn l2_request_after_debounce(h: &HostHandle, generation: u64) -> (OwnedEffect, Vec<String>) {
    let frame = set_view(h.0, generation, 0, 0).unwrap();
    let l1 = unsafe { frame_texts(frame) };
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.0, generation, 2) },
        LxStatus::Ok
    );
    let id = input_identity(generation, generation);
    let (status, effects) = ai_process(h.0, id, KEY_INPUT_KIND, 30, &key_input_payload(generation));
    assert_eq!(status, LxStatus::Ok);
    assert!(
        !effects
            .iter()
            .any(|effect| effect.kind == ffi::ai_wire::l2_codec::L2_REQUEST_KIND)
    );
    let wake = only(&effects, RANK_WAKE_KIND);
    assert_eq!(wake.arg1, 180);
    let request = only(&fire(h, &wake), ffi::ai_wire::l2_codec::L2_REQUEST_KIND);
    (request, l1)
}

pub fn deliver_exact_word(
    h: &HostHandle,
    request: &OwnedEffect,
    text: &str,
    pinyin: &str,
) -> (LxStatus, Vec<OwnedEffect>) {
    let envelope = ffi::ai_wire::l2_codec::decode_l2_request(&request.payload).unwrap();
    let payload = exact_l2_result(&envelope, text, pinyin);
    deliver(
        h.0,
        request,
        ffi::ai_wire::l2_codec::L2_RESULT_KIND,
        super::wire::STATUS_SUCCESS,
        0,
        &payload,
        400,
    )
}

pub fn assert_l2_commits_once(h: &HostHandle, token: u64, generation: u64, expected: &str) {
    let mut frame = std::ptr::null();
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_select_l2_candidate(h.0, token, generation, &mut frame,) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { frame_commit(frame) }, expected);
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_select_l2_candidate(h.0, token, generation, &mut frame,) },
        LxStatus::StaleResult
    );
    assert_eq!(unsafe { frame_commit(track_a(h.0, &space_event())) }, "");
}
