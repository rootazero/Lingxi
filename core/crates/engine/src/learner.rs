//! 学习接缝（spec §8.1，2026-09-24 修订（分期 4））：`Learner` trait 与上屏记录。
//! 定义在引擎里，由 `learning` 的 `FileLearner` 实现（它依赖引擎）。引擎自身永不做文件
//! I/O：落盘经 `Learner::persist` 委托。`NoLearner` 是什么都不学的空实现。
use crate::lexicon::UserLexicon;
use dict::WordId;

/// 个人 n-gram 的句首前文（spec §8.2，2026-09-24 修订（分期 4，句首上下文））：与静态语言模型的
/// `SSUC`、`lx-build` 语料统计的 `<s>` 同名同义。引擎以 `Context::Start` 打分时向 learner 查
/// `personal_log_prob(&[SENTENCE_START], 词)`；`Learner` 实现须把 `Commit.context == None` 当作这个前文
/// 起链。它只作前文、不作词。
pub use format::SENTENCE_START;

/// 学习层。引擎单线程调用；是否要求 `Send` 交 ffi spec 裁决（spec §13）。
pub trait Learner {
    /// Inject UTC days since Unix epoch (zero is valid); never read a system clock.
    /// Implementations keep the latest day and leave the logical commit tick unchanged.
    fn set_day(&mut self, _day: u32) {}

    /// Bounded canonical-key lookup; no preference is inferred from legacy heat/uses.
    fn selection_preferences(&self, _readings: &[Vec<u16>]) -> Vec<crate::SelectionPreference> {
        Vec::new()
    }
    /// Applied immediately after on_commit, using that commit's tick without advancing it.
    fn on_active_selections(&mut self, _selections: &[crate::ActiveSelection]) {}
    /// One source for exact windows, short aliases and membership checks.
    fn personal_expression_index(&self) -> Option<&dyn PersonalExpressionIndex> {
        None
    }

    /// 仅清空新增个人表达及派生索引；旧用户词所有权不变。
    fn clear_personal_expressions(&mut self) -> Result<bool, LearnError> {
        Ok(false)
    }
    /// 用户词典视图；没有可见用户词时 `None`。引擎经 `Lexicon` 与 base 一起查。
    fn user_words(&self) -> Option<&dyn UserLexicon>;
    /// 用户词 id 映射或可见性失效时推进；引擎据此重解析末词。
    fn user_words_epoch(&self) -> u32;
    /// 个人权重 `min(ln(1 + heat_now), WEIGHT_CAP)`；没见过的文本为 0。
    fn weight(&self, text: &str) -> f32;

    /// Personal weight for an exact Wubi 86 code and text, independent of phonetic history.
    fn wubi86_weight(&self, _code: &str, _text: &str) -> u32 {
        0
    }

    /// Record an explicit Wubi 86 selection in memory, never on the input path's disk.
    fn record_wubi86(&mut self, _code: &str, _text: &str) -> Result<(), LearnError> {
        Ok(())
    }
    /// 个人 n-gram 的 (对数概率, 插值系数 μ)；前词从未见过为 `None`。v1 引擎只传一个前词；
    /// 句首时 `context == [SENTENCE_START]`。
    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)>;
    /// 一次正向上屏；只在学习开启时由引擎调用，逻辑 tick 在实现里加一。
    fn on_commit(&mut self, commit: &Commit);
    /// The engine can verify alternate dictionary sources when a personal row is evicted.
    fn on_expression_commit(
        &mut self,
        commit: &Commit,
        _has_base: &dyn Fn(&PersonalExpression) -> bool,
    ) {
        self.on_commit(commit);
    }
    /// A base candidate still carries its reading proof and statistics, but must not
    /// create an expression alias. Learners with expression storage override this.
    fn on_ordinary_commit(&mut self, commit: &Commit) {
        self.on_commit(commit);
    }
    /// 自上次 `persist` 起累计上屏数达到阈值。
    fn persist_hint(&self) -> bool;
    /// 学习统计的只读快照（settings UI Task 6）。默认实现返回 `None`：不认识统计的
    /// learner 不得凭空造数，调用方按「无统计」处理。
    fn statistics(&self) -> Option<LearningStatistics> {
        None
    }
    /// 唯一落盘入口的委托；只标记待可见性变更，不合并用户词快照。
    fn persist(&mut self) -> Result<(), LearnError> {
        Ok(())
    }
    /// 合成为空时由引擎调用，只应用 `persist` 推迟的轻量可见性变更，不得构建快照。
    fn rebuild_if_pending(&mut self) {}
    /// 清除学习统计（个人热度与个人 n-gram），返回是否真的清掉了统计；必须保留用户词条、墓碑与
    /// 逻辑 tick，不回拨 tick，不清 `words.tsv`、base、model、config。
    ///
    /// 默认实现返回 `Unsupported`：没真正实现这个能力的 learner 不得默不作声地“清成功”。
    /// 失败时实现可能已经落盘「清理中」标记并清掉了内存统计，调用方须按「统计已不可信」处理
    /// （引擎会照旧同步 epoch）。
    fn clear_statistics(&mut self) -> Result<bool, LearnError> {
        Err(LearnError::Io(std::io::Error::from(
            std::io::ErrorKind::Unsupported,
        )))
    }
    /// 显式合并用户词快照，返回是否完成合并；调用者必须保证合成为空。
    /// 不读时钟、不做 I/O；构建失败保留视图和 epoch，允许重试。
    fn maintain(&mut self) -> Result<bool, LearnError> {
        Ok(false)
    }
}

