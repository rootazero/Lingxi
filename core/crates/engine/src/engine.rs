//! 引擎门面：事件 → 合成状态 → 词图 → 候选/preedit → `Frame`。按键路径永不 panic、永不
//! 返回错误：非法键忽略，越界选择回显，上下文变化整体重放。学习接线（挂 learner、上屏回调、
//! 落盘委托）在 `engine/learning.rs`。
mod auxiliary;
mod deferred;
mod l2;
mod learning;
mod parse_proof;
mod personal_expressions;
mod preview;
mod selection;

use std::path::Path;
use std::sync::Arc;

use dict::{LexiconCatalog, LexiconSnapshot, WordId};
use pinyin::quanpin::SEPARATOR_KEY;
use pinyin::{FuzzyMask, InputScheme};

use crate::auxiliary::{AuxiliaryConfig, AuxiliaryIndex, AuxiliaryState};
use crate::base::Base;
use crate::candidates::assemble::{CandidatePolicy, assemble_with_resources_evidence};
use crate::candidates::completion::completions;
use crate::candidates::evidence::{ResourcePolicy, sort_and_place_resources};
use crate::candidates::prefix::{merge, rank_with_lattice, shuangpin_fallback_rank};
use crate::candidates::sentence::{Sentence, sentences};
use crate::commit::{LastWord, candidate_segments, raw_segment};
use crate::composition::{Composition, Push, Segment, is_composition_key};
use crate::config::EngineConfig;
use crate::constants::{CORRECTION_MAX_PROPOSALS, EXPLAIN_LOSERS, SENTENCE_ALTERNATIVES};
use crate::correction::{
    CorrectionError, CorrectionProposal, CorrectionToken, PreparedCorrection,
    issue_correction_token,
};
use crate::error::Error;
use crate::lattice::Lattice;
use crate::learner::Learner;
use crate::lexicon::Lexicon;
use crate::preedit::build_preedit;
use crate::scorer::{Context, Scorer};
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    active_scheme: EngineScheme,
    wubi86: wubi::State,
    base: Base,
    draft_destination: bool,
    utility_candidates: Vec<Candidate>,
    utility_raw: Option<String>,
    selected_utility: Option<u64>,
    config: EngineConfig,
    /// 辅助码开关与引导符（默认关闭；未配置时不接管任何按键）。
    aux_config: AuxiliaryConfig,
    /// 不可变辅助码表（`None` = 未挂载）。
    auxiliary_index: Option<AuxiliaryIndex>,
    /// 独立辅助段状态（活跃 + 已输码）。
    auxiliary: AuxiliaryState,
    auxiliary_candidates: Option<auxiliary::FrozenCandidates>,
    composition: Composition,
    lattice: Lattice,
    /// 上一次上屏的末词：下一次合成的首词上下文与个人 n-gram 前文；`reset()` 清空。
    last_commit: Option<LastWord>,
    joined_words: crate::scorer::JoinedWords,
    learner: Option<Box<dyn Learner>>,
    /// Latest host-injected UTC day; applied to learning only at an idle boundary.
    learning_day: Option<u32>,
    /// 学习开关（默认开）：关时不调 `on_commit`，用户词与个人分照常参与打分。
    learning: bool,
    selection_threshold: crate::SelectionThreshold,
    /// 调过 `on_commit` 且此后没有成功的 `persist`（spec §8.3「脏标记归引擎」）。
    dirty: bool,
    /// `reset()` 时 `dirty` 为真：提示宿主落盘；任一次 `persist` 调用后清零。
    reset_pending: bool,
    /// 上次读到的 `Learner::user_words_epoch`；变了就重解析末词 id。
    user_epoch: u32,
    /// 纠错 revision：剩余键、合成状态或用户词典 epoch 每变一次 +1（回绕只判变不判等）；
    /// `prepare_correction` 签发时冻结，install / select 比对。
    revision: u64,
    /// 纠错签发实例的身份戳：Prepared 私有克隆它，install 用 `Arc::ptr_eq` 验明正身。
    correction_identity: Arc<()>,
    /// 纠错登记表（≤ `CORRECTION_MAX_PROPOSALS` 项）：状态变化只推进 revision 使登记项失效，
    /// 堆内存由 install / maintain 回收，键入路径不打批释放。
    corrections: Vec<RegisteredCorrection>,
    capturing_selection: bool,
    deferred_selection: deferred::DeferredSelection,
    pending_usage: Option<statistics::UsageDelta>,
    pending_confirmed_expression: Option<crate::ConfirmedExpression>,
    pub(crate) ai_commits: crate::l2_token::CommitRegistry,
    adopted_snapshot: Option<LexiconSnapshot>,
    personal_expressions: std::cell::RefCell<personal_expressions::Registry>,
    expression_memory: crate::expression_memory::ExpressionMemory,
}

/// 一条已登记的纠错：token 一次性，select 消费或失效后回收。
struct RegisteredCorrection {
    token: CorrectionToken,
    prepared: PreparedCorrection,
}

/// 未登记的整批纠错安装；借用锁定实例与 revision，drop 不产生可选 token。
#[must_use]
pub struct CorrectionInstall<'a> {
    engine: &'a mut Engine,
    prepared: Vec<PreparedCorrection>,
    tokens: Vec<CorrectionToken>,
}

impl CorrectionInstall<'_> {
    /// 排除显示 stable ID；尚未登记的 token 可重签，显示身份在 preview/finalize 间不变。
    pub fn exclude_token_ids(&mut self, forbidden: &[u64]) -> Result<(), CorrectionError> {
        for token in &mut self.tokens {
            while forbidden.contains(&token.id()) {
                *token = issue_correction_token().ok_or(CorrectionError::Capacity)?;
            }
        }
        Ok(())
    }

    pub fn tokens(&self) -> &[CorrectionToken] {
        &self.tokens
    }

    /// 容量已在 stage 预留；这里无校验、无分配、无失败分支。
    pub fn commit(self) -> Vec<CorrectionToken> {
        self.engine.corrections.extend(
            self.prepared
                .into_iter()
                .zip(self.tokens.iter().copied())
                .map(|(prepared, token)| RegisteredCorrection { token, prepared }),
        );
        self.tokens
    }
}

