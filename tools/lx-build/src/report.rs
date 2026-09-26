//! 报告渲染：`import-rime` 的导入报告，`pack` 的打包报告与 NOTICE。纯字符串拼接，不引模板库。
use lingxi_format::{Meta, Source};

use crate::lm_build::LmStats;
use crate::primary::TieStats;
use crate::score::ScoreStats;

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
    pub reserved_text: usize,
}

pub fn render_import_report(files: &[(String, FileStats)], ties: Option<&TieStats>) -> String {
    let mut out = String::from("# lx-build import report\n\n");
    // 列名 no_code_dropped：这一列数的是因为没给字表（--char-table）而被丢弃的无注音行，
    // 不是「文本没有编码」；`FileStats::no_code` 字段名不变，只改这里展示给人看的表头。
    out.push_str(
        "| file | rows | kept | no_code_dropped | unmappable | too_long | duplicates | inferred | ambiguous | unknown_char | reserved_text |\n",
    );
    out.push_str("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n");
    let mut total = FileStats::default();
    for (name, s) in files {
        out.push_str(&format!(
            "| {name} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
            s.rows,
            s.kept,
            s.no_code,
            s.unmappable,
            s.too_long,
            s.duplicates,
            s.inferred,
            s.ambiguous,
            s.unknown_char,
            s.reserved_text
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
        total.reserved_text += s.reserved_text;
    }
    out.push_str(&format!(
        "| **total** | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
        total.rows,
        total.kept,
        total.no_code,
        total.unmappable,
        total.too_long,
        total.duplicates,
        total.inferred,
        total.ambiguous,
        total.unknown_char,
        total.reserved_text
    ));
    if let Some(t) = ties {
        out.push_str(&render_tie_break(t));
    }
    out
}

fn render_tie_break(t: &TieStats) -> String {
    let mut out = String::from("\n## primary tie-break\n\n");
    out.push_str("| tied texts | broken | kept |\n|---:|---:|---:|\n");
    out.push_str(&format!("| {} | {} | {} |\n", t.groups, t.broken, t.kept));
    out.push_str(
        "\n规则：只动并列最高先验的读音集合，唯一主读音匹配最多者拿 share，其余均分；残余平局样例见 --samples。\n",
    );
    out
}

/// `import-rime --samples` 落盘的内容：掉行样例（原文可能含 rime-ice 的词条/注释）与残余
/// 平局样例，跟 `--report` 分开成独立文件，这样 `--report` 的输出永远可以直接提交，不受
/// GPL 规则约束。
pub fn render_dropped_samples(samples: &[String], kept_ties: &[String]) -> String {
    let mut out = String::from("# lx-build import-rime dropped samples\n\n");
    for sample in samples {
        out.push_str(&format!("- {sample}\n"));
    }
    if !kept_ties.is_empty() {
        out.push_str("\n## kept ties (no unique primary match)\n\n");
        for sample in kept_ties {
            out.push_str(&format!("- {sample}\n"));
        }
    }
    out
}

pub struct PackReport {
    pub name: String,
    pub build_id: u64,
    pub file_size: usize,
    pub sections: Vec<(String, usize)>,
    pub score: ScoreStats,
    pub lm: LmStats,
    pub params: Vec<(String, String)>,
    pub sources: Vec<Source>,
    /// 探针词 → 前几条后继 (文本, logp)。
    pub probes: Vec<(String, Vec<(String, f32)>)>,
}

pub fn render_pack_report(r: &PackReport) -> String {
    let mut out = format!(
        "# {} build report\n\nbuild_id: `{:#018x}`  \nfile size: {} bytes\n\n",
        r.name, r.build_id, r.file_size
    );
    out.push_str("## sections\n\n| section | bytes |\n|---|---:|\n");
    for (tag, len) in &r.sections {
        out.push_str(&format!("| {tag} | {len} |\n"));
    }
    out.push_str("\n## dictionary\n\n");
    out.push_str(&format!(
        "- input entries: {}\n- dropped ambiguous (count below threshold): {}\n- pruned long words: {}\n- kept entries: {}\n- kept with zero corpus count: {}\n- total c_eff: {:.1}\n",
        r.score.input,
        r.score.dropped_ambiguous,
        r.score.pruned,
        r.score.kept,
        r.score.zero_count,
        r.score.total_c_eff
    ));
    out.push_str("\n## language model\n\n");
    out.push_str(&format!(
        "- text pairs read: {}\n- unknown text pairs: {}\n- pairs after prior split: {}\n- pruned below min count: {}\n- pruned by per-row cap: {}\n- kept pairs: {}\n- rows with successors: {}\n- start pairs: {}\n- replica ratio (split / text): {:.3}\n",
        r.lm.text_pairs,
        r.lm.unknown_text,
        r.lm.split_pairs,
        r.lm.pruned_min,
        r.lm.pruned_cap,
        r.lm.kept_pairs,
        r.lm.rows_with_successors,
        r.lm.start_pairs,
        r.lm.split_pairs as f64 / r.lm.text_pairs.max(1) as f64
    ));
    out.push_str("\n## params\n\n");
    for (k, v) in &r.params {
        out.push_str(&format!("- {k} = {v}\n"));
    }
    out.push_str("\n## sources\n\n");
    for s in &r.sources {
        out.push_str(&format!("- {} {} ({})\n", s.name, s.version, s.license));
    }
    out.push_str("\n## probes\n\n");
    for (word, successors) in &r.probes {
        let list: Vec<String> = successors
            .iter()
            .map(|(t, p)| format!("{t} ({p:.2})"))
            .collect();
        out.push_str(&format!("- {word} → {}\n", list.join(", ")));
    }
    out
}

pub fn render_notice(meta: &Meta) -> String {
    let mut out = format!(
        "{}\nLicense: {}\n{}\n\nThis file was built by lx-build from:\n",
        meta.name, meta.license, meta.attribution
    );
    for s in &meta.sources {
        out.push_str(&format!("- {} {} ({})\n", s.name, s.version, s.license));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reserved_counts_are_per_file_and_total() {
        let md = render_import_report(
            &[
                (
                    "a".into(),
                    FileStats {
                        rows: 3,
                        reserved_text: 3,
                        ..FileStats::default()
                    },
                ),
                (
                    "b".into(),
                    FileStats {
                        rows: 1,
                        kept: 1,
                        ..FileStats::default()
                    },
                ),
            ],
            None,
        );
        let rows: Vec<Vec<_>> = md
            .lines()
            .filter(|l| l.starts_with('|'))
            .map(|l| l.split('|').map(str::trim).collect())
            .collect();
        let col = rows[0].iter().position(|&c| c == "reserved_text").unwrap();
        assert!(rows.iter().all(|r| r.len() == rows[0].len()));
        assert_eq!([rows[2][col], rows[3][col], rows[4][col]], ["3", "0", "3"]);
    }
}