/// 学习统计快照（settings UI Task 6，2026-10-21）：只读、无副作用。
///
/// 引擎负责填 `enabled`（自己的学习开关），其余字段来自 `Learner::statistics`；没有
/// learner 时全部为 0。计数一律用 `u32`，实现侧按饱和转换，绝不回绕。这是给设置页
/// 展示的度量，**不是**落盘格式的一部分。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LearningStatistics {
    /// 引擎学习开关（宿主可在密码框等场景临时关闭）。
    pub enabled: bool,
    /// 用户词条数（含不可见 / 墓碑之外的内存条目）。
    pub user_words: u32,
    /// 个人热度表条目数。
    pub counts: u32,
    /// 个人 n-gram 表条目数。
    pub ngrams: u32,
    /// 逻辑 tick（每次正向上屏加一）。
    pub tick: u32,
    /// 加载与落盘时被丢弃的条目数（累计，见 `FileLearner::load_report`）。
    pub dropped_entries: u32,
    /// 加载时跳过的坏行数。
    pub skipped_lines: u32,
    /// 磁盘上仍有「清理学习统计」标记（统计按空表读，等待下一次落盘收尾）。
    pub statistics_clear_pending: bool,
    /// 加载受阻的文件数（> 0 时本实例整个生命周期禁写）。
    pub blocked_files: u32,
    /// 已被隔离的坏文件数。
    pub corrupt_files: u32,
}

/// 宿主显式维护用户词快照的结果。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MaintainOutcome {
    /// 合成仍非空，等下次空闲重试。
    Deferred,
    /// 没有待合并的变化，或没有学习层。
    Unchanged,
    /// 已合并快照。
    Merged,
}

/// 一次全覆盖上屏的记录（spec §7.4、§8.1）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Commit {
    /// 已上屏段依次加本次候选段（整句展开成逐词段）。
    pub segments: Vec<CommittedSegment>,
    /// 上次上屏末词的文本：个人 n-gram 的前文；`None` 表示句首，学习层记成前文 `SENTENCE_START`
    /// （引擎不代填，这里的文本永远是真实上屏文本）。
    pub context: Option<String>,
    /// 拼接词：建词规则合规时引擎总是填充，不合规为 `None`。
    pub joined: Option<JoinedWord>,
    /// 最终选中整条表达的事实；不改变逐词段的 selected 含义。
    pub confirmed: Option<ConfirmedExpression>,
}

/// 持久的完整表达事实；读音与文本共同标识一条记录。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PersonalExpression {
    pub text: String,
    pub syllables: Vec<u16>,
    pub uses: u32,
    pub last_tick: u32,
}

/// 用户最终选中的完整中文表达，保留每段来源及其规范读音。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConfirmedExpression {
    pub text: String,
    pub syllables: Vec<u16>,
    pub sources: Vec<SegmentSource>,
}

