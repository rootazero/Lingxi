//! 候选切片查询存储（Task 4）。
//!
//! `SliceStore` 镜像 [`crate::frame::FrameStore`] 的两阶段构建模式：
//! - 第一阶段：把所有候选文本 `extend_from_slice` 进 `scratch`，同时记录每个
//!   [`LxCandidate`] 的结构字段（`key_span` / `kind` / `source`）。
//! - 第二阶段：全部拷贝完成后，回填 `text.ptr` 指向 `scratch` 内偏移；填充 `result`
//!   的 `items` 指针指向 `candidates` 数组头。
//!
//! 所有权与生命周期：
//! - `SliceStore` 拥有 `scratch: Vec<u8>`、`candidates: Vec<LxCandidate>`、`result: LxSliceResult`。
//! - 返回的 `*const LxSliceResult` 指向 `self.result`，生命周期与 `self` 绑定；
//!   宿主跨调用保存必须复制字节。
//! - 每次 `query` 前清空并重新填充，因此旧 borrow 在入口即终止。
//!
//! 整数溢出策略：所有 `usize → u32` 走 checked 转换；一旦溢出（现实中不可达），
//! `query` 返回 `Err(LxStatus::Internal)`。

use core::ptr;

use engine::{Candidate, CandidateKind, TextRef};

use crate::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION,
    LX_CAND_KIND_EMOJI, LX_CAND_KIND_RAW, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD,
    LX_CAND_SOURCE_OWNED, LX_CAND_SOURCE_STATIC, LxCandidate, LxSliceResult, LxStatus,
};

/// 空候选数组。
const EMPTY_ITEMS: *const LxCandidate = ptr::null();

/// 引擎 `CandidateKind` → `LX_CAND_KIND_*`。
const fn candidate_kind(kind: CandidateKind) -> u32 {
    match kind {
        CandidateKind::Utility { .. } => crate::abi::LX_CAND_KIND_UTILITY,
        CandidateKind::Sentence => LX_CAND_KIND_SENTENCE,
        CandidateKind::Word => LX_CAND_KIND_WORD,
        CandidateKind::Char => LX_CAND_KIND_CHAR,
        CandidateKind::English => LX_CAND_KIND_WORD,
        CandidateKind::Raw => LX_CAND_KIND_RAW,
        CandidateKind::Completion => LX_CAND_KIND_COMPLETION,
        CandidateKind::Emoji => LX_CAND_KIND_EMOJI,
        CandidateKind::PersonalExpression { .. } => crate::abi::LX_CAND_KIND_PERSONAL_EXPRESSION,
    }
}

/// 候选切片存储。
#[derive(Debug)]
pub struct SliceStore {
    scratch: Vec<u8>,
    candidates: Vec<LxCandidate>,
    result: LxSliceResult,
}

impl SliceStore {
    /// 重置为构造时的干净状态。
    ///
    /// 候选快照或任何使 `self.result` 失效的 mutator 在入口前调用：清空 `scratch`、
    /// `candidates`，并把 `result` 字段重置为默认（generation/session_id/total/
    /// actual_start/count/has_more 全 0，items 指向 `EMPTY_ITEMS`）。下一次
    /// `query` 仍按全量重填。
    pub fn clear(&mut self) {
        self.scratch.clear();
        self.candidates.clear();
        self.result.generation = 0;
        self.result.session_id = 0;
        self.result.total = 0;
        self.result.actual_start = 0;
        self.result.count = 0;
        self.result.has_more = 0;
        self.result.items = EMPTY_ITEMS;
    }

    /// 创建空存储。
    pub fn new() -> Self {
        // `LxSliceResult` 是固定布局 ABI 结构，`size_of` 在所有支持目标上
        // 远小于 `u32::MAX`；直接 `as u32` 把 ABI 宽度写死，结构固定时安全；
        // 若未来布局膨胀到 `u32` 装不下，截断会被 layout 测试立刻捕捉（测试断言
        // `LxSliceResult.size` 等于 `size_of`，无需在运行时再 try_from）。
        const SLICE_RESULT_SIZE: u32 = core::mem::size_of::<LxSliceResult>() as u32;
        Self {
            scratch: Vec::new(),
            candidates: Vec::new(),
            result: LxSliceResult {
                size: SLICE_RESULT_SIZE,
                version: LX_ABI_VERSION,
                generation: 0,
                session_id: 0,
                total: 0,
                actual_start: 0,
                count: 0,
                has_more: 0,
                items: EMPTY_ITEMS,
                candidate_abi_version: crate::abi::LX_CANDIDATE_ABI_VERSION,
                candidate_stride: core::mem::size_of::<LxCandidate>() as u32,
            },
        }
    }

