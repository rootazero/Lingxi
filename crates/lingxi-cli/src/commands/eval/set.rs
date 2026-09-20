//! 评测集：三列 TSV（句子、全拼键、小鹤键），`#` 与空行跳过；列数、键字符不对报行号。
#[derive(Debug)]
pub struct Case {
    pub line: usize,
    pub sentence: String,
    pub keys: String,
}

pub fn parse_set(src: &str, scheme: &str) -> Result<Vec<Case>, String> {
    let column = match scheme {
        "quanpin" => 1,
        "xiaohe" => 2,
        other => return Err(format!("unknown scheme `{other}`; use quanpin or xiaohe")),
    };
    let mut cases = Vec::new();
    for (index, line) in src.lines().enumerate() {
        let number = index + 1;
        if line.trim().is_empty() || line.starts_with('#') {
            continue;
        }
        let cols: Vec<&str> = line.split('\t').collect();
        if cols.len() != 3 {
            return Err(format!(
                "line {number}: expected 3 tab-separated columns, got {}",
                cols.len()
            ));
        }
        let keys = cols[column];
        if keys.is_empty() || !keys.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
            return Err(format!(
                "line {number}: keys `{keys}` must be non-empty and only [a-z']"
            ));
        }
        if cols[0].is_empty() {
            return Err(format!("line {number}: empty sentence"));
        }
        cases.push(Case {
            line: number,
            sentence: cols[0].to_string(),
            keys: keys.to_string(),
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
