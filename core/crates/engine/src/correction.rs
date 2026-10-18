//! 键盘纠错证据的本地核验（云端 L2 纠错候选 spec §2.1/§2.3，Task 1）。
//!
//! `CorrectionProposal` 是云端声称的「剩余键串 + ≤2 次单字节编辑 → 纠正键串 + 文本 + 规范
//! 音节」。引擎本地核验四步，顺序即错误类别优先级：
//! 1. 声明的原始键串逐字节等于当前剩余键（`Binding`）；
//! 2. 键串 / 文本 / 音节数在容量上限内（`Capacity`）；
//! 3. 编辑脚本合法且按**原坐标**升序重放后等于纠正键串（`Edit`）；
//! 4. 受限 DP 在当前方案下解出声明音节的全 `Exact` 路径，且 `Lexicon::find` 在当前静态 /
//!    用户词典找到同音同字的真实词条（`Reading`）。
//!
//! 全部通过才签发 `PreparedCorrection`：冻结签发时的引擎 revision、方案名、用户词典 epoch
//! 与真实词条 id，并用私有 `Arc` 绑定签发实例（Task 2）。install 原子登记（任一失效则整批
//! 拒绝），select 是唯一上屏路径：伪造、失效、重复、跨实例 token 一律不上屏、不学习。
//! 引擎不认识任何 AI 类型，不联网、不读时钟、不起线程。
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use dict::WordId;
use pinyin::{EdgeOptions, SpellingKind};

use crate::constants::{
    CORRECTION_EDIT_RATIO, CORRECTION_MAX_EDITS, CORRECTION_MAX_KEYS, CORRECTION_MAX_SYLLABLES,
    CORRECTION_MAX_TEXT_BYTES,
};
use crate::engine::Engine;

/// 一次单字节编辑（spec §2.3）：`at` 是**原始**剩余键串的字节偏移。`from` 为 None 表示插入
/// （`to` 落在原偏移 `at` 之前，`at == 键串长` 即追加）；`to` 为 None 表示删除；两者都有是
/// 替换。`from` 必须匹配原字节；同一 `at` 出现两次即重叠。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KeyboardEdit {
    pub at: u16,
    pub from: Option<u8>,
    pub to: Option<u8>,
}

/// 云端声称的纠错提案（spec §2.3）。键串只含 ASCII 小写：不支持转置、撇号 / 分隔、缩拼与
/// 半音节猜测，也不修改已选前缀。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CorrectionProposal {
    pub original_keys: Vec<u8>,
    pub corrected_keys: Vec<u8>,
    pub text: String,
    pub syllables: Vec<u16>,
    pub edits: Vec<KeyboardEdit>,
}

/// 核验失败类别（spec §2.3）：固定集合、不携带任何输入内容，宿主可安全上报与统计。
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum CorrectionError {
    /// 键串 / 文本 / 音节数超容量上限，或 DP 状态数越界。
    #[error("correction evidence exceeds capacity limits")]
    Capacity,
    /// 声明的原始键串不等于当前剩余键（提案与合成已漂移）。
    #[error("proposal original keys do not match remaining keys")]
    Binding,
    /// 编辑脚本非法：数量、密度、越界、重叠、`from` 不匹配、非小写字节，或重放结果不等于
    /// 纠正键串。
    #[error("keyboard edit script is invalid")]
    Edit,
    /// 输入方案不接受该纠错（v1 全拼与小鹤都支持；保留给未来的方案约束）。
    #[error("input scheme does not accept this correction")]
    Schema,
    /// 纠正键串解不出声明音节的全精确路径，或文本不在当前静态 / 用户词典。
    #[error("corrected keys or text fail local reading verification")]
    Reading,
    /// 签发后输入状态已变（由 Task 2 的 install / select 判定）。
    #[error("prepared correction is stale")]
    Stale,
}

/// 核验通过的纠错（spec §2.3）：冻结签发时的引擎 revision、方案名、用户词典 epoch、真实
/// 词条 id 与原始 / 纠正键串，并用私有 `Arc` 绑定签发实例。字段不外露：install / select 在
/// 引擎内部消费，外部无法伪造、无法跨实例挪用。
#[derive(Clone, Debug)]
pub struct PreparedCorrection {
    revision: u64,
    scheme: String,
    user_epoch: u32,
    word_id: WordId,
    original_keys: Vec<u8>,
    // 以下四个字段是回传宿主的证据（纠正键串 / 文本 / 规范音节 / 编辑脚本），install / select
    // 不读：上屏文本与读音一律由词典按 word_id 现查，不信任 Prepared 携带的副本。
    #[allow(dead_code)]
    corrected_keys: Vec<u8>,
    #[allow(dead_code)]
    text: String,
    #[allow(dead_code)]
    syllables: Vec<u16>,
    #[allow(dead_code)]
    edits: Vec<KeyboardEdit>,
    /// 签发实例的身份戳：`Arc::ptr_eq` 即同一 Engine（O(1)，无 DP、无词典查找）。
    origin: Arc<()>,
}

