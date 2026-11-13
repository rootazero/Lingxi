//! 独立辅助码（Line A）：不可变文本码表 + 独立辅助段状态 + 候选投影。
//!
//! 三个子模块按职责拆分（避免巨型单文件）：
//! - [`index`]：严格边界解析 + 不可变文本索引 + 缺码派生（`AuxiliaryIndex`）。
//! - [`state`]：辅助段输入状态机（`AuxiliaryState`），独立于拼音 `Composition`。
//! - [`filter`]：非空码下的候选投影与注释（只作用于候选，不改拼音候选顺序）。
//!
//! 设计见 `docs/superpowers/specs/2026-11-13-aux-code-design.md`。本模块只描述现状，
//! 不改变 main 之外的任何实现约定；宿主（Line B）按 [`AuxiliarySnapshot`] 渲染独立段。

pub(crate) mod filter;
pub mod index;
pub(crate) mod state;

pub use index::AuxiliaryIndex;
pub(crate) use state::AuxiliaryState;

/// 缺码词的取码派生规则（活动表的固定规则标识；不是公式解释器）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum AuxiliaryWordRule {
    /// 只用显式词条码；缺码词不派生。
    #[default]
    None,
    /// 多字词取首字与末字各自「首码」（首个码的首字母）组合；单字沿用显式条目。
    FirstLast,
    /// 笔画规则：多字词按「二/三字取各字首笔、四字以上取前三字及末字首笔」派生；单字沿用显式条目。
    Stroke,
}

/// 辅助码开关与引导符；未配置时辅助码完全不接管任何按键。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AuxiliaryConfig {
    /// 总开关；关闭时引导符是普通标点，不进入辅助段。
    pub enabled: bool,
    /// 单个可打印 ASCII 标点（排除拼音分隔符 `'`）。
    pub trigger: u8,
    /// 非辅助态是否展示候选码注释（辅助态内始终展示匹配前缀）。
    pub show_annotations: bool,
    /// 退到空码后是否仍留在辅助段（`false` 时删空末码即退出）。
    pub keep_empty: bool,
}

impl Default for AuxiliaryConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            trigger: b';',
            show_annotations: false,
            keep_empty: true,
        }
    }
}

/// 辅助段只读快照：宿主渲染独立 `;code` 段与开关状态用，不参与上屏。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AuxiliarySnapshot {
    pub enabled: bool,
    /// 是否已挂载可用码表（`set_auxiliary_index(Some(..))`）。
    pub available: bool,
    /// 是否处于辅助段（码可为空）。
    pub active: bool,
    pub trigger: u8,
    /// 当前已输入的辅助码（非辅助态恒为空串）。
    pub code: String,
    pub show_annotations: bool,
    pub keep_empty: bool,
}

/// 导入预览统计：`read` 含重复行；`usable` 为保留的唯一 `(文本, 码)` 记录数；`skipped = read - usable`。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AuxiliaryImportStats {
    pub read: u32,
    pub usable: u32,
    pub skipped: u32,
}

/// 辅助码配置 / 导入的失败原因。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AuxiliaryError {
    /// 码表输入超过 16 MiB 上限。
    InputTooLarge,
    /// 非空非注释记录超过 250,000 条。
    TooManyRecords,
    /// 单条非空记录的文本或码超过安全上限，整份输入拒绝。
    RecordTooLarge,
    /// 没有一条可用记录（全无效 / 重复）。
    NoUsableRecords,
    /// 引导符不是单个可打印 ASCII 标点，或为拼音分隔符 `'`。
    InvalidTrigger,
}

/// 引导符校验：单个可打印 ASCII 标点，且不是拼音分隔符 `'`。
/// 与翻页 / 模式快捷键的冲突属于宿主配置职责（引擎不感知翻页键）。
pub(crate) fn is_valid_trigger(trigger: u8) -> bool {
    trigger.is_ascii_punctuation() && trigger != b'\''
}

/// 是否汉字标量：覆盖 CJK 统一表意文字主区 / 扩展 A–I / 兼容表意文字（含非 BMP）。
/// 派生要求整个文本由「已覆盖的汉字」组成；空白 / 标点 / Latin / emoji / 组合符 /
/// 变体选择符都不在此列，因此会阻断整词派生。
pub(crate) fn is_hanzi(c: char) -> bool {
    let u = c as u32;
    (0x3400..=0x4DBF).contains(&u) // 扩展 A
        || (0x4E00..=0x9FFF).contains(&u) // 主区（URO）
        || (0xF900..=0xFAFF).contains(&u) // 兼容表意文字
        || (0x20000..=0x2A6DF).contains(&u) // 扩展 B
        || (0x2A700..=0x2B73F).contains(&u) // 扩展 C
        || (0x2B740..=0x2B81F).contains(&u) // 扩展 D
        || (0x2B820..=0x2CEAF).contains(&u) // 扩展 E
        || (0x2CEB0..=0x2EBEF).contains(&u) // 扩展 F
        || (0x2EBF0..=0x2EE5F).contains(&u) // 扩展 I
        || (0x30000..=0x3134F).contains(&u) // 扩展 G
        || (0x31350..=0x323AF).contains(&u) // 扩展 H
        || (0x2F800..=0x2FA1F).contains(&u) // 兼容表意文字补充
}