/// 各段文本与规范音节依次拼接；`exists` 由 `Lexicon::find` 判定（base 或用户词典已有同音同字词）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct JoinedWord {
    pub text: String,
    pub syllables: Vec<u16>,
    pub exists: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CommittedSegment {
    pub text: String,
    /// 规范音节（`Lexicon::key_of`），不取输入路径；`Raw` 段为空。
    pub syllables: Vec<u16>,
    pub source: SegmentSource,
    /// 显式点选（词、字、补全，含 `Space` 选中第 0 位）为真；整句顺带的词段为假。
    pub selected: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SegmentSource {
    Static(WordId),
    User(WordId),
    Sentence,
    Completion,
    L2Candidate,
    /// Exact English candidate selected from the optional EnglishIndex.
    English,
    Association,
    Raw,
}

/// 学习层落盘或维护失败；引擎把它包成 `Error::Learning`（spec §10）。
#[derive(Debug, thiserror::Error)]
pub enum LearnError {
    /// 用户词快照构建失败，保留具体错误以供宿主诊断与重试。
    #[error("learning dictionary build: {0}")]
    Build(#[from] dict::Error),
    /// 加载未完成或隔离失败；本实例不能覆盖磁盘数据，宿主须重新加载。
    #[error("learning load incomplete; persist blocked for {files:?}; reload required")]
    LoadBlocked { files: Vec<String> },
    #[error("learning io: {0}")]
    Io(#[from] std::io::Error),
    #[error("persist `{file}`: {source}")]
    Persist {
        file: String,
        source: std::io::Error,
    },
}

/// 什么都不学的学习层：挂上它时候选、preedit、上屏文本与联想都与不挂相同，只有一处不同——
/// 引擎对挂了 learner 的上屏一律置脏（它不知道 `on_commit` 学没学到东西），所以 `reset()` 之后
/// `Engine::persist_hint()` 与 `Frame.persist_hint` 为真，直到调一次 `persist()`（对它恒为 `Ok`）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NoLearner;

impl Learner for NoLearner {
    fn user_words(&self) -> Option<&dyn UserLexicon> {
        None
    }

    fn user_words_epoch(&self) -> u32 {
        0
    }

    fn weight(&self, _text: &str) -> f32 {
        0.0
    }

    fn personal_log_prob(&self, _context: &[&str], _word: &str) -> Option<(f32, f32)> {
        None
    }

    fn on_commit(&mut self, _commit: &Commit) {}

    fn persist_hint(&self) -> bool {
        false
    }

    /// 什么都不学，没有统计可清。
    fn clear_statistics(&mut self) -> Result<bool, LearnError> {
        Ok(false)
    }
}

/// Entries within each reading are dense and sorted by the same global admission sequence.
/// Position and size queries do not materialize expression rows.
pub trait PersonalExpressionIndex {
    fn count(&self, reading: &[u16]) -> usize;
    fn position(&self, reading: &[u16], text: &str) -> Option<usize>;
    fn entry(&self, reading: &[u16], position: usize) -> Option<(u64, &PersonalExpression)>;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::Error;

    fn commit() -> Commit {
        Commit {
            segments: vec![CommittedSegment {
                text: "我".into(),
                syllables: vec![1],
                source: SegmentSource::Static(7),
                selected: true,
            }],
            context: None,
            joined: None,
            confirmed: None,
        }
    }

    #[test]
    fn no_learner_is_inert() {
        assert_eq!(SENTENCE_START, "<s>");
        assert_eq!(crate::SENTENCE_START, format::SENTENCE_START);
        let mut learner = NoLearner;
        assert!(learner.user_words().is_none());
        assert_eq!(learner.user_words_epoch(), 0);
        assert_eq!(learner.weight("我"), 0.0);
        assert_eq!(learner.personal_log_prob(&["我"], "爱"), None);
        learner.on_commit(&commit());
        assert!(!learner.persist_hint());
        assert!(learner.persist().is_ok());
        learner.rebuild_if_pending();
        assert!(!learner.maintain().unwrap());
        assert!(!learner.clear_statistics().unwrap());
    }

    #[test]
    fn learner_is_object_safe_and_boxable() {
        let mut boxed: Box<dyn Learner> = Box::new(NoLearner);
        boxed.on_commit(&commit());
        assert!(boxed.user_words().is_none());
    }

    #[test]
    fn persist_errors_name_the_file_and_wrap_into_engine_errors() {
        let err = LearnError::Persist {
            file: "counts.tsv".into(),
            source: std::io::Error::other("disk full"),
        };
        let message = err.to_string();
        assert!(
            message.contains("counts.tsv") && message.contains("disk full"),
            "{message}"
        );
        let engine: Error = err.into();
        assert!(matches!(
            engine,
            Error::Learning(LearnError::Persist { .. })
        ));
        let io: LearnError = std::io::Error::other("x").into();
        assert!(matches!(io, LearnError::Io(_)));
        let build: LearnError = dict::Error::Empty.into();
        assert!(std::error::Error::source(&build).is_some());
        let engine: Error = build.into();
        assert!(matches!(
            engine,
            Error::Learning(LearnError::Build(dict::Error::Empty))
        ));
    }

    #[test]
    fn records_compare_by_value() {
        let joined = JoinedWord {
            text: "豪的".into(),
            syllables: vec![1, 2],
            exists: false,
        };
        let with_joined = Commit {
            joined: Some(joined.clone()),
            ..commit()
        };
        assert_eq!(with_joined.clone(), with_joined);
        assert_ne!(with_joined, commit());
        assert_ne!(SegmentSource::Static(1), SegmentSource::User(1));
    }
}