impl PreparedCorrection {
    /// 是否由持有 `identity` 的引擎签发。
    pub(crate) fn origin_matches(&self, identity: &Arc<()>) -> bool {
        Arc::ptr_eq(&self.origin, identity)
    }

    /// 签发时冻结的 revision / 方案 / 用户词典 epoch 与当前完全一致才有效。
    pub(crate) fn is_fresh(&self, revision: u64, scheme: &str, user_epoch: u32) -> bool {
        self.revision == revision && self.scheme == scheme && self.user_epoch == user_epoch
    }

    /// 核验过的真实词条 id（静态或用户词典内已存在的词，绝不新造）。
    pub(crate) fn word_id(&self) -> WordId {
        self.word_id
    }

    /// 候选消费的键数：**原始**剩余错键串长度，不是纠正键串长（spec §2.3）。
    pub(crate) fn key_span(&self) -> u16 {
        u16::try_from(self.original_keys.len()).unwrap_or(u16::MAX)
    }
}

/// 一次纠错上屏的凭据：进程内唯一、非零、单调发放；`Copy` 但无公开构造器，外部无法伪造。
/// checked-add 溢出后永久发放失败（纠错随之禁用，绝不回绕复用）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct CorrectionToken(u64);

impl CorrectionToken {
    /// 只读序号（跨 Task 3 的宿主回传用）；不提供任何构造途径。
    pub fn id(self) -> u64 {
        self.0
    }
}

/// 进程内唯一的纠错 token 发放器：所有 Engine 共享，跨实例不碰撞；只在 install（非按键
/// 路径）分配一次。
static NEXT_TOKEN: AtomicU64 = AtomicU64::new(1);

pub(crate) fn issue_correction_token() -> Option<CorrectionToken> {
    NEXT_TOKEN
        .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |next| {
            next.checked_add(1)
        })
        .ok()
        .map(CorrectionToken)
}

/// 四步核验；通过则按引擎当前状态签发。
pub(crate) fn prepare(
    engine: &Engine,
    proposal: &CorrectionProposal,
) -> Result<PreparedCorrection, CorrectionError> {
    check_binding(engine, proposal)?;
    check_capacity(engine, proposal)?;
    check_edits(proposal)?;
    let word_id = verify_reading(engine, proposal)?;
    Ok(PreparedCorrection {
        revision: engine.revision(),
        scheme: engine.config().scheme.protocol_key().into_owned(),
        user_epoch: engine.user_epoch(),
        word_id,
        original_keys: proposal.original_keys.clone(),
        corrected_keys: proposal.corrected_keys.clone(),
        text: proposal.text.clone(),
        syllables: proposal.syllables.clone(),
        edits: proposal.edits.clone(),
        origin: engine.correction_identity().clone(),
    })
}

/// 声明的原始键串必须逐字节等于当前剩余键（空合成绑定不上任何非空提案）。
fn check_binding(engine: &Engine, proposal: &CorrectionProposal) -> Result<(), CorrectionError> {
    if proposal.original_keys != engine.keys() {
        return Err(CorrectionError::Binding);
    }
    Ok(())
}

/// 键串受 4096 与 `max_keys` 更小值限制；文本 ≤ 1024 字节；音节 ≤ 32 个（spec §2.1）。
fn check_capacity(engine: &Engine, proposal: &CorrectionProposal) -> Result<(), CorrectionError> {
    let key_cap = CORRECTION_MAX_KEYS.min(engine.config().max_keys);
    let keys_fit =
        proposal.original_keys.len() <= key_cap && proposal.corrected_keys.len() <= key_cap;
    if !keys_fit
        || proposal.text.len() > CORRECTION_MAX_TEXT_BYTES
        || proposal.syllables.len() > CORRECTION_MAX_SYLLABLES
    {
        return Err(CorrectionError::Capacity);
    }
    Ok(())
}

/// 编辑脚本（spec §2.1）：1..=2 次、密度 4×次数 ≤ 原始键数、键串只含小写、逐编辑合法、
/// 按原坐标升序重放后必须等于声明的纠正键串。
fn check_edits(proposal: &CorrectionProposal) -> Result<(), CorrectionError> {
    let lowercase = |keys: &[u8]| keys.iter().all(|key| key.is_ascii_lowercase());
    if !lowercase(&proposal.original_keys) || !lowercase(&proposal.corrected_keys) {
        return Err(CorrectionError::Edit);
    }
    let edits = &proposal.edits;
    if edits.is_empty()
        || edits.len() > CORRECTION_MAX_EDITS
        || edits.len() * CORRECTION_EDIT_RATIO > proposal.original_keys.len()
    {
        return Err(CorrectionError::Edit);
    }
    for edit in edits {
        validate_edit(edit, &proposal.original_keys)?;
    }
    if replay(&proposal.original_keys, edits)? != proposal.corrected_keys {
        return Err(CorrectionError::Edit);
    }
    Ok(())
}