    /// 构建切片结果。
    ///
    /// 参数：
    /// - `session_id`：宿主 session。
    /// - `generation`：当前 generation。
    /// - `all`：全量候选列表。
    /// - `start`：请求起点（已校验 `<= total`）。
    /// - `limit`：请求数量（已校验 `1..=45`）。
    /// - `resolve`：把 [`TextRef`] 解析为拥有型 bytes（调用方传入 `|t| engine.resolve(t).as_bytes().to_vec()`）。
    ///
    /// 返回 `*const LxSliceResult` 指向内部 `self.result`；生命周期与 `self` 绑定。
    pub fn query<R>(
        &mut self,
        session_id: u64,
        generation: u64,
        all: &[Candidate],
        start: u32,
        limit: u32,
        resolve: R,
    ) -> Result<*const LxSliceResult, LxStatus>
    where
        R: Fn(&TextRef) -> Vec<u8>,
    {
        // 清空旧状态。
        self.scratch.clear();
        self.candidates.clear();

        let total = u32::try_from(all.len()).map_err(|_| LxStatus::Internal)?;
        let start_usize = start as usize;
        let end_usize = (start_usize).saturating_add(limit as usize).min(all.len());
        let count = u32::try_from(end_usize - start_usize).map_err(|_| LxStatus::Internal)?;
        let has_more = u32::from((start as usize + count as usize) < all.len());

        // 第一阶段：拷贝文本进 scratch，记录每个 LxCandidate 的结构字段。
        for candidate in &all[start_usize..end_usize] {
            let text_bytes = resolve(&candidate.text);
            let source = match &candidate.text {
                TextRef::Static { .. } => LX_CAND_SOURCE_STATIC,
                TextRef::Owned(_) => LX_CAND_SOURCE_OWNED,
            };

            self.scratch.extend_from_slice(&text_bytes);

            // 先填充除 text.ptr 外的所有字段；text.ptr 第二阶段回填。
            self.candidates.push(LxCandidate {
                text: crate::abi::LxBytes {
                    ptr: ptr::null(), // 占位，第二阶段回填
                    len: u32::try_from(text_bytes.len()).map_err(|_| LxStatus::Internal)?,
                    _pad: 0,
                },
                key_span: u32::from(candidate.key_span),
                kind: candidate_kind(candidate.kind),
                source,
                flags: u32::from(candidate.kind == CandidateKind::English) * LX_CAND_FLAG_ENGLISH,
            });
        }

        // 第二阶段：回填 text.ptr。
        let scratch_base = self.scratch.as_ptr();
        let mut offset = 0usize;
        for lx_cand in &mut self.candidates {
            // SAFETY: offset 通过累加每条记录的 `text.len` 推导，与 scratch 写入顺序一致。
            lx_cand.text.ptr = unsafe { scratch_base.add(offset) };
            offset += lx_cand.text.len as usize;
        }

        // 填充 result。
        self.result.generation = generation;
        self.result.session_id = session_id;
        self.result.total = total;
        self.result.actual_start = start;
        self.result.count = count;
        self.result.has_more = has_more;
        self.result.items = if self.candidates.is_empty() {
            EMPTY_ITEMS
        } else {
            self.candidates.as_ptr()
        };

        Ok(&self.result as *const LxSliceResult)
    }
}

impl Default for SliceStore {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slice_store_empty() {
        let mut store = SliceStore::new();
        let result_ptr = store.query(100, 42, &[], 0, 10, |_| Vec::new()).unwrap();
        // SAFETY: 测试内有效。
        let result = unsafe { &*result_ptr };
        assert_eq!(result.generation, 42);
        assert_eq!(result.session_id, 100);
        assert_eq!(result.total, 0);
        assert_eq!(result.actual_start, 0);
        assert_eq!(result.count, 0);
        assert_eq!(result.has_more, 0);
        assert!(result.items.is_null());
    }