mod wubi;
pub use wubi::EngineScheme;

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine {
            base,
            draft_destination: false,
            utility_candidates: Vec::new(),
            utility_raw: None,
            selected_utility: None,
            active_scheme: EngineScheme::Phonetic(config.scheme.clone()),
            wubi86: wubi::State::default(),
            config,
            aux_config: AuxiliaryConfig::default(),
            auxiliary_index: None,
            auxiliary: AuxiliaryState::default(),
            auxiliary_candidates: None,
            composition: Composition::default(),
            lattice: Lattice::new(Context::Start),
            last_commit: None,
            joined_words: Default::default(),
            learner: None,
            learning_day: None,
            learning: true,
            selection_threshold: Default::default(),
            dirty: false,
            reset_pending: false,
            user_epoch: 0,
            revision: 0,
            correction_identity: Arc::new(()),
            corrections: Vec::new(),
            capturing_selection: false,
            deferred_selection: deferred::DeferredSelection::Idle,
            pending_usage: None,
            pending_confirmed_expression: None,
            ai_commits: crate::l2_token::CommitRegistry::new(),
            adopted_snapshot: None,
            personal_expressions: Self::expression_registry(),
            expression_memory: Default::default(),
        }
    }

    /// Hot-replace dictionary data while preserving the host, learner, and input settings.
    /// The active composition is cleared so no preedit can be interpreted against old data.
    /// Commit targets are cleared with AI registrations because their document anchor belongs to
    /// the replaced frame; the host must set a fresh target before requesting L2 preview again.
    pub fn reload_base(&mut self, base: Base) -> Frame {
        self.adopt_base(base, false);
        self.frame()
    }

    fn adopt_base(&mut self, base: Base, preserve_wubi_frame: bool) {
        self.clear_expression_memory();
        self.clear_auxiliary();
        self.base = base;
        if !preserve_wubi_frame {
            self.wubi86.candidates.clear();
            self.composition.clear();
        }
        self.lattice = Lattice::new(Context::Start);
        self.last_commit = None;
        self.corrections.clear();
        self.ai_commits.entries.clear();
        self.ai_commits.associations.clear();
        self.ai_commits.target = None;
        self.adopted_snapshot = None;
        if !preserve_wubi_frame {
            self.advance_revision();
            self.settle();
        }
    }

    pub fn reload_snapshot(
        &mut self,
        root: &Path,
        snapshot: &LexiconSnapshot,
    ) -> Result<Frame, Error> {
        let (frame, diagnostics) = self.reload_snapshot_with_diagnostics(root, snapshot)?;
        for diagnostic in diagnostics {
            eprintln!("Skipping dictionary extension {diagnostic}");
        }
        Ok(frame)
    }

    pub fn reload_snapshot_with_diagnostics(
        &mut self,
        root: &Path,
        snapshot: &LexiconSnapshot,
    ) -> Result<(Frame, Vec<String>), Error> {
        if self
            .adopted_snapshot
            .as_ref()
            .is_some_and(|current| current.same_content(snapshot))
        {
            return Ok((self.frame(), Vec::new()));
        }
        let (mut next, diagnostics) = Base::open_snapshot_with_diagnostics(root, snapshot)?;
        // English and emoji live outside catalog snapshots; keep the host-owned indexes while
        // replacing only dictionary/domain/LM data. Moving them happens after the fallible open.
        next.english = self.base.english.take();
        next.emoji = self.base.emoji.take();
        next.emoji_error = self.base.emoji_error.take();
        let frame = self.reload_base(next);
        self.adopted_snapshot = Some(snapshot.clone());
        Ok((frame, diagnostics))
    }

    pub fn reload_snapshot_with_sidecars(
        &mut self,
        root: &Path,
        snapshot: &LexiconSnapshot,
        english_path: Option<&Path>,
        emoji_path: Option<&Path>,
        preserve_wubi_frame: bool,
    ) -> Result<Frame, Error> {
        let (frame, diagnostics) = self.reload_snapshot_with_sidecars_with_diagnostics(
            root,
            snapshot,
            english_path,
            emoji_path,
            preserve_wubi_frame,
        )?;
        for diagnostic in diagnostics {
            eprintln!("Skipping dictionary extension {diagnostic}");
        }
        Ok(frame)
    }

    pub fn reload_snapshot_with_sidecars_with_diagnostics(
        &mut self,
        root: &Path,
        snapshot: &LexiconSnapshot,
        english_path: Option<&Path>,
        emoji_path: Option<&Path>,
        preserve_wubi_frame: bool,
    ) -> Result<(Frame, Vec<String>), Error> {
        if english_path.is_none()
            && emoji_path.is_none()
            && self.base.english.is_none()
            && self.base.emoji.is_none()
            && self.base.emoji_error().is_none()
            && self
                .adopted_snapshot
                .as_ref()
                .is_some_and(|current| current.same_content(snapshot))
        {
            return Ok((self.frame(), Vec::new()));
        }
        let (mut next, diagnostics) = Base::open_snapshot_with_diagnostics(root, snapshot)?;
        if let Some(path) = english_path {
            next = next.with_english_path(path);
            if next
                .english
                .as_ref()
                .and_then(|index| index.error())
                .is_some()
            {
                return Err(Error::InvalidSidecar("English"));
            }
        }
        if let Some(path) = emoji_path {
            next = next.with_emoji_path(path);
            if next.emoji_error().is_some() {
                return Err(Error::InvalidSidecar("Emoji"));
            }
        }
        self.adopt_base(next, preserve_wubi_frame && self.is_wubi86());
        self.adopted_snapshot = Some(snapshot.clone());
        Ok((self.frame(), diagnostics))
    }
    pub fn reload_catalog(&mut self, root: &Path) -> Result<Frame, Error> {
        let catalog = LexiconCatalog::new(root)?;
        let snapshot = catalog.snapshot();
        self.reload_snapshot(root, snapshot.as_ref())
    }

    pub fn config(&self) -> &EngineConfig {
        &self.config
    }

    /// 切换输入方案（settings UI Task 2，2026-10-18）：`same_behavior` 为真时丢弃入参、保留
    /// `config.scheme` 原句柄与全部状态，返回当前帧（真 no-op）。否则安装新方案、清空未提交合成
    /// （复用 `Escape` 的「清 composition、不清 `last_commit`」路径），保留 `last_commit`、`base`、
    /// `learner`、`dirty`、`reset_pending` 与 tick；重建空词图，返回空帧。不调 `reset`（会清
    /// `last_commit`）、不调 `on_commit`、不推进 tick、不自动上屏、不把旧按键按新方案重解释。
    pub fn set_scheme(&mut self, scheme: InputScheme) -> Frame {
        if self.is_wubi86() {
            self.config.scheme = scheme.clone();
            self.active_scheme = EngineScheme::Phonetic(scheme);
            self.clear_wubi_context();
            return self.frame();
        }
        if self.config.scheme.same_behavior(&scheme) {
            return self.frame();
        }
        self.clear_expression_memory();
        self.active_scheme = EngineScheme::Phonetic(scheme.clone());
        self.config.scheme = scheme;
        self.clear_auxiliary();
        if !self.composition.is_empty() {
            self.advance_revision();
        }
        self.composition.clear();
        self.settle();
        self.frame()
    }

    /// 简拼开关（settings UI Task 3，2026-10-18）：只禁止之后新生成的全拼 `Abbrev`（声母简拼）
    /// 边，`Partial`（末尾半音节）与双拼末尾单键照常；不改变 `abbrev_penalty` /
    /// `abbrev_span_candidates`（仍作 `--tune` 调参项）。值不变为真 no-op，返回当前帧；
    /// 值变化时沿用 `set_scheme` 的「清 composition、保 context」路径（清空未提交合成并推进
    /// revision，保留 `last_commit`、`base`、`learner`、`dirty`、`reset_pending` 与 tick）。
    pub fn set_jianpin_enabled(&mut self, enabled: bool) -> Frame {
        if self.config.jianpin_enabled == enabled {
            return self.frame();
        }
        self.clear_expression_memory();
        self.config.jianpin_enabled = enabled;
        self.clear_auxiliary();
        if !self.composition.is_empty() {
            self.advance_revision();
        }
        self.composition.clear();
        self.settle();
        self.frame()
    }

    /// 模糊音掩码（settings UI Task 6，2026-10-21）：位序与 `pinyin::FUZZY_RULES` 一致，
    /// 一位一条规则。值不变为真 no-op，返回当前帧；值变化时沿用 `set_scheme` 的「清
    /// composition、保 context」路径（清空未提交合成并推进 revision，保留 `last_commit`、
    /// `base`、`learner`、`dirty`、`reset_pending` 与 tick），不把旧按键按新掩码重解释。
    pub fn set_fuzzy_mask(&mut self, fuzzy: FuzzyMask) -> Frame {
        if self.config.fuzzy == fuzzy {
            return self.frame();
        }
        self.clear_expression_memory();
        self.config.fuzzy = fuzzy;
        self.clear_auxiliary();
        if !self.composition.is_empty() {
            self.advance_revision();
        }
        self.composition.clear();
        self.settle();
        self.frame()
    }

    /// 候选总数上限（settings UI Task 6）：由 FFI 层保证 `max >= 1`；与 `set_fuzzy_mask`
    /// 同一条「清 composition、保 context」路径。值不变为真 no-op。
    pub fn set_max_candidates(&mut self, max: usize) -> Frame {
        let max = max.max(1);
        if self.config.max_candidates == max {
            return self.frame();
        }
        self.clear_expression_memory();
        self.config.max_candidates = max;
        self.clear_auxiliary();
        if !self.composition.is_empty() {
            self.advance_revision();
        }
        self.composition.clear();
        self.settle();
        self.frame()
    }

    /// 引擎学习开关的当前值（宿主恢复暂停状态时读取；不改变任何状态）。
    pub fn learning_enabled(&self) -> bool {
        self.learning
    }

    /// 基础词库是否带语言模型；供设置页展示词库能力（只读）。
    pub fn has_language_model(&self) -> bool {
        self.base.lm.is_some()
    }

    /// 基础词库词条数 / 键数（只读，供设置页展示）。
    pub fn dictionary_entry_count(&self) -> usize {
        self.base.dict.len()
    }

    pub fn dictionary_key_count(&self) -> usize {
        self.base.dict.key_count()
    }

    /// 剩余（未上屏）按键。
    pub fn keys(&self) -> &[u8] {
        &self.composition.keys
    }

    /// 当前纠错 revision（Task 2 的 install 比对它判 `Stale`）。
    pub(crate) fn revision(&self) -> u64 {
        self.revision
    }

    /// 上次读到的 `Learner::user_words_epoch`（纠错签发时一并冻结）。
    pub(crate) fn user_epoch(&self) -> u32 {
        self.user_epoch
    }

    /// 输入状态每变一次推进 revision。
    fn advance_revision(&mut self) {
        self.cancel_pending_selection();
        self.revision = self.revision.wrapping_add(1);
    }

    /// 核验云端纠错提案（云端 L2 纠错候选 spec §2.1/§2.3，Task 1）：编辑脚本按原坐标重放、
    /// 受限 DP 核对声明音节、`Lexicon::find` 核验文本读音；全部通过才签发绑定当前状态的
    /// `PreparedCorrection`。安装（install）与上屏（select）归 Task 2。
    pub fn prepare_correction(
        &self,
        proposal: &CorrectionProposal,
    ) -> Result<PreparedCorrection, CorrectionError> {
        if self.is_wubi86() {
            return Err(CorrectionError::Schema);
        }
        crate::correction::prepare(self, proposal)
    }

    /// 纠错签发实例的身份戳（仅 `correction` 模块签发 Prepared 时克隆）。
    pub(crate) fn correction_identity(&self) -> &Arc<()> {
        &self.correction_identity
    }

    /// 登记纠错提案（非按键路径，spec §2.3）。原子生效：任一 Prepared 不属于本引擎
    /// （`Binding`）或已失效（`Stale`），整批都不登记；一次最多 `CORRECTION_MAX_PROPOSALS`
    /// 个，超出报 `Capacity`。登记前先回收已失效项。登记本身不上屏、不学习。
    pub fn install_corrections(
        &mut self,
        prepared: Vec<PreparedCorrection>,
    ) -> Result<Vec<CorrectionToken>, CorrectionError> {
        Ok(self.stage_corrections(prepared)?.commit())
    }

    /// 只签发未登记 token；宿主可先用真实 ID 完成编码与分配，再不可失败地 commit。
    /// 丢弃 guard 不改变登记表；序号允许有空洞，永不复用。Arc 身份门禁保持不变。
    pub fn stage_corrections(
        &mut self,
        prepared: Vec<PreparedCorrection>,
    ) -> Result<CorrectionInstall<'_>, CorrectionError> {
        if prepared.len() > CORRECTION_MAX_PROPOSALS {
            return Err(CorrectionError::Capacity);
        }
        for item in &prepared {
            if !item.origin_matches(&self.correction_identity) {
                return Err(CorrectionError::Binding);
            }
            if !item.is_fresh(
                self.revision,
                self.config.scheme.protocol_key().as_ref(),
                self.user_epoch,
            ) {
                return Err(CorrectionError::Stale);
            }
        }
        self.reclaim_corrections();
        if self.corrections.len() + prepared.len() > CORRECTION_MAX_PROPOSALS {
            return Err(CorrectionError::Capacity);
        }
        self.corrections
            .try_reserve(prepared.len())
            .map_err(|_| CorrectionError::Capacity)?;
        let mut tokens = Vec::new();
        tokens
            .try_reserve_exact(prepared.len())
            .map_err(|_| CorrectionError::Capacity)?;
        for _ in &prepared {
            tokens.push(issue_correction_token().ok_or(CorrectionError::Capacity)?);
        }
        Ok(CorrectionInstall {
            engine: self,
            prepared,
            tokens,
        })
    }

    /// 选中纠错候选（唯一上屏路径）：未知 / 失效 / 跨实例 token 一律回显当前帧、不上屏、
    /// 不学习；有效 token 消费后按真实词条走既有 `select_candidate` → `finish_commit` →
    /// `Learner::on_commit` 路径，学习的是规范词与规范读音。`key_span` 消费**原始**剩余
    /// 错键串长，与 prepare 时用户看到的组合一致。
    pub fn select_correction(&mut self, token: CorrectionToken) -> Frame {
        self.select_correction_with_intent(token, crate::SelectionIntent::Passive)
    }

    pub fn select_correction_with_intent(
        &mut self,
        token: CorrectionToken,
        intent: crate::SelectionIntent,
    ) -> Frame {
        let Some(index) = self
            .corrections
            .iter()
            .position(|entry| entry.token == token)
        else {
            return self.frame();
        };
        let fresh = self.corrections[index].prepared.is_fresh(
            self.revision,
            self.config.scheme.protocol_key().as_ref(),
            self.user_epoch,
        );
        if !fresh {
            return self.frame();
        }
        let prepared = self.corrections.swap_remove(index).prepared;
        let word_id = prepared.word_id();
        let candidate = Candidate {
            text: TextRef::Static { word_id },
            key_span: prepared.key_span(),
            kind: kind_of(&self.lexicon(), word_id),
        };
        let commit = self.select_candidate(candidate, &[], intent);
        let mut frame = self.frame();
        frame.commit = commit;
        frame.confirmed_expression = self.pending_confirmed_expression.take();
        frame.usage = self.pending_usage.take();
        frame
    }

    /// 回收已失效的登记项（install / maintain 时调用；键入路径只推进 revision）。
    pub(crate) fn reclaim_corrections(&mut self) {
        let (revision, scheme, epoch) = (
            self.revision,
            self.config.scheme.protocol_key().into_owned(),
            self.user_epoch,
        );
        self.corrections
            .retain(|entry| entry.prepared.is_fresh(revision, &scheme, epoch));
    }

    /// 本次合成里已上屏的段数。
    pub fn segment_count(&self) -> usize {
        self.composition.segments.len()
    }

    /// 上次上屏的末词（id、文本、规范音节）；`reset()` 后与以占位弧结尾的上屏后为 None。
    pub fn last_commit(&self) -> Option<&LastWord> {
        self.last_commit.as_ref()
    }

    /// Confirm a host-verified output using only the canonical commit fact.
    pub fn observe_expression_output(&mut self, receipt_id: u64, field_scope: u64, now_ms: u64) {
        if self
            .expression_memory
            .observe(receipt_id, field_scope, now_ms)
        {
            self.advance_revision();
        }
    }

    pub fn clear_expression_memory(&mut self) {
        self.cancel_pending_selection();
        if self.expression_memory.clear() {
            self.advance_revision();
        }
    }

    pub fn advance_expression_time(&mut self, now_ms: u64) {
        if self.expression_memory.advance(now_ms) {
            self.advance_revision();
        }
    }

    pub(crate) fn draft_composition(&self) -> Composition {
        self.composition.clone()
    }

    pub(crate) fn restore_draft_composition(&mut self, composition: Composition) {
        self.composition = composition;
        self.advance_revision();
        self.relattice();
    }

    /// Temporary full-span L1 preview, including already selected composition segments.
    /// Never accepts a raw fallback as a completed Chinese source.
    pub fn complete_draft_preview(&self) -> Option<String> {
        let (_, candidates) = self.candidate_list(0, 1);
        let candidate = candidates.first()?;
        if usize::from(candidate.key_span) != self.composition.keys.len()
            || matches!(
                candidate.kind,
                CandidateKind::Raw | CandidateKind::Utility { .. }
            )
        {
            return None;
        }
        Some(self.composition.committed_text() + self.resolve(&candidate.text))
    }

    /// Uses the ordinary decoder and selection path with a draft commit destination.
    pub fn handle_for_draft(
        &mut self,
        event: KeyEvent,
        intent: crate::SelectionIntent,
    ) -> crate::utilities::translation::DraftFrame {
        self.draft_destination = true;
        let mut frame = self.handle_with_all_candidates(event, intent);
        self.draft_destination = false;
        let accepted = frame.commit.take();
        crate::utilities::translation::DraftFrame { frame, accepted }
    }

    pub fn handle(&mut self, event: KeyEvent) -> Frame {
        self.handle_with_selection_intent(event, crate::SelectionIntent::Passive)
    }

    pub fn handle_with_selection_intent(
        &mut self,
        event: KeyEvent,
        intent: crate::SelectionIntent,
    ) -> Frame {
        self.handle_with_candidate_limit(event, intent, self.config.max_candidates)
    }

    /// Complete candidates from this same key transaction, for a host that owns paging.
    /// The ordinary handle/frame methods retain their configured first-page limit.
    pub fn handle_with_all_candidates(
        &mut self,
        event: KeyEvent,
        intent: crate::SelectionIntent,
    ) -> Frame {
        self.handle_with_candidate_limit(event, intent, usize::MAX)
    }

    fn handle_with_candidate_limit(
        &mut self,
        event: KeyEvent,
        intent: crate::SelectionIntent,
        limit: usize,
    ) -> Frame {
        if self.is_wubi86() {
            return self.handle_wubi86(event, limit);
        }
        if !self.draft_destination
            && (self.expression_memory.pending.is_some()
                || matches!(
                    event,
                    KeyEvent::Backspace | KeyEvent::Escape | KeyEvent::Enter
                )
                || matches!(event, KeyEvent::Space) && self.composition.is_empty())
        {
            self.clear_expression_memory();
        }
        let nine = self.config.scheme == InputScheme::NineKey;
        let commit = match event {
            KeyEvent::Digit(digit) => {
                if nine && (pinyin::nine_key::is_key(digit) || digit == b'1') {
                    self.push_key(if digit == b'1' { b'\'' } else { digit });
                }
                None
            }
            KeyEvent::SelectPinyin(index) => {
                self.pin_pinyin(index);
                None
            }
            KeyEvent::Char(key) => {
                if key.is_ascii_digit()
                    && !self.composition.is_empty()
                    && !self.auxiliary.is_active()
                {
                    if self.composition.push_literal_key(key, self.config.max_keys) == Push::Pushed
                    {
                        self.advance_revision();
                        self.relattice();
                    }
                } else if !nine {
                    self.push_key(key);
                }
                None
            }
            KeyEvent::Backspace => {
                self.backspace();
                None
            }
            KeyEvent::Escape => {
                if self.auxiliary.is_active() {
                    self.clear_auxiliary();
                } else if !self.composition.is_empty() {
                    self.advance_revision();
                    self.composition.clear();
                    self.settle();
                }
                None
            }
            KeyEvent::Space if !self.can_confirm_candidate(0) => None,
            KeyEvent::Space => self.select(0, intent),
            KeyEvent::Select(index) => self.select(index, intent),
            KeyEvent::Enter
                if nine
                    && self.composition.keys.iter().enumerate().any(|(at, k)| {
                        pinyin::nine_key::is_key(*k) && !self.composition.is_literal(at)
                    }) =>
            {
                None
            }
            KeyEvent::Enter => self.enter(),
        };
        let mut frame = self.frame_with_candidate_limit(limit);
        frame.commit = commit;
        frame.confirmed_expression = self.pending_confirmed_expression.take();
        frame.usage = self.pending_usage.take();
        frame
    }

    pub fn set_utility_candidates(&mut self, candidates: Vec<Candidate>, raw: Option<String>) {
        self.replace_utility_candidates(candidates, raw);
    }

    pub(crate) fn replace_utility_candidates(
        &mut self,
        candidates: Vec<Candidate>,
        raw: Option<String>,
    ) -> bool {
        if self.is_wubi86() || (self.utility_candidates == candidates && self.utility_raw == raw) {
            return false;
        }
        self.utility_candidates = candidates;
        self.utility_raw = raw;
        true
    }

    pub fn take_selected_utility(&mut self) -> Option<u64> {
        self.selected_utility.take()
    }

    pub fn reset(&mut self) {
        self.wubi86.candidates.clear();
        self.utility_candidates.clear();
        self.utility_raw = None;
        self.selected_utility = None;
        self.clear_expression_memory();
        self.clear_auxiliary();
        self.advance_revision();
        self.ai_commits.entries.clear();
        self.ai_commits.associations.clear();
        self.ai_commits.target = None;
        self.composition.clear();
        self.last_commit = None;
        if self.dirty {
            self.reset_pending = true;
        }
        self.settle();
    }

    /// 当前组合键的显示文本（仅供宿主显示，不参与上屏）。
    ///
    /// 全拼和五笔返回原始组合键；双拼按方案解码成标准拼音（如小鹤 `uurufa` → `shurufa`）。
    /// 上屏仍走 `enter` / 选词，**不**读这里的结果。
    pub fn display_pinyin(&self) -> String {
        if self.is_wubi86() {
            return std::str::from_utf8(self.keys())
                .unwrap_or_default()
                .to_owned();
        }
        if self.config.scheme == InputScheme::NineKey && self.composition.pinyin_pins.is_empty() {
            let (sentences, candidates) = self.candidate_list(0, 1);
            if let Some(sentence) = candidates.first().and_then(|candidate| {
                sentences.iter().find(|s| {
                    s.text == self.resolve(&candidate.text)
                        && s.all_exact
                        && !s.bounds.iter().any(|b| b.raw)
                })
            }) {
                let lexicon = self.lexicon();
                let mut syllables = Vec::new();
                for part in &sentence.parts {
                    if let crate::candidates::sentence::Part::Word(id) = part
                        && let Some(ids) = lexicon.key_of(*id)
                    {
                        syllables.extend(ids.into_iter().filter_map(pinyin::syllable));
                    }
                }
                if !syllables.is_empty() {
                    return syllables.join("'");
                }
            }
        }
        let offset = self.composition.total_keys() - self.composition.keys.len();
        let literal_positions = self
            .composition
            .literal_keys
            .iter()
            .filter_map(|&at| at.checked_sub(offset))
            .filter(|&at| at < self.composition.keys.len())
            .collect::<Vec<_>>();
        if literal_positions.is_empty() {
            return self.config.scheme.display_pinyin(&self.composition.keys);
        }
        let mut display = String::with_capacity(self.composition.keys.len() * 2);
        let mut start = 0;
        for at in literal_positions {
            display.push_str(
                &self
                    .config
                    .scheme
                    .display_pinyin(&self.composition.keys[start..at]),
            );
            display.push(char::from(self.composition.keys[at]));
            start = at + 1;
        }
        display.push_str(
            &self
                .config
                .scheme
                .display_pinyin(&self.composition.keys[start..]),
        );
        display
    }

    fn pinyin_choices(&self) -> Vec<crate::types::PinyinChoice> {
        if self.is_wubi86() {
            return Vec::new();
        }
        if self.config.scheme != InputScheme::NineKey {
            return Vec::new();
        }
        let keys = self.composition.decoding_keys();
        let start = keys
            .iter()
            .position(|k| pinyin::nine_key::is_key(*k))
            .unwrap_or(keys.len());
        pinyin::nine_key::choices(&keys[start..])
            .into_iter()
            .take(64)
            .map(|(text, len)| crate::types::PinyinChoice {
                text,
                key_span: len as u16,
            })
            .collect()
    }

    fn pin_pinyin(&mut self, index: u32) {
        let Some(choice) = self.pinyin_choices().get(index as usize).cloned() else {
            return;
        };
        let Some(start) = self
            .composition
            .decoding_keys()
            .iter()
            .position(|k| pinyin::nine_key::is_key(*k))
        else {
            return;
        };
        self.composition.pinyin_pins.push((
            start,
            self.composition.keys[start..start + usize::from(choice.key_span)].to_vec(),
            choice.text.len() + 1,
        ));
        self.composition.replace_keys(
            start,
            usize::from(choice.key_span),
            choice.text.bytes().chain(std::iter::once(b'\'')).collect(),
        );
        self.advance_revision();
        self.relattice();
    }

    /// Implicit confirmation in nine-key mode requires a candidate covering the entire input.
    pub fn can_confirm_candidate(&self, index: u32) -> bool {
        if self.config.scheme != InputScheme::NineKey {
            return true;
        }
        let (sentences, candidates) = self.candidate_list(index as usize, 1);
        candidates.first().is_some_and(|c| {
            usize::from(c.key_span) == self.composition.keys.len()
                && !matches!(c.kind, CandidateKind::English)
                && (!matches!(c.kind, CandidateKind::Raw)
                    || (0..self.composition.keys.len()).all(|at| self.composition.is_literal(at)))
                && sentences
                    .iter()
                    .find(|s| s.text == self.resolve(&c.text))
                    .is_none_or(|s| !s.bounds.iter().any(|bound| bound.raw) || s.literal_raw)
        })
    }

    pub fn frame(&self) -> Frame {
        self.frame_with_candidate_limit(self.config.max_candidates)
    }

    fn frame_with_candidate_limit(&self, limit: usize) -> Frame {
        let (sentences, candidates) = self.candidate_list(0, limit.saturating_add(1));
        // Sorting/filtering can move English or a word ahead of the original best sentence.
        let sentence = candidates
            .first()
            .filter(|c| !matches!(c.kind, CandidateKind::English | CandidateKind::Emoji))
            .and_then(|c| {
                sentences.iter().find(|s| {
                    s.text == self.resolve(&c.text) && s.key_span == usize::from(c.key_span)
                })
            });
        // Personal expressions need their own proven boundaries, including alternate readings.
        let personal_bounds = candidates
            .first()
            .and_then(|candidate| match candidate.kind {
                CandidateKind::PersonalExpression { token_id } => {
                    self.personal_expression_bounds(token_id)
                }
                _ => None,
            });
        let mut preedit = build_preedit(
            &self.composition,
            personal_bounds
                .as_deref()
                .unwrap_or_else(|| sentence.map_or(&[], |s| s.bounds.as_slice())),
        );
        if let Some(raw) = &self.utility_raw {
            preedit = vec![crate::PreeditSegment {
                text: raw.clone(),
                kind: crate::PreeditKind::Raw,
            }];
        }
        let has_more = candidates.len() > limit;
        Frame {
            preedit,
            pinyin_choices: self.pinyin_choices(),
            candidates: candidates.into_iter().take(limit).collect(),
            commit: None,
            confirmed_expression: None,
            usage: None,
            has_more,
            truncated: self.composition.truncated,
            persist_hint: self.persist_hint(),
        }
    }

    /// All pages use the same logical order; only requested personal identities are registered.
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate> {
        self.candidate_list(offset, limit).1
    }

    /// Read-only full-pinyin lookup for utility catalogs. This never touches composition,
    /// learner state, or the current frame.
    pub fn search_pinyin_words(&self, query: &str, limit: usize) -> Vec<String> {
        let limit = limit.min(8);
        if limit == 0 || query.is_empty() {
            return Vec::new();
        }
        let syllables = query
            .split([' ', '\''])
            .filter(|part| !part.is_empty())
            .map(pinyin::syllable_id)
            .collect::<Option<Vec<_>>>();
        let Some(syllables) = syllables else {
            return Vec::new();
        };
        let specs = syllables
            .into_iter()
            .map(pinyin::SyllableSpec::exact)
            .collect::<Vec<_>>();
        self.lexicon()
            .lookup(&specs, limit)
            .into_iter()
            .filter_map(|id| self.lexicon().text(id).map(str::to_owned))
            .take(limit)
            .collect()
    }

    /// 当前上下文词的有界静态 bigram 后继；无语言模型或无上下文词为空。
    ///
    /// 这是 L1 core 的纯查询边界：结果只来自基础语言模型的 successors，不经过
    /// `Scorer` 的个人插值，也不读取 learner 的 n-gram。宿主负责 debounce、过期和异步
    /// 调度；core 不创建 prediction worker 或运行时任务。
    pub fn predictions(&self, limit: usize) -> Vec<Candidate> {
        let previous = self
            .context_word()
            .or_else(|| self.last_commit.as_ref().map(|w| w.id));
        let (Some(lm), Some(word)) = (self.base.lm.as_ref(), previous) else {
            return Vec::new();
        };
        let lexicon = self.lexicon();
        lm.successors(Some(word), limit)
            .into_iter()
            .filter(|(word_id, _)| (*word_id as usize) < self.base.dict.len())
            .map(|(word_id, _)| Candidate {
                text: TextRef::Static { word_id },
                key_span: 0,
                kind: kind_of(&lexicon, word_id),
            })
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.lexicon().text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    /// base、可选领域词典与 learner 用户词典的统一视图。
    pub(crate) fn lexicon(&self) -> Lexicon<'_> {
        let user = self.learner.as_deref().and_then(|l| l.user_words());
        Lexicon::with_domain(&self.base.dict, self.base.domain.as_ref(), user)
    }

    /// 计分器：词图、前缀候选、补全与 explain 共用；只取 learner 的固定用户词。
    pub(crate) fn scorer(&self) -> Scorer<'_> {
        engine_scorer(&self.base, &self.learner, &self.config)
            .with_joined_words(self.context_word(), &self.joined_words)
    }

    /// 中选路径的逐弧分数拆解与落选整句；没有键时为空。
    pub fn explain(&self) -> crate::explain::Explain {
        crate::explain::explain(
            &self.lattice,
            &self.scorer(),
            &self.composition.keys,
            SENTENCE_ALTERNATIVES,
            EXPLAIN_LOSERS,
        )
    }

    fn candidate_evidence(
        &self,
        window: &mut personal_expressions::Window,
    ) -> (
        Vec<Sentence>,
        Vec<crate::candidates::evidence::CandidateEvidence>,
    ) {
        let frozen = self
            .auxiliary_candidates
            .clone()
            .unwrap_or_else(|| self.base_candidate_evidence());
        let candidates = self.personal_candidates(frozen.candidates, &frozen.pool, window);
        let candidates = self.apply_selection_evidence(candidates);
        (
            frozen.sentences,
            sort_and_place_resources(candidates, ResourcePolicy::Normal),
        )
    }

    fn base_candidate_evidence(&self) -> auxiliary::FrozenCandidates {
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        let mut sentences = sentences(&self.lattice, &lexicon, keys, SENTENCE_ALTERNATIVES);
        for sentence in &mut sentences {
            sentence.literal_raw = sentence.bounds.iter().enumerate().all(|(index, bound)| {
                let start = index.checked_sub(1).map_or(0, |at| sentence.bounds[at].end);
                !bound.raw || (start..bound.end).all(|at| self.composition.is_literal(at))
            });
        }
        // R2：前缀词与补全合池，按统一归并键一次排序
        let mut pool = rank_with_lattice(
            &scorer,
            &self.config,
            &self.composition.decoding_keys(),
            self.context(),
            &self.lattice,
        );
        let additions = completions(&self.lattice, &scorer, &self.config);
        // rank already sorts and deduplicates its evidence. Only a nonempty union needs merging.
        if !additions.is_empty() {
            pool.extend(additions);
            pool = merge(pool, &lexicon);
        }
        let candidates = assemble_with_resources_evidence(
            &sentences,
            &pool,
            &lexicon,
            self.base.english.as_ref(),
            self.base.emoji.as_ref(),
            keys,
            self.config.english_candidates_enabled,
            self.config.emoji_candidates_enabled,
            CandidatePolicy::Normal,
        );
        auxiliary::FrozenCandidates {
            sentences,
            pool,
            candidates,
        }
    }

    fn candidate_list(&self, offset: usize, limit: usize) -> (Vec<Sentence>, Vec<Candidate>) {
        if limit == 0 {
            return Default::default();
        }
        if self.is_wubi86() {
            return (
                Vec::new(),
                self.wubi86
                    .candidates
                    .iter()
                    .skip(offset)
                    .take(limit)
                    .map(|hit| hit.candidate.clone())
                    .collect(),
            );
        }
        if self.utility_raw.is_some() {
            return (
                Vec::new(),
                self.utility_candidates
                    .iter()
                    .skip(offset)
                    .take(limit)
                    .cloned()
                    .collect(),
            );
        }
        let mut window = personal_expressions::Window::new(offset, limit);
        let (mut sentences, evidence) = self.candidate_evidence(&mut window);
        let mut candidates: Vec<_> = evidence.into_iter().map(|entry| entry.candidate).collect();
        let at = candidates.len().min(1);
        candidates.splice(at..at, self.utility_candidates.clone());
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        if !candidates.iter().any(|candidate| {
            matches!(
                candidate.kind,
                CandidateKind::PersonalExpression { .. }
                    | CandidateKind::Sentence
                    | CandidateKind::Word
                    | CandidateKind::Char
                    | CandidateKind::Completion
            )
        }) && let Some(fallback) =
            self.shuangpin_fallback_candidates(&scorer, &lexicon, keys, &mut window)
        {
            sentences.clear();
            candidates = fallback;
        }
        // 辅助段投影：完整 L1 合并（含双拼回退）之后、宿主分页截断之前统一过滤。
        let code = self.auxiliary.code();
        if !code.is_empty()
            && let Some(index) = self.auxiliary_index.as_ref()
        {
            candidates.retain(|candidate| {
                crate::auxiliary::filter::is_aux_eligible(candidate.kind)
                    && index.any_code_starts_with(self.resolve(&candidate.text), code)
            });
        }
        (sentences, window.finish(self, candidates))
    }

    fn shuangpin_fallback_candidates(
        &self,
        scorer: &Scorer<'_>,
        lexicon: &Lexicon<'_>,
        keys: &[u8],
        window: &mut personal_expressions::Window,
    ) -> Option<Vec<Candidate>> {
        // The native behavior being matched is the single-key-pair fallback (`ap`, `in`, …).
        // Keeping the retry to one pair prevents ordinary multi-key English completions such as
        // `applic` from acquiring unrelated partial abbreviation candidates.
        if keys.len() != 2 {
            return None;
        }
        let fallback = shuangpin_fallback_rank(scorer, &self.config, keys, self.context());
        if fallback.is_empty() {
            return None;
        }
        let candidates = assemble_with_resources_evidence(
            &[],
            &fallback,
            lexicon,
            self.base.english.as_ref(),
            self.base.emoji.as_ref(),
            keys,
            self.config.english_candidates_enabled,
            self.config.emoji_candidates_enabled,
            CandidatePolicy::ShuangpinFallback,
        );
        let candidates = self.personal_candidates(candidates, &fallback, window);
        Some(
            sort_and_place_resources(candidates, ResourcePolicy::ShuangpinFallback)
                .into_iter()
                .map(|entry| entry.candidate)
                .collect(),
        )
    }

    fn context_word(&self) -> Option<WordId> {
        // Independent commits remain available to predictions and learning only.
        self.composition.last_word()
    }

    fn context(&self) -> Context {
        self.context_word().map_or(Context::Start, Context::Word)
    }

    fn relattice(&mut self) {
        if self.is_wubi86() {
            return;
        }
        self.auxiliary_candidates = None;
        let ctx = self.context();
        let scorer = engine_scorer(&self.base, &self.learner, &self.config)
            .with_joined_words(self.context_word(), &self.joined_words);
        self.lattice.rebuild(
            &scorer,
            &self.config,
            &self.composition.decoding_keys(),
            ctx,
        );
    }

    fn push_key(&mut self, key: u8) {
        if !self.can_accept_input_key(key) {
            return;
        }
        if self.auxiliary.is_active() {
            // 重复引导符消费保持状态；达到码长上限仍消费输入但不增长。
            if key == self.aux_config.trigger {
                return;
            }
            if self.auxiliary.push(key) {
                self.advance_revision();
            }
            return;
        }
        if key == self.aux_config.trigger
            && !(key == b';' && self.semicolon_completes_pair())
            && self.auxiliary_can_enter()
        {
            self.auxiliary_candidates = Some(self.base_candidate_evidence());
            self.auxiliary.enter();
            self.advance_revision();
            return;
        }
        if self
            .composition
            .push_validated_key(key, self.config.max_keys)
            == Push::Pushed
        {
            if self.composition.selection_threshold.is_none() {
                self.composition.selection_threshold = Some(self.selection_threshold);
            }
            self.advance_revision();
            let scorer = engine_scorer(&self.base, &self.learner, &self.config)
                .with_joined_words(self.context_word(), &self.joined_words);
            self.lattice
                .push_key(&scorer, &self.config, &self.composition.decoding_keys());
        }
    }

    /// 这个键当前能否进入合成——宿主键路由（尤其是分号要不要交给输入法）的唯一判据。只读：
    /// 不推 revision、不动词图、不改合成。
    ///
    /// 小写字母与分隔符（`'`）的规则不变，总是可接受。`;` 只在用到它的双拼方案（微软 / 搜狗 /
    /// 紫光）里、且正落在一个**未配对的首键**之后（最后一个分隔符之后的段长为奇数）、并且这对
    /// 键确实解得出音节时才可接受：起始位置、已成完整键对（`m;`）之后再按、`quanpin` 与不用
    /// `;` 的方案（小鹤 / 自然码 / 智能 ABC / 拼音加加）一律 false。
    pub fn can_accept_input_key(&self, key: u8) -> bool {
        if self.is_wubi86() {
            return (b'a'..=b'y').contains(&key) || key == b'z' && !self.keys().is_empty();
        }
        if self.config.scheme == InputScheme::NineKey {
            return pinyin::nine_key::is_key(key) || key == b'\'';
        }
        if self.auxiliary.is_active() {
            return key.is_ascii_lowercase() || key == self.aux_config.trigger;
        }
        if is_composition_key(key) {
            return true;
        }
        if key == b';' && self.semicolon_completes_pair() {
            return true;
        }
        key == self.aux_config.trigger && self.auxiliary_can_enter()
    }

    /// `;` 作第二键的位置与解码判据。方案表按协议名取（与 `config.scheme` 同源），因此本函数
    /// 不随方案数量增长，也不复制任何输入流程。
    fn semicolon_completes_pair(&self) -> bool {
        let keys = &self.composition.keys;
        let start = keys
            .iter()
            .rposition(|&key| key == SEPARATOR_KEY)
            .map_or(0, |at| at + 1);
        let segment = &keys[start..];
        // 段长为奇数 = 末尾恰好一个未配对的首键；0（起始）/ 偶数（已成完整键对）都不接受。
        if segment.len().is_multiple_of(2) {
            return false;
        }
        let Some(&first) = segment.last() else {
            return false;
        };
        let name = self.config.scheme.protocol_key();
        pinyin::shuangpin::table_for_name(name.as_ref())
            .is_some_and(|table| table.uses_semicolon() && table.decode_pair(first, b';').is_some())
    }

    fn backspace(&mut self) {
        if self.config.scheme == InputScheme::NineKey
            && !self
                .composition
                .keys
                .len()
                .checked_sub(1)
                .is_some_and(|at| self.composition.is_literal(at))
            && let Some((start, digits, len)) = self.composition.pinyin_pins.pop()
        {
            self.composition.replace_keys(start, len, digits);
            self.advance_revision();
            self.relattice();
            return;
        }
        let was_active = self.auxiliary.is_active();
        if was_active {
            if self.auxiliary.backspace(self.aux_config.keep_empty) {
                self.advance_revision();
                if was_active && !self.auxiliary.is_active() {
                    self.auxiliary_candidates = None;
                }
            }
            return;
        }
        if self.composition.pop_key() {
            self.advance_revision();
            self.lattice.pop_key();
        } else if self.composition.restore_segment() {
            self.advance_revision();
            self.relattice();
        }
        if self.composition.is_empty() {
            self.composition.selection_threshold = None;
        }
    }

    /// 越界回显；全覆盖候选上屏（补全按「覆盖全部剩余键」处理，spec §7.4）；部分候选追加成段并以
    /// 其为上下文重放。部分候选只会是前缀词（整句总是全覆盖），展开后恰为一段。
    fn select(&mut self, index: u32, intent: crate::SelectionIntent) -> Option<String> {
        let (sentences, candidates) = self.candidate_list(usize::try_from(index).ok()?, 1);
        let candidate = candidates.into_iter().next()?;
        self.composition.pinyin_pins.clear();
        let was_aux = self.auxiliary.is_active();
        let commit = self.select_candidate(candidate, &sentences, intent);
        if was_aux {
            self.clear_auxiliary();
        }
        commit
    }

    /// 取中选候选后的提交分支（全覆盖上屏 / 部分候选成段重放）；不另建排序路径。
    fn select_candidate(
        &mut self,
        candidate: Candidate,
        sentences: &[Sentence],
        intent: crate::SelectionIntent,
    ) -> Option<String> {
        if let CandidateKind::Utility { token } = candidate.kind {
            self.composition.clear();
            self.utility_candidates.clear();
            self.utility_raw = None;
            self.advance_revision();
            self.settle();
            self.selected_utility = Some(token);
            return None;
        }
        if let CandidateKind::PersonalExpression { token_id } = candidate.kind {
            return self.select_personal_expression(token_id, intent);
        }
        let text = self.resolve(&candidate.text).to_string();
        let (segments, last) = candidate_segments(&candidate, sentences, &self.lexicon());
        let span = usize::from(candidate.key_span);
        self.advance_revision();
        if span < self.composition.keys.len() {
            let last_word = last.map(|w| w.id);
            // 部分候选只会是前缀词（`Static`），展开恰为一段；兜底不可达，复用 commit.rs 的
            // `raw_segment`（`Raw` 段按定义非点选），免得同一个概念两种 `selected`。
            debug_assert_eq!(
                segments.len(),
                1,
                "partial candidate expands to one segment"
            );
            let segment = segments
                .into_iter()
                .next()
                .unwrap_or_else(|| raw_segment(&text));
            self.composition.commit_partial(
                segment,
                last_word,
                span,
                self.learning.then_some(intent),
            );
            self.relattice();
            return None;
        }
        let commit = self.composition.committed_text() + &text;
        let mut all = self.composition.committed_segments();
        all.extend(segments);
        self.finish_commit(all, last, intent);
        Some(commit)
    }

    /// 已上屏段文本 + 剩余原始字母；合成为空回显。不调 `on_commit`（spec §7.4）。
    fn enter(&mut self) -> Option<String> {
        if self.auxiliary.is_active() {
            self.clear_auxiliary();
        }
        if self.composition.is_empty() {
            return None;
        }
        self.advance_revision();
        let raw = String::from_utf8_lossy(&self.composition.keys).into_owned();
        let commit = self.composition.committed_text() + &raw;
        let mut segments = self.composition.committed_segments();
        if !raw.is_empty() {
            segments.push(raw_segment(&raw));
        }
        if self.draft_destination {
            self.composition.clear();
            self.relattice();
            return Some(commit);
        }
        self.pending_usage = Some(crate::engine::learning::usage_delta(
            &segments,
            statistics::EnglishCommitKind::Direct,
        ));
        let last = if self.composition.keys.is_empty() {
            self.composition.last_segment().and_then(segment_last_word)
        } else {
            None
        };
        self.complete_output(deferred::Output::Raw(last));
        Some(commit)
    }
}

