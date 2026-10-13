//! Track B/C effect 的 owned 副本与 LE payload 读写（Task 4 4b 起共享）。
use super::{join, schema, u32le, u64le};
use ffi::ai_abi::{LxAiBatch, LxAiEffect, LxAiIdentity};

/// KeyInput payload (wire tag 1)：`u32 key_kind` (PhoneticMutation=1) + `u64 metadata_generation`。
pub fn key_input_payload(metadata_generation: u64) -> Vec<u8> {
    schema(join(&[u32le(1), u64le(metadata_generation)]))
}

/// Delete payload (wire tag 2)：`u32 count`。
pub fn delete_payload(count: u32) -> Vec<u8> {
    schema(u32le(count))
}

/// Timer payload (wire tag 7)：`u32 timer_kind` + `u64 deadline_ms` + `u64 timer_token`。
pub fn timer_payload(timer_kind: u32, deadline_ms: u64, timer_token: u64) -> Vec<u8> {
    schema(join(&[
        u32le(timer_kind),
        u64le(deadline_ms),
        u64le(timer_token),
    ]))
}

/// effect wire tag（contract §7）。
pub const RANK_WAKE_KIND: u32 = 1;
pub const RANK_REQUEST_KIND: u32 = 2;
pub const RANK_PREPARED_KIND: u32 = 3;
pub const RANK_INSTALLED_KIND: u32 = 4;
pub const CONTINUATION_REQUEST_KIND: u32 = 5;
pub const CONTINUATION_READY_KIND: u32 = 6;
pub const STALE_DROPPED_KIND: u32 = 11;
pub const APPLY_DECISION_KIND: u32 = 14;
/// event wire tag（contract §6）。
pub const KEY_INPUT_KIND: u32 = 1;
pub const DELETE_KIND: u32 = 2;
pub const TIMER_KIND: u32 = 7;
pub const ORDER_INSTALL_KIND: u32 = 8;
pub const L1_COMMIT_KIND: u32 = 3;
pub const CONTINUATION_ACCEPT_KIND: u32 = 17;
pub const ORDER_PUBLISHED_KIND: u32 = 20;
/// Provider result kind / status（contract §8）。
pub const RESULT_RANK: u32 = 1;
pub const RESULT_CONTINUATION: u32 = 2;
pub const STATUS_SUCCESS: u32 = 0;
pub const STATUS_FAILURE: u32 = 1;
/// TimerKind：1=B debounce、2=rank deadline。
pub const DEBOUNCE_TIMER: u32 = 1;
pub const RANK_DEADLINE_TIMER: u32 = 2;

/// borrowed effect 的 owned 副本。
#[derive(Debug, Clone)]
pub struct OwnedEffect {
    pub kind: u32,
    pub identity: LxAiIdentity,
    pub arg0: u32,
    pub arg1: u64,
    pub payload: Vec<u8>,
}

impl OwnedEffect {
    /// RankWake payload = schema + u64 timer_token。
    pub fn timer_token(&self) -> u64 {
        assert_eq!(self.kind, RANK_WAKE_KIND);
        let mut r = Reader::new(&self.payload);
        r.u64()
    }

    /// 回显本 RankWake 的 identity、deadline 与 token 构造 Timer 事件参数。
    pub fn timer(&self) -> (LxAiIdentity, Vec<u8>, u64) {
        let payload = timer_payload(self.arg0, self.arg1, self.timer_token());
        (self.identity, payload, self.arg1)
    }
}

/// # Safety
/// `batch` 必须是刚返回、期间未发生同 handle 调用的指针。
pub unsafe fn owned_effects(batch: *const LxAiBatch) -> Vec<OwnedEffect> {
    let b = unsafe { &*batch };
    let effects = b.effects.ptr.cast::<LxAiEffect>();
    (0..b.effect_count as usize)
        .map(|i| {
            let e = unsafe { &*effects.add(i) };
            let payload = if e.payload.len == 0 {
                Vec::new()
            } else {
                unsafe { core::slice::from_raw_parts(e.payload.ptr, e.payload.len as usize) }
                    .to_vec()
            };
            OwnedEffect {
                kind: e.kind,
                identity: e.identity,
                arg0: e.arg0,
                arg1: e.arg1,
                payload,
            }
        })
        .collect()
}

