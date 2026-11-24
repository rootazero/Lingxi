//! 表驱动的双拼方案。加一个方案只是加一张表。
//!
//! 所有方案共用同一套解码 / 编码实现（本文件的 `decode_pair` / `decode_single` /
//! `encode`）：方案之间的差别**只**是数据（声母键、韵母键、零声母两键写法、额外键），
//! 不存在按方案分支的输入逻辑。新增方案 = 加一张 [`Scheme`] 表 + 在
//! `crate::scheme::BuiltinDoublePinyin` 登记身份。
use crate::spec::SyllableSpec;
use crate::syllable::{SYLLABLE_COUNT, SYLLABLES, is_initial, prefix_range, syllable, syllable_id};

// 大端补零保留规范音节的字典序，表位置仍是原来的音节 ID。
static PACKED_SYLLABLES: [u64; SYLLABLE_COUNT] = {
    let mut entries = [0; SYLLABLE_COUNT];
    let mut i = 0;
    while i < entries.len() {
        let bytes = SYLLABLES[i].as_bytes();
        let mut padded = [0; 8];
        let mut j = 0;
        while j < bytes.len() {
            padded[j] = bytes[j];
            j += 1;
        }
        entries[i] = u64::from_be_bytes(padded);
        assert!(i == 0 || entries[i - 1] < entries[i]);
        i += 1;
    }
    entries
};

#[derive(Debug)]
pub struct Scheme {
    pub name: &'static str,
    /// 特殊声母键（如小鹤 v → zh）。未列出的辅音键就是它自己。
    pub initial_keys: &'static [(u8, &'static str)],
    /// 韵母键：一键可对应多个韵母，按优先级排列，用音节表过滤出唯一合法的。
    pub final_keys: &'static [(u8, &'static [&'static str])],
    /// 零声母音节：两键直接对应音节。同一音节有多种写法时，排在前面的为主写法
    /// （`encode` 反查取第一条），其余是方案公开接受的兼容写法。
    pub zero_initial: &'static [([u8; 2], &'static str)],
    /// 方案额外使用的非字母键：微软 / 搜狗 / 紫光的 `;`（ing）。空 = 只用 `a`–`z`。
    /// 只用于键位合法性检查；解码本身仍是数据驱动，不按键位分支。
    pub extra_keys: &'static [u8],
}

impl Scheme {
    /// 该键是否属于本方案的键位空间。空白、数字、标点（`extra_keys` 里登记者除外）一律不合法。
    pub fn is_legal_key(&self, key: u8) -> bool {
        key.is_ascii_lowercase() || self.extra_keys.contains(&key)
    }

    /// 方案是否用到 `;`（宿主分号键接入的前置事实；本库不负责宿主键路由）。
    pub fn uses_semicolon(&self) -> bool {
        self.extra_keys.contains(&b';')
    }

    pub fn initial_for(&self, key: u8) -> Option<&'static str> {
        if !self.is_legal_key(key) {
            return None;
        }
        if let Some((_, initial)) = self.initial_keys.iter().find(|(k, _)| *k == key) {
            return Some(*initial);
        }
        let text = ascii_str(key)?;
        is_initial(text).then_some(text)
    }

    pub fn finals_for(&self, key: u8) -> &'static [&'static str] {
        self.final_keys
            .iter()
            .find(|(k, _)| *k == key)
            .map_or(&[], |(_, finals)| *finals)
    }

    /// 两键 → 音节 id。先查零声母表，再按声母 + 韵母候选顺序取第一个合法音节。
    /// 键位空间外的键（空白 / 数字 / 未登记的标点）不解码，不猜。
    pub fn decode_pair(&self, first: u8, second: u8) -> Option<u16> {
        if !self.is_legal_key(first) || !self.is_legal_key(second) {
            return None;
        }
        if let Some((_, text)) = self
            .zero_initial
            .iter()
            .find(|(pair, _)| *pair == [first, second])
        {
            return syllable_id(text);
        }
        let initial = self.initial_for(first)?;
        self.finals_for(second)
            .iter()
            .find_map(|final_| concat_syllable(initial, final_))
    }

    /// 末尾单键：声母（或零声母元音）对应的音节 id 区间。
    pub fn decode_single(&self, key: u8) -> Option<SyllableSpec> {
        if !self.is_legal_key(key) {
            return None;
        }
        let prefix = match key {
            b'a' | b'o' | b'e' => ascii_str(key)?,
            _ => self.initial_for(key)?,
        };
        prefix_range(prefix).map(|(lo, hi)| SyllableSpec::range(lo, hi))
    }

    /// 音节 id → 两键。零声母查 `zero_initial` 反表；否则声母键（`zh/ch/sh` 查
    /// `initial_keys`，单字母声母是它自己）加韵母键（`final_keys` 里含该韵母的键）。
    pub fn encode(&self, id: u16) -> Option<[u8; 2]> {
        let name = syllable(id)?;
        if let Some((keys, _)) = self.zero_initial.iter().find(|(_, text)| *text == name) {
            return Some(*keys);
        }
        let (initial, final_) = split_initial(name)?;
        let first = self
            .initial_keys
            .iter()
            .find(|(_, text)| *text == initial)
            .map(|(key, _)| *key)
            .or_else(|| (initial.len() == 1).then(|| initial.as_bytes()[0]))?;
        let second = self
            .final_keys
            .iter()
            .find(|(_, finals)| finals.contains(&final_))
            .map(|(key, _)| *key)?;
        Some([first, second])
    }
}

