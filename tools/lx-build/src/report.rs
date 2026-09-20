//! 报告渲染：导入报告（本任务）与打包报告（Task 15）。纯字符串拼接，不引模板库。

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FileStats {
    pub rows: usize,
    pub kept: usize,
    pub no_code: usize,
    pub unmappable: usize,
    pub too_long: usize,
    pub duplicates: usize,
    pub inferred: usize,
    pub ambiguous: usize,
    pub unknown_char: usize,
}

pub fn render_import_report(files: &[(String, FileStats)], samples: &[String]) -> String {
    let mut out = String::from("# lx-build import report\n\n");
    out.push_str("| file | rows | kept | no_code | unmappable | too_long | duplicates | inferred | ambiguous | unknown_char |\n");
    out.push_str("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n");
    let mut total = FileStats::default();
    for (name, s) in files {
        out.push_str(&format!(
            "| {name} | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
            s.rows,
            s.kept,
            s.no_code,
            s.unmappable,
            s.too_long,
            s.duplicates,
            s.inferred,
            s.ambiguous,
            s.unknown_char
        ));
        total.rows += s.rows;
        total.kept += s.kept;
        total.no_code += s.no_code;
        total.unmappable += s.unmappable;
        total.too_long += s.too_long;
        total.duplicates += s.duplicates;
        total.inferred += s.inferred;
        total.ambiguous += s.ambiguous;
        total.unknown_char += s.unknown_char;
    }
    out.push_str(&format!(
        "| **total** | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
        total.rows,
        total.kept,
        total.no_code,
        total.unmappable,
        total.too_long,
        total.duplicates,
        total.inferred,
        total.ambiguous,
        total.unknown_char
    ));
    if !samples.is_empty() {
        out.push_str("\n## dropped samples\n\n");
        for sample in samples {
            out.push_str(&format!("- {sample}\n"));
        }
    }
    out
}
