//! 表驱动的双拼方案。加一个方案只是加一张表。
use crate::spec::SyllableSpec;
use crate::syllable::{is_initial, prefix_range, syllable_id};

#[derive(Debug)]
pub struct Scheme {
    pub name: &'static str,
    /// 特殊声母键（如小鹤 v → zh）。未列出的辅音键就是它自己。
    pub initial_keys: &'static [(u8, &'static str)],
    /// 韵母键：一键可对应多个韵母，按优先级排列，用音节表过滤出唯一合法的。
    pub final_keys: &'static [(u8, &'static [&'static str])],
    /// 零声母音节：两键直接对应音节。
    pub zero_initial: &'static [([u8; 2], &'static str)],
}

impl Scheme {
    pub fn initial_for(&self, key: u8) -> Option<&'static str> {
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
    pub fn decode_pair(&self, first: u8, second: u8) -> Option<u16> {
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
        let prefix = match key {
            b'a' | b'o' | b'e' => ascii_str(key)?,
            _ => self.initial_for(key)?,
        };
        prefix_range(prefix).map(|(lo, hi)| SyllableSpec::range(lo, hi))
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
    std::str::from_utf8(&buf[..total])
        .ok()
        .and_then(syllable_id)
}
