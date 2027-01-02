//! 引擎门面：按键 → Frame。平台无关；整句转换、上屏与联想在此 crate，学习数据的内存表与落盘在 learning（经 `Learner` 接缝）。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod auxiliary;
pub mod base;
pub mod candidates;
pub mod commit;
pub mod commit_format;
pub mod commit_preview;
pub mod composition;
pub mod config;
pub mod constants;
pub mod correction;
pub mod dag;
pub mod emoji;
pub mod emoji_search;
pub mod engine;
pub mod english;
pub mod error;
pub mod explain;
mod expression_memory;
pub mod l2_token;
pub mod lattice;
pub mod learner;
pub mod lexicon;
pub mod preedit;
pub mod scorer;
pub mod selection;
pub mod types;
pub mod utilities;

#[cfg(any(test, feature = "testkit"))]
pub mod testkit;

pub use auxiliary::{
    AuxiliaryConfig, AuxiliaryError, AuxiliaryImportStats, AuxiliaryIndex, AuxiliarySnapshot,
    AuxiliaryWordRule,
};
pub use base::Base;
pub use commit::{LastWord, joined_word};
pub use commit_preview::{
    AssociationAcceptProof, CommitError, CommitOutcome, CommitPreviewError, CompositionSnapshot,
    PreparedCommit,
};
pub use config::EngineConfig;
pub use emoji::{
    EMOJI_RESOURCE_HEADER, EmojiIndex, EmojiResourceError, MAX_EMOJI_BYTES, MAX_EMOJI_ENTRIES,
    MAX_EMOJI_FILE_BYTES, MAX_EMOJI_WORD_BYTES,
};
pub use emoji_search::{
    EMOJI_SEARCH_RESOURCE_HEADER, EmojiSearchIndex, EmojiSearchItem, EmojiSearchPage,
};
pub use engine::{Engine, EngineScheme};
pub use english::{
    ENGLISH_RESOURCE_HEADER, ENGLISH_RESOURCE_VERSION, EnglishEntry, EnglishFrequency,
    EnglishIndex, EnglishResourceError, MAX_ENGLISH_ENTRIES, MAX_ENGLISH_FILE_BYTES,
    MAX_ENGLISH_WORD_BYTES, RANK_FALLBACK_FREQUENCY, RANK_FALLBACK_SOURCE, zipf_milli_to_logp,
};
pub use error::Error;
pub use explain::{ArcTrace, Explain};
pub use format::commit_contract::AtomicCommitReceipt;
pub use l2_token::L2TokenError;
pub use learner::{
    Commit, CommittedSegment, ConfirmedExpression, JoinedWord, LearnError, Learner,
    LearningStatistics, MaintainOutcome, NoLearner, PersonalExpression, PersonalExpressionIndex,
    SENTENCE_START, SegmentSource,
};
pub use lexicon::{Lexicon, UserLexicon};
// 学习层（learning）只依赖引擎：词典与音节表的类型、函数从这里再导出。
pub use dict::{Dictionary, Entry, MAX_SYLLABLES, MAX_TEXT_BYTES, WordId};
pub use pinyin::{FUZZY_RULES, FuzzyRule, InputScheme, SyllableSpec, syllable, syllable_id};
pub use selection::{
    ActiveSelection, InvalidSelectionThreshold, SelectionContext, SelectionIntent,
    SelectionPreference, SelectionTarget, SelectionThreshold,
};
pub use types::{
    Candidate, CandidateKind, Frame, KeyEvent, PinyinChoice, PreeditKind, PreeditSegment, TextRef,
};