fn ascii_str(key: u8) -> Option<&'static str> {
    const LETTERS: &str = "abcdefghijklmnopqrstuvwxyz";
    let index = usize::from(key.checked_sub(b'a')?);
    LETTERS.get(index..index + 1)
}

/// 用栈上缓冲拼接声母与韵母再查表，不分配。
fn concat_syllable(initial: &str, final_: &str) -> Option<u16> {
    let mut buf = [0u8; 8];
    let total = initial.len() + final_.len();
    if total > buf.len() {
        return None;
    }
    buf[..initial.len()].copy_from_slice(initial.as_bytes());
    buf[initial.len()..total].copy_from_slice(final_.as_bytes());
    let id = PACKED_SYLLABLES
        .binary_search(&u64::from_be_bytes(buf))
        .ok()?;
    // 调用者提供的韵母可能以 NUL 结尾；不能把原始字节误当作补零。
    (SYLLABLES.get(id)?.len() == total).then_some(id as u16)
}

/// 把音节拆成声母与韵母：`zh/ch/sh` 两字母，其余单辅音；元音开头的音节不在这里处理。
fn split_initial(name: &str) -> Option<(&str, &str)> {
    for two in ["zh", "ch", "sh"] {
        if let Some(rest) = name.strip_prefix(two) {
            return Some((two, rest));
        }
    }
    let first = name.get(..1)?;
    if !is_initial(first) {
        return None;
    }
    Some((first, name.get(1..)?))
}

#[cfg(test)]
mod tests {
    use super::Scheme;
    use crate::shuangpin::xiaohe::XIAOHE;
    use crate::syllable::{SYLLABLE_COUNT, syllable_id};

    #[test]
    fn decode_pair_skips_non_exact_finals_before_a_valid_final() {
        let scheme = Scheme {
            name: "test",
            initial_keys: &[],
            final_keys: &[(b'x', &["a\0", "ü", "abcdefgh", "i", "a"])],
            zero_initial: &[],
            extra_keys: &[],
        };
        assert_eq!(scheme.decode_pair(b'm', b'x'), syllable_id("mi"));
    }

    #[test]
    fn encode_round_trips_every_syllable_except_lo() {
        let lo = syllable_id("lo").unwrap();
        for id in 0..SYLLABLE_COUNT as u16 {
            let keys = XIAOHE
                .encode(id)
                .unwrap_or_else(|| panic!("no keys for id {id}"));
            let decoded = XIAOHE.decode_pair(keys[0], keys[1]);
            if id == lo {
                assert_eq!(keys, *b"lo");
                assert_eq!(decoded, syllable_id("luo"));
            } else {
                assert_eq!(decoded, Some(id), "id {id} keys {keys:?}");
            }
        }
    }

    #[test]
    fn encode_examples() {
        let cases = [
            ("hao", *b"hc"),
            ("zhong", *b"vs"),
            ("chi", *b"ii"),
            ("lve", *b"lt"),
            ("lv", *b"lv"),
            ("ang", *b"ah"),
            ("a", *b"aa"),
            ("er", *b"er"),
            ("xiong", *b"xs"),
            ("kuai", *b"kk"),
        ];
        for (name, keys) in cases {
            assert_eq!(
                XIAOHE.encode(syllable_id(name).unwrap()),
                Some(keys),
                "{name}"
            );
        }
        assert_eq!(XIAOHE.encode(9999), None);
    }
}
