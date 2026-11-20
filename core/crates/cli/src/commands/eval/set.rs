//! 评测集：三列或四列 TSV（句子、全拼键、小鹤键[、扰动位置]），`#` 与空行跳过；列数、键字符不对
//! 报行号。第 4 列是 `lx-build keys --perturb` 写的扰动位置（spec §11.2），不参与评分。
use pinyin::{BuiltinDoublePinyin, InputScheme};

#[derive(Debug)]
pub struct Case {
    pub line: usize,
    pub data_row: usize,
    pub sentence: String,
    pub keys: String,
    pub canonical: Option<super::readings::CanonicalReading>,
    pub auxiliary_code: Option<String>,
    pub skip_reason: Option<&'static str>,
}

pub fn parse_set(src: &str, scheme: &str) -> Result<Vec<Case>, String> {
    let column = match scheme {
        "quanpin" => 1,
        "xiaohe" => 2,
        other => return Err(format!("unknown scheme `{other}`; use quanpin or xiaohe")),
    };
    parse(src, |cols, number| {
        if !(3..=4).contains(&cols.len()) {
            return Err(format!(
                "line {number}: expected 3 or 4 tab-separated columns, got {}",
                cols.len()
            ));
        }
        let keys = cols[column];
        if keys.is_empty() || !keys.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
            return Err(format!(
                "line {number}: keys `{keys}` must be non-empty and only [a-z']"
            ));
        }
        Ok((keys, None))
    })
}

pub(super) fn parse_raw_set(src: &str, scheme: &InputScheme) -> Result<Vec<Case>, String> {
    let table = scheme
        .canonical_name()
        .and_then(BuiltinDoublePinyin::from_name)
        .map(BuiltinDoublePinyin::table);
    parse(src, |cols, number| {
        let (keys, code) = match cols {
            [_, keys] => (*keys, None),
            [_, keys, code] => (*keys, Some(*code).filter(|code| !code.is_empty())),
            _ => {
                return Err(format!(
                    "line {number}: expected 2 or 3 tab-separated columns"
                ));
            }
        };
        if keys.is_empty()
            || !keys.bytes().all(|key| match table {
                Some(table) => table.is_legal_key(key),
                None => key.is_ascii_lowercase() || key == b'\'',
            })
        {
            return Err(format!(
                "line {number}: invalid keys `{keys}` for the selected layout"
            ));
        }
        if code.is_some_and(|code| {
            code.len() > engine::constants::AUX_CODE_MAX_LEN
                || !code.bytes().all(|key| key.is_ascii_lowercase())
        }) {
            return Err(format!(
                "line {number}: auxiliary code must contain 1–{} ASCII lowercase letters",
                engine::constants::AUX_CODE_MAX_LEN
            ));
        }
        Ok((keys, code))
    })
}

fn parse(
    src: &str,
    columns: impl for<'a> Fn(&[&'a str], usize) -> Result<(&'a str, Option<&'a str>), String>,
) -> Result<Vec<Case>, String> {
    let mut cases = Vec::new();
    for (index, line) in src.lines().enumerate() {
        let number = index + 1;
        if line.trim().is_empty() || line.trim_start().starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        let (keys, auxiliary_code) = columns(&cols, number)?;
        if cols[0].is_empty() {
            return Err(format!("line {number}: empty sentence"));
        }
        cases.push(Case {
            line: number,
            data_row: cases.len() + 1,
            sentence: cols[0].to_string(),
            keys: keys.to_string(),
            canonical: None,
            auxiliary_code: auxiliary_code.map(str::to_owned),
            skip_reason: None,
        });
    }
    Ok(cases)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_column_by_scheme_and_skips_comments() {
        let src = "# c\n\n好的\thaode\thcde\n";
        let q = parse_set(src, "quanpin").unwrap();
        assert_eq!((q[0].line, q[0].keys.as_str()), (3, "haode"));
        assert_eq!(parse_set(src, "xiaohe").unwrap()[0].keys, "hcde");
        assert!(parse_set(src, "nope").is_err());
    }

    #[test]
    fn fourth_column_is_accepted_and_ignored() {
        let src = "好的\thapde\thcde\t2\n你好\tnihao\tnihc\t\n";
        let q = parse_set(src, "quanpin").unwrap();
        assert_eq!(q.len(), 2);
        assert_eq!(
            (q[0].sentence.as_str(), q[0].keys.as_str()),
            ("好的", "hapde")
        );
        assert_eq!(parse_set(src, "xiaohe").unwrap()[1].keys, "nihc");
        assert!(
            parse_set("好\thao\thc\t1\textra\n", "quanpin")
                .unwrap_err()
                .contains("3 or 4")
        );
    }

    #[test]
    fn reports_line_numbers() {
        assert!(
            parse_set("a\tb\n", "quanpin")
                .unwrap_err()
                .contains("line 1")
        );
        assert!(
            parse_set("好\thao\thc\n好\tha o\thc\n", "quanpin")
                .unwrap_err()
                .contains("line 2")
        );
        assert!(
            parse_set("\thao\thc\n", "quanpin")
                .unwrap_err()
                .contains("empty sentence")
        );
    }
}