/// 单条编辑合法：无零效果编辑（`from` 与 `to` 都缺或相同）、偏移在界内（插入允许
/// `at == 键串长` 追加）、写入字节是小写、`from` 匹配原字节。带 `from` 的越界分支先于索引
/// 原键串的分支求值，`original[at]` 不会越界。
fn validate_edit(edit: &KeyboardEdit, original: &[u8]) -> Result<(), CorrectionError> {
    let at = usize::from(edit.at);
    let len = original.len();
    match (edit.from, edit.to) {
        (None, None) => Err(CorrectionError::Edit),
        (Some(from), Some(to)) if from == to => Err(CorrectionError::Edit),
        (Some(_), _) if at >= len => Err(CorrectionError::Edit),
        (None, Some(_)) if at > len => Err(CorrectionError::Edit),
        (_, Some(to)) if !to.is_ascii_lowercase() => Err(CorrectionError::Edit),
        (Some(from), _) if original[at] != from => Err(CorrectionError::Edit),
        _ => Ok(()),
    }
}

/// 按原坐标升序重放（spec §2.1）：复制编辑点之间未触碰的区间，插入不消费原字节，替换 /
/// 删除消费一个。同一 `at` 出现两次即重叠，拒绝。
fn replay(original: &[u8], edits: &[KeyboardEdit]) -> Result<Vec<u8>, CorrectionError> {
    let mut sorted = edits.to_vec();
    sorted.sort_by_key(|edit| edit.at);
    if sorted.windows(2).any(|pair| pair[0].at == pair[1].at) {
        return Err(CorrectionError::Edit);
    }
    let mut out = Vec::with_capacity(original.len() + sorted.len());
    let mut cursor = 0usize;
    for edit in &sorted {
        let at = usize::from(edit.at);
        out.extend_from_slice(&original[cursor..at]);
        cursor = if edit.from.is_some() { at + 1 } else { at };
        if let Some(to) = edit.to {
            out.push(to);
        }
    }
    out.extend_from_slice(&original[cursor..]);
    Ok(out)
}

/// 读音核验（spec §2.1）：受限 DP 证明纠正键串在当前方案（双拼不借全拼规则兜底）下能切成
/// 声明音节的逐条全 `Exact` 路径并覆盖全部键，再经 `Lexicon::find` 找到同音同字的真实词条。
fn verify_reading(
    engine: &Engine,
    proposal: &CorrectionProposal,
) -> Result<WordId, CorrectionError> {
    if proposal.syllables.is_empty() || proposal.text.is_empty() {
        return Err(CorrectionError::Reading);
    }
    if !exact_path_exists(engine, &proposal.corrected_keys, &proposal.syllables)? {
        return Err(CorrectionError::Reading);
    }
    engine
        .lexicon()
        .find(&proposal.syllables, &proposal.text)
        .ok_or(CorrectionError::Reading)
}

/// 受限 DP：状态 (字节偏移, 已匹配音节数)，只走 `EdgeOptions::PLAIN` 下 `kind` 为 `Exact`
/// 且 spec 为完整单音节的边；状态数 ≤ (4096+1)×(32+1)，不做指数枚举（spec §2.1）。
pub(crate) fn exact_path_exists(
    engine: &Engine,
    keys: &[u8],
    syllables: &[u16],
) -> Result<bool, CorrectionError> {
    let cols = keys.len() + 1;
    let cells = (syllables.len() + 1)
        .checked_mul(cols)
        .ok_or(CorrectionError::Capacity)?;
    let mut reachable = vec![false; cells];
    reachable[0] = true;
    for offset in 0..keys.len() {
        for matched in 0..syllables.len() {
            if reachable[matched * cols + offset] {
                extend_exact_edges(engine, keys, syllables, &mut reachable, offset, matched);
            }
        }
    }
    Ok(reachable[syllables.len() * cols + keys.len()])
}

/// 从 (offset, matched) 扩展所有「恰好读出第 matched 个声明音节」的全精确边。
fn extend_exact_edges(
    engine: &Engine,
    keys: &[u8],
    syllables: &[u16],
    reachable: &mut [bool],
    offset: usize,
    matched: usize,
) {
    let cols = keys.len() + 1;
    let edges = engine
        .config()
        .scheme
        .edges_at(keys, offset, &EdgeOptions::PLAIN);
    for edge in edges {
        let hits = edge.kind == SpellingKind::Exact
            && edge.spec.is_exact()
            && edge.spec.lo == syllables[matched];
        if hits {
            let next = offset + usize::from(edge.len);
            reachable[(matched + 1) * cols + next] = true;
        }
    }
}
