//! Rime `dict.yaml`：头是 `---` 与 `...` 之间的 YAML 子集（name / version / sort / columns /
//! import_tables），正文按制表符分列。自写解析，不引 YAML 库；只认 rime 生态（当前
//! rime-wanxiang）dict.yaml 用到的写法。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use crate::error::{Error, Result, parse_error, read_to_string};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Column {
    Text,
    Code,
    Weight,
}

const DEFAULT_COLUMNS: [Column; 3] = [Column::Text, Column::Code, Column::Weight];

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RimeHeader {
    pub name: String,
    pub version: String,
    /// 空表示默认的 `text, code, weight`。
    pub columns: Vec<Column>,
    pub import_tables: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RimeRow {
    pub line: usize,
    pub text: String,
    pub code: Option<String>,
    pub weight: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RimeDict {
    pub path: PathBuf,
    pub header: RimeHeader,
    pub rows: Vec<RimeRow>,
}

/// 解析一个文件。`only_section` 给定时只保留 `##### <段名>` 之后、下一个 `#####` 之前的行。
pub fn parse_dict(
    path: &Path,
    src: &str,
    only_section: Option<&str>,
) -> Result<(RimeHeader, Vec<RimeRow>)> {
    let mut lines = src.lines().enumerate().map(|(i, l)| (i + 1, l.trim_end()));
    // 头之前只允许注释与空行。
    loop {
        match lines.next() {
            None => return Err(parse_error(path, 1, "missing `---` header")),
            Some((_, "---")) => break,
            Some((_, line)) if line.is_empty() || line.starts_with('#') => continue,
            Some((number, _)) => {
                return Err(parse_error(
                    path,
                    number,
                    "expected `---` before dictionary body",
                ));
            }
        }
    }
    let header = parse_header(path, &mut lines)?;
    let rows = parse_body(path, &header, lines, only_section)?;
    Ok((header, rows))
}

fn parse_header<'a>(
    path: &Path,
    lines: &mut impl Iterator<Item = (usize, &'a str)>,
) -> Result<RimeHeader> {
    let mut header = RimeHeader::default();
    let mut list_key: Option<String> = None;
    let mut last_line = 0;
    for (number, raw) in lines.by_ref() {
        last_line = number;
        let line = strip_comment(raw);
        if line.trim() == "..." {
            return Ok(header);
        }
        if line.trim().is_empty() {
            continue;
        }
        if let Some(item) = line.trim_start().strip_prefix("- ") {
            match list_key.as_deref() {
                Some("columns") => header
                    .columns
                    .push(parse_column(path, number, item.trim())?),
                Some("import_tables") => header.import_tables.push(item.trim().to_string()),
                _ => {}
            }
            continue;
        }
        let (key, value) = line
            .split_once(':')
            .ok_or_else(|| parse_error(path, number, "expected `key: value` in header"))?;
        let value = unquote(value.trim());
        list_key = value.is_empty().then(|| key.trim().to_string());
        match key.trim() {
            "name" => header.name = value,
            "version" => header.version = value,
            _ => {}
        }
    }
    Err(parse_error(
        path,
        last_line.max(1),
        "header not closed with `...`",
    ))
}

fn parse_column(path: &Path, line: usize, item: &str) -> Result<Column> {
    match item {
        "text" => Ok(Column::Text),
        "code" => Ok(Column::Code),
        "weight" => Ok(Column::Weight),
        other => Err(parse_error(path, line, format!("unknown column `{other}`"))),
    }
}

fn parse_body<'a>(
    path: &Path,
    header: &RimeHeader,
    lines: impl Iterator<Item = (usize, &'a str)>,
    only_section: Option<&str>,
) -> Result<Vec<RimeRow>> {
    let columns: &[Column] = if header.columns.is_empty() {
        &DEFAULT_COLUMNS
    } else {
        &header.columns
    };
    let mut rows = Vec::new();
    let mut in_wanted_section = only_section.is_none();
    for (number, line) in lines {
        if let Some(heading) = line.strip_prefix("#####") {
            in_wanted_section = only_section.is_none_or(|wanted| heading.trim() == wanted);
            continue;
        }
        if line.is_empty() || line.starts_with('#') || !in_wanted_section {
            continue;
        }
        if let Some(row) = parse_row(path, number, line, columns)? {
            rows.push(row);
        }
    }
    Ok(rows)
}

fn parse_row(
    path: &Path,
    number: usize,
    line: &str,
    columns: &[Column],
) -> Result<Option<RimeRow>> {
    let mut row = RimeRow {
        line: number,
        text: String::new(),
        code: None,
        weight: None,
    };
    for (column, field) in columns.iter().zip(line.split('\t')) {
        let field = field.trim();
        match column {
            Column::Text => row.text = field.to_string(),
            Column::Code if !field.is_empty() => row.code = Some(field.to_string()),
            Column::Weight if !field.is_empty() => {
                row.weight = Some(
                    field
                        .parse()
                        .map_err(|_| parse_error(path, number, format!("bad weight `{field}`")))?,
                );
            }
            _ => {}
        }
    }
    Ok((!row.text.is_empty()).then_some(row))
}

/// 去掉 ` #` 之后的注释（YAML 要求 `#` 前有空白）。
fn strip_comment(line: &str) -> &str {
    match line.find(" #") {
        Some(index) => &line[..index],
        None => line.strip_prefix('#').map_or(line, |_| ""),
    }
}

fn unquote(value: &str) -> String {
    value
        .strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .unwrap_or(value)
        .to_string()
}

/// 先按 `import_tables` 顺序递归装入子表（相对本文件目录，补 `.dict.yaml`），再放本表。
/// 段过滤对每个文件同样生效。循环导入或深度超过 8 报错。
pub fn load_with_imports(path: &Path, only_section: Option<&str>) -> Result<Vec<RimeDict>> {
    let mut out = Vec::new();
    let mut visiting = HashSet::new();
    load_into(path, only_section, &mut out, &mut visiting, 0)?;
    Ok(out)
}

fn load_into(
    path: &Path,
    only_section: Option<&str>,
    out: &mut Vec<RimeDict>,
    visiting: &mut HashSet<PathBuf>,
    depth: usize,
) -> Result<()> {
    let key = path.to_path_buf();
    if depth > 8 || !visiting.insert(key.clone()) {
        return Err(Error::Invalid(format!(
            "import cycle or depth > 8 at {}",
            path.display()
        )));
    }
    let src = read_to_string(path)?;
    let (header, rows) = parse_dict(path, &src, only_section)?;
    let dir = path.parent().unwrap_or(Path::new("."));
    for table in &header.import_tables {
        let child = dir.join(format!("{table}.dict.yaml"));
        load_into(&child, only_section, out, visiting, depth + 1)?;
    }
    visiting.remove(&key);
    out.push(RimeDict {
        path: key,
        header,
        rows,
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const MINI: &str = include_str!("../tests/fixtures/mini.dict.yaml");

    fn parse(only: Option<&str>) -> (RimeHeader, Vec<RimeRow>) {
        parse_dict(Path::new("mini.dict.yaml"), MINI, only).unwrap()
    }

    #[test]
    fn parses_header_and_rows() {
        let (header, rows) = parse(None);
        assert_eq!(header.name, "mini");
        assert_eq!(header.version, "2026.01");
        assert!(header.columns.is_empty());
        assert_eq!(header.import_tables, vec!["sub".to_string()]);
        assert_eq!(rows.len(), 12);
        assert_eq!(
            rows[1],
            RimeRow {
                line: 12,
                text: "好的".into(),
                code: Some("hao de".into()),
                weight: Some(8000)
            }
        );
        assert_eq!(rows[9].text, "长大");
        assert_eq!(rows[9].code, None);
        assert_eq!(rows[9].weight, None);
    }

    #[test]
    fn section_filter_keeps_only_that_section() {
        let (_, rows) = parse(Some("无注音"));
        assert_eq!(
            rows.iter().map(|r| r.text.as_str()).collect::<Vec<_>>(),
            vec!["长大", "好了", "好X"]
        );
        assert!(parse(Some("没有这段")).1.is_empty());
    }

    #[test]
    fn declared_columns_reorder_fields() {
        let src =
            "---\nname: t\ncolumns:\n  - text\n  - weight\n...\n好\t1\n你好\t7000\n只有文本\n";
        let (header, rows) = parse_dict(Path::new("t"), src, None).unwrap();
        assert_eq!(header.columns, vec![Column::Text, Column::Weight]);
        assert_eq!(rows[0].weight, Some(1));
        assert_eq!(rows[0].code, None);
        assert_eq!(rows[2].weight, None);
    }

    #[test]
    fn bad_weight_and_missing_header_are_errors() {
        assert!(matches!(
            parse_dict(Path::new("t"), "---\nname: t\n...\n好\thao\tabc\n", None),
            Err(Error::Parse { line: 4, .. })
        ));
        assert!(matches!(
            parse_dict(Path::new("t"), "好\thao\t1\n", None),
            Err(Error::Parse { line: 1, .. })
        ));
        assert!(matches!(
            parse_dict(Path::new("t"), "---\nname: t\n", None),
            Err(Error::Parse { .. })
        ));
    }

    #[test]
    fn imports_are_loaded_first_in_order() {
        let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let dicts = load_with_imports(&fixtures.join("mini.dict.yaml"), None).unwrap();
        assert_eq!(dicts.len(), 2);
        assert_eq!(dicts[0].header.name, "sub");
        assert_eq!(dicts[1].header.name, "mini");
        assert_eq!(dicts[0].rows.len(), 2);
    }

    #[test]
    fn import_cycles_are_rejected() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("a.dict.yaml"),
            "---\nname: a\nimport_tables:\n  - b\n...\n",
        )
        .unwrap();
        std::fs::write(
            dir.path().join("b.dict.yaml"),
            "---\nname: b\nimport_tables:\n  - a\n...\n",
        )
        .unwrap();
        assert!(matches!(
            load_with_imports(&dir.path().join("a.dict.yaml"), None),
            Err(Error::Invalid(_))
        ));
    }
}