    #[test]
    fn slice_store_basic() {
        let candidates = vec![
            Candidate {
                text: TextRef::Owned("你好".to_string()),
                key_span: 2,
                kind: CandidateKind::Word,
            },
            Candidate {
                text: TextRef::Owned("世界".to_string()),
                key_span: 3,
                kind: CandidateKind::Sentence,
            },
        ];

        let mut store = SliceStore::new();
        let resolve = |t: &TextRef| match t {
            TextRef::Static { .. } => b"static".to_vec(),
            TextRef::Owned(s) => s.as_bytes().to_vec(),
        };
        let result_ptr = store.query(200, 10, &candidates, 0, 2, resolve).unwrap();
        // SAFETY: 测试内有效。
        let result = unsafe { &*result_ptr };
        assert_eq!(result.generation, 10);
        assert_eq!(result.session_id, 200);
        assert_eq!(result.total, 2);
        assert_eq!(result.actual_start, 0);
        assert_eq!(result.count, 2);
        assert_eq!(result.has_more, 0);
        assert!(!result.items.is_null());

        // 验证候选内容。
        let items = unsafe { core::slice::from_raw_parts(result.items, result.count as usize) };
        assert_eq!(items[0].key_span, 2);
        assert_eq!(items[0].kind, LX_CAND_KIND_WORD);
        assert_eq!(items[1].key_span, 3);
        assert_eq!(items[1].kind, LX_CAND_KIND_SENTENCE);

        // 验证文本。
        let text0 =
            unsafe { core::slice::from_raw_parts(items[0].text.ptr, items[0].text.len as usize) };
        assert_eq!(text0, "你好".as_bytes());
        let text1 =
            unsafe { core::slice::from_raw_parts(items[1].text.ptr, items[1].text.len as usize) };
        assert_eq!(text1, "世界".as_bytes());
    }

    #[test]
    fn slice_store_partial() {
        let candidates = vec![
            Candidate {
                text: TextRef::Owned("a".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
            Candidate {
                text: TextRef::Owned("b".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
            Candidate {
                text: TextRef::Owned("c".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
        ];

        let mut store = SliceStore::new();
        let resolve = |t: &TextRef| match t {
            TextRef::Static { .. } => b"static".to_vec(),
            TextRef::Owned(s) => s.as_bytes().to_vec(),
        };
        let result_ptr = store.query(300, 20, &candidates, 1, 2, resolve).unwrap();
        // SAFETY: 测试内有效。
        let result = unsafe { &*result_ptr };
        assert_eq!(result.total, 3);
        assert_eq!(result.actual_start, 1);
        assert_eq!(result.count, 2);
        assert_eq!(result.has_more, 0);

        let items = unsafe { core::slice::from_raw_parts(result.items, result.count as usize) };
        let text0 =
            unsafe { core::slice::from_raw_parts(items[0].text.ptr, items[0].text.len as usize) };
        assert_eq!(text0, b"b");
        let text1 =
            unsafe { core::slice::from_raw_parts(items[1].text.ptr, items[1].text.len as usize) };
        assert_eq!(text1, b"c");
    }

    #[test]
    fn slice_store_has_more() {
        let candidates = vec![
            Candidate {
                text: TextRef::Owned("1".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
            Candidate {
                text: TextRef::Owned("2".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
            Candidate {
                text: TextRef::Owned("3".to_string()),
                key_span: 1,
                kind: CandidateKind::Char,
            },
        ];

        let mut store = SliceStore::new();
        let resolve = |t: &TextRef| match t {
            TextRef::Static { .. } => b"static".to_vec(),
            TextRef::Owned(s) => s.as_bytes().to_vec(),
        };
        let result_ptr = store.query(400, 30, &candidates, 0, 2, resolve).unwrap();
        // SAFETY: 测试内有效。
        let result = unsafe { &*result_ptr };
        assert_eq!(result.total, 3);
        assert_eq!(result.count, 2);
        assert_eq!(result.has_more, 1);
    }

    #[test]
    fn slice_store_tail() {
        let candidates = vec![Candidate {
            text: TextRef::Owned("x".to_string()),
            key_span: 1,
            kind: CandidateKind::Char,
        }];

        let mut store = SliceStore::new();
        let resolve = |t: &TextRef| match t {
            TextRef::Static { .. } => b"static".to_vec(),
            TextRef::Owned(s) => s.as_bytes().to_vec(),
        };
        // start == total，空尾。
        let result_ptr = store.query(500, 40, &candidates, 1, 10, resolve).unwrap();
        // SAFETY: 测试内有效。
        let result = unsafe { &*result_ptr };
        assert_eq!(result.total, 1);
        assert_eq!(result.actual_start, 1);
        assert_eq!(result.count, 0);
        assert_eq!(result.has_more, 0);
        assert!(result.items.is_null());
    }
}
