//! 磁盘记录。KeyIndex 11 字节、Slot 8 字节，均无填充；槽下标即词 id。
use format::Tag;
use format::le::{U16, U32};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub type WordId = u32;
pub const MAX_SYLLABLES: usize = 8;
pub const MAX_TEXT_BYTES: usize = 255;

/// `Slot.flags` bit0：读音由字表推得（如无注音的条目）。
pub const FLAG_INFERRED: u8 = 0b01;
/// `Slot.flags` bit1：推音时含多音字且未被短语表覆盖。
pub const FLAG_AMBIGUOUS: u8 = 0b10;
/// `Slot.flags` bit2：条目属于「类别词库」层（领域/类别词表），不是综合层。
///
/// `Slot.flags` 是 u8，原样落盘、不做掩码，所以这一位在 .lx 里原样保留。但**基础层产物
/// 不带层级位**：层级位是导入/合并时为「在大而全/类别层里保住基础层与类别层的词」而打的记，
/// 基础词库（seed.lx）自己就是基础层，行上不会出现 `FLAG_BASIC` / `FLAG_CATEGORY` 中的
/// 任何一位（只有推音/多音位），运行时不能指望靠这两位区分基础层。
pub const FLAG_CATEGORY: u8 = 0b100;
/// `Slot.flags` bit3：条目属于「基础词库」层。
///
/// 三层是嵌套的（基础 ⊂ 类别 ⊂ 大而全），但大而全层的词多半来自上游词表（当前
/// rime-wanxiang）行、flags 为 0，
/// 裁剪时无从区分。导入/合并工具给基础层的词打上这一位，`score::prune` 就能在压缩名额时
/// 先把它们留下来，保证「其它词库都是基础词库的扩充」在 .lx 产物上也成立。
///
/// 注意：这一位只出现在**类别层与大而全层的产物**（基础词表被当作扩充基准时的词表副本）
/// 里；基础层自己的 `seed.lx` 不带它。
pub const FLAG_BASIC: u8 = 0b1000;

pub const TAG_SYLL: Tag = *b"SYLL";
pub const TAG_KEYS: Tag = *b"KEYS";
pub const TAG_KIDX: Tag = *b"KIDX";
pub const TAG_SLOT: Tag = *b"SLOT";
pub const TAG_TEXT: Tag = *b"TEXT";

#[derive(
    FromBytes,
    IntoBytes,
    Immutable,
    KnownLayout,
    Unaligned,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
)]
#[repr(C)]
pub struct KeyIndex {
    pub key_off: U32,
    pub key_len: u8,
    pub first_slot: U32,
    pub slot_count: U16,
}

#[derive(
    FromBytes,
    IntoBytes,
    Immutable,
    KnownLayout,
    Unaligned,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
)]
#[repr(C)]
pub struct Slot {
    pub text_off: U32,
    pub text_len: u8,
    pub flags: u8,
    pub logp_q: U16,
}

const _: () = assert!(std::mem::size_of::<KeyIndex>() == 11);
const _: () = assert!(std::mem::size_of::<Slot>() == 8);