/// LE wire reader（schema 在构造时校验并跳过）。
pub struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        let mut reader = Self { bytes, at: 0 };
        assert_eq!(reader.u32(), 1, "payload schema must be 1");
        reader
    }
    fn take(&mut self, n: usize) -> &'a [u8] {
        let out = &self.bytes[self.at..self.at + n];
        self.at += n;
        out
    }
    pub fn u8(&mut self) -> u8 {
        self.take(1)[0]
    }
    pub fn u32(&mut self) -> u32 {
        u32::from_le_bytes(self.take(4).try_into().unwrap())
    }
    pub fn u64(&mut self) -> u64 {
        u64::from_le_bytes(self.take(8).try_into().unwrap())
    }
    pub fn string(&mut self) -> String {
        let len = self.u32() as usize;
        let text = String::from_utf8(self.take(len).to_vec()).unwrap();
        self.take((4 - len % 4) % 4);
        text
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WireCandidate {
    pub stable_id: u64,
    pub base_index: u32,
    pub key_span: u32,
    pub kind: u32,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WireAnchor {
    pub candidate: WireCandidate,
    pub phonetic_len: u32,
    pub marked_location: u64,
    pub marked_length: u64,
    pub expected_preedit: String,
    pub expected_commit: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WireSnapshot {
    pub phonetic: String,
    pub candidates: Vec<WireCandidate>,
    pub anchor: Option<WireAnchor>,
}

impl Reader<'_> {
    fn candidate(&mut self) -> WireCandidate {
        WireCandidate {
            stable_id: self.u64(),
            base_index: self.u32(),
            key_span: self.u32(),
            kind: self.u32(),
            text: self.string(),
        }
    }
    pub fn anchor(&mut self) -> WireAnchor {
        WireAnchor {
            candidate: self.candidate(),
            phonetic_len: self.u32(),
            marked_location: self.u64(),
            marked_length: self.u64(),
            expected_preedit: self.string(),
            expected_commit: self.string(),
        }
    }
    /// RankRequest payload 的 snapshot 部分（其后是 context）。
    pub fn snapshot(&mut self) -> WireSnapshot {
        let phonetic = self.string();
        let count = self.u32() as usize;
        let candidates = (0..count).map(|_| self.candidate()).collect();
        let anchor = (self.u8() == 1).then(|| self.anchor());
        WireSnapshot {
            phonetic,
            candidates,
            anchor,
        }
    }
}

/// 从 RankRequest effect 解出 snapshot。
pub fn rank_snapshot(effect: &OwnedEffect) -> WireSnapshot {
    assert_eq!(effect.kind, RANK_REQUEST_KIND);
    Reader::new(&effect.payload).snapshot()
}

/// RankInstalled 的 InstallReceipt。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WireReceipt {
    pub prepared_request_id: u64,
    pub publication_revision: u64,
    pub frame_generation: u64,
}

impl OwnedEffect {
    pub fn receipt(&self) -> WireReceipt {
        assert_eq!(self.kind, RANK_INSTALLED_KIND);
        let mut r = Reader::new(&self.payload);
        WireReceipt {
            prepared_request_id: r.u64(),
            publication_revision: r.u64(),
            frame_generation: r.u64(),
        }
    }

    /// RankPrepared 的 CandidateOrder：ids 与可选 anchor。
    pub fn prepared_order(&self) -> (Vec<u64>, Option<WireAnchor>) {
        assert_eq!(self.kind, RANK_PREPARED_KIND);
        let mut r = Reader::new(&self.payload);
        let count = r.u32() as usize;
        let ids = (0..count).map(|_| r.u64()).collect();
        let anchor = (r.u8() == 1).then(|| r.anchor());
        (ids, anchor)
    }

    /// ContinuationRequest 的 anchor（其后是 context）。
    pub fn continuation_anchor(&self) -> WireAnchor {
        assert_eq!(self.kind, CONTINUATION_REQUEST_KIND);
        Reader::new(&self.payload).anchor()
    }
}

/// ContinuationReady / ApplyDecision(continuation) 的 ContinuationRecord。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WireContinuation {
    pub anchor: WireAnchor,
    pub suffix: String,
    pub nonce: u64,
}

impl OwnedEffect {
    /// ContinuationReady 或 continuation 模式 ApplyDecision 的记录。
    pub fn continuation(&self) -> WireContinuation {
        assert!(matches!(
            self.kind,
            CONTINUATION_READY_KIND | APPLY_DECISION_KIND
        ));
        let mut r = Reader::new(&self.payload);
        WireContinuation {
            anchor: r.anchor(),
            suffix: r.string(),
            nonce: r.u64(),
        }
    }

    /// 由 ContinuationReady 构造 ContinuationAccept payload：nonce + anchor + suffix。
    pub fn accept_payload(&self, nonce: u64) -> Vec<u8> {
        assert_eq!(self.kind, CONTINUATION_READY_KIND);
        let body = &self.payload[4..self.payload.len() - 8];
        let mut payload = schema(u64le(nonce));
        payload.extend_from_slice(body);
        payload
    }
}

/// 续写成功结果 payload：schema + suffix 字符串。
pub fn continuation_success(suffix: &str) -> Vec<u8> {
    schema(super::string(suffix))
}

/// L1Commit payload：kind、outcome、segment_id、无 proof。
pub fn l1_commit_payload(kind: u32, outcome: u32, segment_id: u64) -> Vec<u8> {
    schema(join(&[
        u32le(kind),
        u32le(outcome),
        u64le(segment_id),
        vec![0],
    ]))
}