/// 引擎的计分器（只取 learner 的固定用户词）。只借 base、learner、config 三个字段：`scorer()`
/// 与重建词图（同时可变借用 `lattice`）共用这一处构造。
fn engine_scorer<'a>(
    base: &'a Base,
    learner: &'a Option<Box<dyn Learner>>,
    config: &EngineConfig,
) -> Scorer<'a> {
    Scorer::for_search(base, learner.as_deref(), config)
}

fn segment_last_word(segment: &Segment) -> Option<LastWord> {
    Some(LastWord {
        id: segment.last_word?,
        text: segment.text.clone(),
        syllables: segment.syllables.clone(),
    })
}

fn kind_of(lexicon: &Lexicon<'_>, word_id: WordId) -> CandidateKind {
    if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}

/// 选词和分页都在最终过滤后校验目标位置，越界回显。
fn checked_index(index: impl TryInto<usize>, total: usize) -> Option<usize> {
    index.try_into().ok().filter(|&at| at < total)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::CommitError;
    use crate::emoji::{EMOJI_RESOURCE_HEADER, EmojiIndex};
    use crate::english::EnglishIndex;
    use crate::testkit::{FakeLearner, sample_dictionary};
    use format::ai_contract::digest;
    use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};

    fn english_index(rows: &[(&str, &str)]) -> EnglishIndex {
        let mut resource = String::from(crate::english::ENGLISH_RESOURCE_HEADER);
        for (key, display) in rows {
            resource.push_str(&format!(
                "\n{key}\t{display}\t9000\tmeasured\ttest\tenglish"
            ));
        }
        EnglishIndex::from_bytes(resource.as_bytes()).unwrap()
    }

    fn emoji_index(rows: &[(&str, &str)]) -> EmojiIndex {
        let mut resource = String::from(EMOJI_RESOURCE_HEADER);
        for (word, value) in rows {
            resource.push_str(&format!("\n{word}\t{value}"));
        }
        EmojiIndex::parse(&resource).unwrap()
    }
    #[test]
    fn usage_ai_host_failure_is_none_and_success_is_exactly_one() {
        let mut engine = engine_with_base();
        engine.set_commit_target(
            DocumentAnchor {
                document_id: digest(b"d"),
                document_revision: 1,
                target_prefix_utf8_digest: digest(b"p"),
                target_suffix_utf8_digest: digest(b"s"),
            },
            CursorAnchor {
                document_id: digest(b"d"),
                utf16_offset: 0,
                selection_empty: true,
                surrounding_utf8_digest: digest(b"x"),
            },
        );
        for &key in b"nihao" {
            engine.handle(KeyEvent::Char(key));
        }
        let prepared = engine
            .preview_default_commit(engine.composition_snapshot().unwrap())
            .unwrap();
        let start = prepared.cursor_anchor().utf16_offset;
        let end = start + prepared.selected_text().encode_utf16().count() as u64;
        let mut receipt = AtomicCommitReceipt {
            prepared_id: prepared.id(),
            source: prepared.source(),
            preflight_digest: prepared.preflight_digest(),
            committed_text_digest: digest(prepared.selected_text().as_bytes()),
            committed_utf16_range: Utf16Range { start, end },
            l1_segment_range: Utf16Range { start, end },
            association_segment_range: None,
            document_anchor: prepared.document_anchor().clone(),
            cursor_anchor: prepared.cursor_anchor().clone(),
            commit_sequence: 1,
            host_succeeded: false,
        };
        assert_eq!(
            engine.confirm_commit(prepared.clone(), receipt.clone()),
            Err(CommitError::HostFailure)
        );
        receipt.host_succeeded = true;
        let outcome = engine.confirm_commit(prepared, receipt).unwrap();
        assert_eq!(outcome.usage.usage.commits, 1);
        assert_eq!(engine.handle(KeyEvent::Escape).usage, None);
    }
    #[test]
    fn usage_empty_and_preview_frames_are_none() {
        let mut engine = engine();
        assert_eq!(engine.frame().usage, None);
        for &key in b"ni" {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(engine.frame().usage, None);
    }

    #[test]
    fn usage_selected_chinese_counts_segments_not_han_runs() {
        let mut engine = engine_with_base();
        for &key in b"woaibeijing" {
            engine.handle(KeyEvent::Char(key));
        }
        let frame = engine.frame();
        let index = frame
            .candidates
            .iter()
            .position(|c| usize::from(c.key_span) == b"woaibeijing".len())
            .expect("full candidate");
        let frame = engine.handle(KeyEvent::Select(index as u32));
        let usage = frame.usage.expect("selected candidate usage");
        assert_eq!(usage.usage.commits, 1);
        assert_eq!(usage.usage.chinese_words, 3);
        assert_eq!(usage.usage.hanzi, 4);
    }

    #[test]
    fn usage_english_candidate_is_candidate_and_raw_enter_is_direct() {
        let mut selected_engine = Engine::new(
            Base::from_dictionary(sample_dictionary())
                .with_english(english_index(&[("app", "App")])),
            EngineConfig::new(InputScheme::QuanPin),
        );
        for &key in b"app" {
            selected_engine.handle(KeyEvent::Char(key));
        }
        let index = selected_engine
            .frame()
            .candidates
            .iter()
            .position(|c| c.kind == CandidateKind::English)
            .unwrap();
        let selected = selected_engine.handle(KeyEvent::Select(index as u32));
        assert_eq!(
            selected.usage.as_ref().unwrap().english[0].kind,
            statistics::EnglishCommitKind::Candidate
        );
        let mut raw = engine();
        for &key in b"abc" {
            raw.handle(KeyEvent::Char(key));
        }
        let entered = raw.handle(KeyEvent::Enter);
        assert_eq!(
            entered.usage.as_ref().unwrap().english[0].kind,
            statistics::EnglishCommitKind::Direct
        );
    }

    #[test]
    fn usage_partial_selection_has_no_delta_and_no_duplicate_full_commit() {
        let mut engine = engine_with_base();
        for &key in b"nihaoni" {
            engine.handle(KeyEvent::Char(key));
        }
        let frame = engine.frame();
        let index = frame
            .candidates
            .iter()
            .position(|c| usize::from(c.key_span) < b"nihaoni".len())
            .expect("partial candidate");
        let partial = engine.handle(KeyEvent::Select(index as u32));
        assert_eq!(partial.commit, None);
        assert_eq!(partial.usage, None);
        let entered = engine.handle(KeyEvent::Enter);
        assert_eq!(entered.usage.as_ref().unwrap().usage.commits, 1);
    }
    #[test]
    fn exact_english_candidates_use_resource_display_spelling_and_lead_without_exact_chinese() {
        for scheme in [
            InputScheme::QuanPin,
            InputScheme::by_name("xiaohe").unwrap(),
        ] {
            let mut config = EngineConfig::new(scheme);
            config.max_candidates = 8;
            let mut engine = Engine::new(
                Base::from_dictionary(sample_dictionary()).with_english(english_index(&[
                    ("app", "App"),
                    ("application", "Application"),
                    ("intel", "Intel"),
                ])),
                config,
            );
            for &key in b"application" {
                engine.handle(KeyEvent::Char(key));
            }
            let frame = engine.frame();
            let index = frame
                .candidates
                .iter()
                .position(|candidate| candidate.kind == CandidateKind::English)
                .expect("exact English candidate");
            assert_eq!(index, 0);
            assert_eq!(
                frame.candidates[index].key_span,
                b"application".len() as u16
            );
            assert_eq!(engine.resolve(&frame.candidates[index].text), "Application");
        }
    }

    #[test]
    fn english_prefix_and_missing_resource_respect_toggles() {
        let mut prefix = Engine::new(
            Base::from_dictionary(sample_dictionary())
                .with_english(english_index(&[("application", "Application")])),
            EngineConfig::new(InputScheme::QuanPin),
        );
        for &key in b"app" {
            prefix.handle(KeyEvent::Char(key));
        }
        assert!(
            prefix
                .frame()
                .candidates
                .iter()
                .any(|candidate| candidate.kind == CandidateKind::English)
        );

        let mut disabled_config = EngineConfig::new(InputScheme::QuanPin);
        disabled_config.english_candidates_enabled = false;
        let mut disabled = Engine::new(
            Base::from_dictionary(sample_dictionary())
                .with_english(english_index(&[("application", "Application")])),
            disabled_config,
        );
        for &key in b"app" {
            disabled.handle(KeyEvent::Char(key));
        }
        assert!(
            disabled
                .frame()
                .candidates
                .iter()
                .all(|candidate| candidate.kind != CandidateKind::English)
        );

        let mut missing = Engine::new(
            Base::from_dictionary(sample_dictionary())
                .with_english_path(std::path::Path::new("/missing/english.tsv")),
            EngineConfig::new(InputScheme::QuanPin),
        );
        missing.handle(KeyEvent::Char(b'i'));
        missing.handle(KeyEvent::Char(b'u'));
        assert!(
            missing
                .frame()
                .candidates
                .iter()
                .all(|candidate| candidate.kind != CandidateKind::English)
        );
    }

    #[test]
    fn production_frame_keeps_chinese_emoji_when_english_is_disabled() {
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.english_candidates_enabled = false;
        let mut engine = Engine::new(
            Base::from_dictionary(crate::testkit::user_dictionary(&[("你", "ni")]))
                .with_english(english_index(&[("ok", "OK")]))
                .with_emoji(emoji_index(&[("你", "👤")])),
            config,
        );
        for &key in b"ni" {
            engine.handle(KeyEvent::Char(key));
        }
        let frame = engine.frame();
        assert!(
            frame
                .candidates
                .iter()
                .all(|candidate| candidate.kind != CandidateKind::English)
        );
        assert!(frame.candidates.iter().any(|candidate| {
            candidate.kind == CandidateKind::Emoji && engine.resolve(&candidate.text) == "👤"
        }));
    }

    #[test]
    fn production_frame_applies_max_candidates_with_emoji() {
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.max_candidates = 3;
        let mut engine = Engine::new(
            Base::from_dictionary(crate::testkit::user_dictionary(&[
                ("你", "ni"),
                ("尼", "ni"),
                ("泥", "ni"),
                ("拟", "ni"),
            ]))
            .with_emoji(emoji_index(&[
                ("你", "👤"),
                ("尼", "👤"),
                ("拟", "👤"),
                ("泥", "👤"),
            ])),
            config,
        );
        for &key in b"ni" {
            engine.handle(KeyEvent::Char(key));
        }
        let frame = engine.frame();
        assert_eq!(frame.candidates.len(), 3);
        assert!(
            frame
                .candidates
                .iter()
                .any(|candidate| candidate.kind == CandidateKind::Emoji)
        );
        assert!(frame.has_more);
    }

    #[test]
    fn production_frame_does_not_annotate_partial_sources() {
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.correction_enabled = false;
        let mut engine = Engine::new(
            Base::from_dictionary(crate::testkit::user_dictionary(&[("你", "ni")]))
                .with_emoji(emoji_index(&[("你", "👤")])),
            config,
        );
        for &key in b"nih" {
            engine.handle(KeyEvent::Char(key));
        }
        let frame = engine.frame();
        assert!(frame.candidates.iter().any(|candidate| {
            usize::from(candidate.key_span) < 3
                && matches!(candidate.kind, CandidateKind::Char | CandidateKind::Word)
        }));
        assert!(
            frame
                .candidates
                .iter()
                .all(|candidate| candidate.kind != CandidateKind::Emoji)
        );
    }
    fn engine() -> Engine {
        Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
        )
    }

    fn engine_with_base() -> Engine {
        Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::new(InputScheme::QuanPin),
        )
    }

    #[test]
    fn accepts_literal_digits_but_ignores_other_non_composition_keys() {
        let mut engine = engine();
        for key in *b"h1H " {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(engine.keys(), b"h1");
    }

    #[test]
    fn truncates_at_max_keys_and_recovers_on_backspace() {
        let mut engine = engine();
        let mut frame = Frame::default();
        for _ in 0..49 {
            frame = engine.handle(KeyEvent::Char(b'a'));
        }
        assert!(frame.truncated);
        assert_eq!(engine.keys().len(), 48);
        let frame = engine.handle(KeyEvent::Backspace);
        assert!(!frame.truncated);
        assert_eq!(engine.keys().len(), 47);
    }

    #[test]
    fn escape_and_reset_clear_everything() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        let frame = engine.handle(KeyEvent::Escape);
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        engine.handle(KeyEvent::Char(b'h'));
        engine.reset();
        assert!(engine.keys().is_empty());
    }

    #[test]
    fn resolves_owned_and_static_text() {
        let engine = engine();
        assert_eq!(engine.resolve(&TextRef::Owned("x".into())), "x");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0 }), "啊");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 9999 }), "");
        assert_eq!(
            engine.resolve(&TextRef::Static {
                word_id: 0x8000_0000
            }),
            ""
        );
    }

    /// 两项稀疏候选：只在 total-2 / total-1 处有原创候选，经与真实选择相同的上屏分支。
    fn virtual_select(index: u32, total: usize) -> Frame {
        let mut engine = engine();
        let mut lookups = 0usize;
        let commit = checked_index(index, total).and_then(|at| {
            lookups += 1;
            let text = if at + 2 == total {
                "原创甲"
            } else if at + 1 == total {
                "原创乙"
            } else {
                return None;
            };
            let candidate = Candidate {
                text: TextRef::Owned(text.into()),
                key_span: 0,
                kind: CandidateKind::Word,
            };
            engine.select_candidate(candidate, &[], crate::SelectionIntent::Passive)
        });
        assert!(lookups <= 1, "index lookup 恰一次");
        let mut frame = engine.frame();
        frame.commit = commit;
        frame
    }

    #[test]
    fn select_u32_boundary_reaches_commit_path() {
        let event = KeyEvent::Select(65_536u32);
        assert_eq!(event, KeyEvent::Select(65_536));
        assert_eq!(
            virtual_select(65_535, 65_537).commit.as_deref(),
            Some("原创甲")
        );
        assert_eq!(
            virtual_select(65_536, 65_537).commit.as_deref(),
            Some("原创乙")
        );
        assert!(virtual_select(u32::MAX, 65_537).commit.is_none());
        assert_eq!(checked_index(65_536, 65_537), Some(65_536usize));
        assert_eq!(checked_index(u32::MAX, 3), None);
        assert_eq!(checked_index(3, 3), None);
    }

    #[test]
    fn select_out_of_range_echoes_without_commit() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        let before = engine.frame();
        let frame = engine.handle(KeyEvent::Select(u32::MAX));
        assert!(frame.commit.is_none());
        assert_eq!(frame, before);
    }

    #[test]
    fn config_is_exposed() {
        assert_eq!(engine().config().max_keys, 48);
    }

    #[test]
    fn set_scheme_noop_same_scheme() {
        let mut e = engine_with_base();
        // 进入 composition，证明同行为切换是「真 no-op」：不丢按键、不改方案身份
        e.handle(KeyEvent::Char(b'w'));
        e.handle(KeyEvent::Char(b'o'));
        let before = e.config().scheme.clone();
        let f1 = e.frame();
        let f2 = e.set_scheme(InputScheme::QuanPin); // 同行为
        assert_eq!(f1.preedit, f2.preedit);
        assert_eq!(f1.candidates, f2.candidates);
        assert_eq!(e.config().scheme, before); // 身份不变
        assert_eq!(e.keys(), b"wo"); // 按键保留
    }

    #[test]
    fn set_scheme_clears_composition_keeps_context() {
        let learner = FakeLearner::default();
        let log = learner.log.clone();
        let mut e = engine_with_base().with_learner(Box::new(learner));
        // 上屏「我」置 last_commit，也推进一次 tick（on_commit）
        for &k in b"wo" {
            e.handle(KeyEvent::Char(k));
        }
        let commit = e.handle(KeyEvent::Space);
        assert_eq!(commit.commit.as_deref(), Some("我"));
        assert_eq!(log.commits().len(), 1);
        let last_before = e.last_commit().cloned();
        assert!(last_before.is_some());
        // 继续输入进入 composition
        e.handle(KeyEvent::Char(b'n'));
        assert_eq!(e.keys(), b"n");
        // 切换到不同方案（xiaohe）
        let frame = e.set_scheme(InputScheme::by_name("xiaohe").unwrap());
        // 未提交合成清空，派生空帧
        assert!(e.composition.is_empty());
        assert!(frame.preedit.is_empty());
        assert!(frame.candidates.is_empty());
        assert!(frame.commit.is_none());
        assert_eq!(frame.persist_hint, e.persist_hint());
        // last_commit 保留、tick 不变（无新增 on_commit）、方案已安装
        assert_eq!(e.last_commit().cloned(), last_before);
        assert_eq!(log.commits().len(), 1);
        assert_eq!(e.config().scheme, InputScheme::by_name("xiaohe").unwrap());
    }

    fn type_keys(engine: &mut Engine, keys: &[u8]) -> Frame {
        let mut frame = Frame::default();
        for &key in keys {
            frame = engine.handle(KeyEvent::Char(key));
        }
        frame
    }

    fn has_candidate(engine: &Engine, frame: &Frame, text: &str) -> bool {
        frame
            .candidates
            .iter()
            .any(|candidate| engine.resolve(&candidate.text) == text)
    }

    #[test]
    fn jianpin_disabled_suppresses_abbrev_edges_through_the_engine() {
        // `nh` 不是任何完整拼音串，只能靠全拼声母简拼（`Abbrev`）边命中「你好」。
        let mut on = engine_with_base();
        assert!(on.config().jianpin_enabled);
        let frame = type_keys(&mut on, b"nh");
        assert!(
            has_candidate(&on, &frame, "你好"),
            "默认开启简拼时应命中 你好：{:?}",
            frame
                .candidates
                .iter()
                .map(|c| on.resolve(&c.text))
                .collect::<Vec<_>>()
        );

        let mut off = engine_with_base();
        off.set_jianpin_enabled(false);
        assert!(!off.config().jianpin_enabled);
        let frame = type_keys(&mut off, b"nh");
        assert!(
            !has_candidate(&off, &frame, "你好"),
            "关闭简拼后不应再命中 你好",
        );
        // 剩下只有 Partial/Raw 路径：不应出现任何词库词（否则说明 Abbrev 边仍在生成）。
        assert!(
            frame
                .candidates
                .iter()
                .all(|candidate| candidate.kind == CandidateKind::Raw),
            "关闭简拼后 `nh` 只应回显原始按键：{:?}",
            frame
                .candidates
                .iter()
                .map(|c| (off.resolve(&c.text), c.key_span, c.kind))
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn jianpin_disabled_keeps_full_pinyin_and_partial_edges() {
        // 完整拼音路径不受开关影响
        let mut full = engine_with_base();
        full.set_jianpin_enabled(false);
        let frame = type_keys(&mut full, b"nihao");
        assert!(has_candidate(&full, &frame, "你好"));

        // 末尾半音节 `Partial`（`xia` → `xiang`）仍保留
        let mut partial = engine_with_base();
        partial.set_jianpin_enabled(false);
        let frame = type_keys(&mut partial, b"xia");
        assert!(has_candidate(&partial, &frame, "想"));
    }

    #[test]
    fn set_jianpin_enabled_is_noop_when_unchanged() {
        let mut e = engine_with_base();
        e.handle(KeyEvent::Char(b'w'));
        e.handle(KeyEvent::Char(b'o'));
        let before = e.frame();
        let frame = e.set_jianpin_enabled(true); // 默认即为 true
        assert_eq!(frame, before);
        assert_eq!(e.keys(), b"wo");
        assert!(e.config().jianpin_enabled);
    }

    #[test]
    fn set_jianpin_enabled_clears_composition_keeps_context() {
        let mut e = engine_with_base();
        for &k in b"wo" {
            e.handle(KeyEvent::Char(k));
        }
        assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some("我"));
        let last_before = e.last_commit().cloned();
        e.handle(KeyEvent::Char(b'n'));
        assert_eq!(e.keys(), b"n");
        let frame = e.set_jianpin_enabled(false);
        // 未提交合成清空，派生空帧；last_commit 保留
        assert!(e.composition.is_empty());
        assert!(frame.preedit.is_empty());
        assert!(frame.candidates.is_empty());
        assert!(frame.commit.is_none());
        assert_eq!(frame.persist_hint, e.persist_hint());
        assert_eq!(e.last_commit().cloned(), last_before);
        assert!(!e.config().jianpin_enabled);
        // 可逆：再打开是同一条“清 composition”路径
        e.handle(KeyEvent::Char(b'n'));
        e.set_jianpin_enabled(true);
        assert!(e.composition.is_empty());
        assert!(e.config().jianpin_enabled);
    }
}
