//! 辅助码不可变文本索引：严格边界解析 + 显式词条码 + 缺码派生。
//!
//! - 解析器接受 TSV（`文本<TAB>小写码`）与受限的水杉 `单字=小写码` 两种行式；
//!   逐行按边界规则验证，无效行计入 `skipped`，合法与无效混合时导入预览报数。
//! - 索引按文本（`Box<str>`）精确比较，**不做** NFC/NFKC 规范化；码串只接受小写 `a–z`。
//! - 热路径只按候选文本点查（`BTreeMap`），不扫描整张码表；派生按需计算、不建全局词表。

use std::collections::{BTreeMap, BTreeSet};

use crate::constants::{
    AUX_CODE_MAX_LEN, AUX_TABLE_MAX_BYTES, AUX_TABLE_MAX_RECORDS, AUX_TEXT_MAX_SCALARS,
};

use super::{AuxiliaryError, AuxiliaryImportStats, AuxiliaryWordRule, is_hanzi};

/// 不可变文本码表。文本 → 该文本的显式码（去重、按规范序排序）。
pub struct AuxiliaryIndex {
    entries: BTreeMap<Box<str>, Box<[Box<str>]>>,
    rule: AuxiliaryWordRule,
    stats: AuxiliaryImportStats,
}

impl AuxiliaryIndex {
    /// 严格边界解析；零可用记录 / 超总量上限整体拒绝（返回 `Err`）。
    pub fn parse(input: &str, rule: AuxiliaryWordRule) -> Result<AuxiliaryIndex, AuxiliaryError> {
        if input.len() > AUX_TABLE_MAX_BYTES {
            return Err(AuxiliaryError::InputTooLarge);
        }
        let mut entries: BTreeMap<Box<str>, BTreeSet<Box<str>>> = BTreeMap::new();
        let mut read = 0u32;
        let mut usable = 0u32;
        for line in input.lines() {
            let line = line.strip_suffix('\r').unwrap_or(line);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            read += 1;
            if read > AUX_TABLE_MAX_RECORDS {
                return Err(AuxiliaryError::TooManyRecords);
            }
            let parsed = parse_record(line);
            let Some((text, code)) = parsed.map_err(|_| AuxiliaryError::RecordTooLarge)? else {
                continue;
            };
            let set = entries.entry(text.into()).or_default();
            if set.insert(code.into()) {
                usable += 1;
            }
        }
        if usable == 0 {
            return Err(AuxiliaryError::NoUsableRecords);
        }
        let entries = entries
            .into_iter()
            .map(|(text, set)| {
                let codes: Box<[Box<str>]> = set.into_iter().collect();
                (text, codes)
            })
            .collect();
        Ok(AuxiliaryIndex {
            entries,
            rule,
            stats: AuxiliaryImportStats {
                read,
                usable,
                skipped: read - usable,
            },
        })
    }

    /// 导入预览统计。
    pub fn stats(&self) -> AuxiliaryImportStats {
        self.stats
    }

    /// 显式词条码（去重排序后的借用）；无显式词条返回 `None`。
    fn explicit_codes(&self, text: &str) -> Option<&[Box<str>]> {
        self.entries.get(text).map(|codes| codes.as_ref())
    }

    /// 文本是否有任一码以 `prefix` 开头（显式优先，缺码按规则派生）。
    pub fn any_code_starts_with(&self, text: &str, prefix: &[u8]) -> bool {
        if let Some(codes) = self.explicit_codes(text) {
            return codes.iter().any(|code| code.as_bytes().starts_with(prefix));
        }
        self.derive_code(text)
            .is_some_and(|(code, len)| code[..len].starts_with(prefix))
    }

    /// 匹配 `prefix` 的第一个码（注释展示）；显式多码按规范序取首个匹配。
    pub fn matching_code(&self, text: &str, prefix: &[u8]) -> Option<String> {
        if let Some(codes) = self.explicit_codes(text) {
            return codes
                .iter()
                .find(|code| code.as_bytes().starts_with(prefix))
                .map(|code| code.to_string());
        }
        let (code, len) = self.derive_code(text)?;
        let code = &code[..len];
        if !code.starts_with(prefix) {
            return None;
        }
        std::str::from_utf8(code).ok().map(str::to_owned)
    }

    /// 首个规范码（非辅助态注释用）。
    pub fn first_code(&self, text: &str) -> Option<String> {
        self.matching_code(text, b"")
    }

    /// 按规则派生单码；任一字缺码或非汉字 → 整体不派生。
    fn derive_code(&self, text: &str) -> Option<([u8; 4], usize)> {
        if self.rule == AuxiliaryWordRule::None {
            return None;
        }
        // Keep the first three heads and the last one. Still validate every
        // scalar, including the ones not sampled by the rule.
        let mut code = [0; 4];
        let mut len = 0;
        for c in text.chars() {
            len = (len + 1).min(code.len());
            code[len - 1] = self.first_code_byte(c)?;
        }
        if len < 2 {
            return None;
        }
        match self.rule {
            AuxiliaryWordRule::None => None,
            AuxiliaryWordRule::FirstLast => {
                code[1] = code[len - 1];
                Some((code, 2))
            }
            AuxiliaryWordRule::Stroke => Some((code, len)),
        }
    }

    /// 单字的「首码 / 首笔」= 其显式首个码的首字母；非汉字或缺码返回 `None`。
    fn first_code_byte(&self, c: char) -> Option<u8> {
        if !is_hanzi(c) {
            return None;
        }
        let mut buf = [0u8; 4];
        let text = c.encode_utf8(&mut buf);
        // parse_record only admits lowercase ASCII codes.
        self.explicit_codes(text)?.first()?.bytes().next()
    }
}

/// 解析一条记录：`文本<TAB>码` 或 `单字=码`；格式错误返回 `Ok(None)`，越限返回 `Err(())`。
fn parse_record(line: &str) -> Result<Option<(&str, &str)>, ()> {
    let Some((text, code)) = line.split_once('\t').or_else(|| line.split_once('=')) else {
        return Ok(None);
    };
    let code = code.trim();
    if text.chars().count() > AUX_TEXT_MAX_SCALARS || code.len() > AUX_CODE_MAX_LEN {
        return Err(());
    }
    if text.is_empty() || code.is_empty() || !code.bytes().all(|b| b.is_ascii_lowercase()) {
        return Ok(None);
    }
    Ok(Some((text, code)))
}
