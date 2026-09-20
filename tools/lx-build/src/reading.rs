//! 读音归一：去声调、`ü → v`、小写，再查音节表。任何映射不到的字符让整个音节失败。
use lingxi_pinyin::syllable_id;

/// 一个带声调的字母 → 无声调小写字母；ASCII 字母原样；其余 None。
fn plain_letter(ch: char) -> Option<char> {
    Some(match ch {
        'a'..='z' => ch,
        'A'..='Z' => ch.to_ascii_lowercase(),
        'ā' | 'á' | 'ǎ' | 'à' | 'Ā' | 'Á' | 'Ǎ' | 'À' => 'a',
        'ē' | 'é' | 'ě' | 'è' | 'ê' | 'ế' | 'ề' | 'Ē' | 'É' | 'Ě' | 'È' | 'Ê' => 'e',
        'ī' | 'í' | 'ǐ' | 'ì' | 'Ī' | 'Í' | 'Ǐ' | 'Ì' => 'i',
        'ō' | 'ó' | 'ǒ' | 'ò' | 'Ō' | 'Ó' | 'Ǒ' | 'Ò' => 'o',
        'ū' | 'ú' | 'ǔ' | 'ù' | 'Ū' | 'Ú' | 'Ǔ' | 'Ù' => 'u',
        'ü' | 'ǖ' | 'ǘ' | 'ǚ' | 'ǜ' | 'Ü' | 'Ǖ' | 'Ǘ' | 'Ǚ' | 'Ǜ' => 'v',
        'ń' | 'ň' | 'ǹ' => 'n',
        'ḿ' => 'm',
        _ => return None,
    })
}

/// 整个音节归一；空串或含无法映射的字符（数字、组合附加符号、标点）返回 None。
// import-tsv 走 lingxi_dict::tsv::parse_tsv，暂不调用本函数；vocab::read_vocab 与
// 后续 import-rime 等命令会用到，`cfg(not(test))` 只放行非测试构建。
#[cfg_attr(not(test), allow(dead_code))]
pub fn normalize_syllable(raw: &str) -> Option<String> {
    if raw.is_empty() {
        return None;
    }
    raw.chars().map(plain_letter).collect()
}

/// 空白分隔的注音 → 音节 id；第一个不认识的音节作为错误值返回（已归一）。
#[cfg_attr(not(test), allow(dead_code))]
pub fn syllable_ids(pinyin: &str) -> std::result::Result<Vec<u16>, String> {
    pinyin
        .split_whitespace()
        .map(|raw| {
            let plain = normalize_syllable(raw).ok_or_else(|| raw.to_string())?;
            syllable_id(&plain).ok_or(plain)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_tones_and_maps_umlaut() {
        assert_eq!(normalize_syllable("zhōng").as_deref(), Some("zhong"));
        assert_eq!(normalize_syllable("lǜ").as_deref(), Some("lv"));
        assert_eq!(normalize_syllable("nüè").as_deref(), Some("nve"));
        assert_eq!(normalize_syllable("Ér").as_deref(), Some("er"));
        assert_eq!(normalize_syllable("hao").as_deref(), Some("hao"));
        assert_eq!(normalize_syllable("ê").as_deref(), Some("e"));
        assert_eq!(normalize_syllable("m̀"), None); // 组合附加符号
        assert_eq!(normalize_syllable("hao1"), None);
        assert_eq!(normalize_syllable(""), None);
    }

    #[test]
    fn syllable_ids_accept_toned_and_plain() {
        assert_eq!(syllable_ids("hǎo de").unwrap(), vec![119, 63]);
        assert_eq!(syllable_ids("hao  de ").unwrap(), vec![119, 63]);
        assert_eq!(syllable_ids("hao xx"), Err("xx".to_string()));
        assert_eq!(syllable_ids("ń"), Err("n".to_string()));
        assert!(syllable_ids("").unwrap().is_empty());
    }
}
