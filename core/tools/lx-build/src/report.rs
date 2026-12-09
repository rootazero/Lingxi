//! 报告渲染：`import-rime` 的导入报告，`pack` 的打包报告与 NOTICE。纯字符串拼接，不引模板库。
use format::{Meta, Source};

use crate::character::CharacterStats;
use crate::lexicon::LexiconStats;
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

/// `import-lexicon` 的报告：只有统计数字与新增词。
///
/// 没有「格式错误行数」这一项：类别词表有格式不对的行时 `parse_words` 直接报错退出，
/// 根本走不到出报告这一步（不允许部分导入）。
///
/// 合规红线：报告里绝不出现基础词表的文本、读音或权重。基础词表当前来自 rime-wanxiang
/// （CC-BY-4.0），但它上面叠着上游与语料的许可约束，报告一律只写统计数字；只有新增词
/// （来自 MIT 许可的 THUOCL 类别词表）可以列出。
pub fn render_lexicon_report(stats: &LexiconStats, new_words: &[String]) -> String {
    let mut out = String::from("# lx-build import-lexicon report\n\n");
    out.push_str("| metric | count |\n|---|---:|\n");
    out.push_str(&format!("| input word lines | {} |\n", stats.input_lines));
    out.push_str(&format!("| unique words | {} |\n", stats.unique_words));
    out.push_str(&format!(
        "| present in base dictionary (tagged as category) | {} |\n",
        stats.tagged_in_base
    ));
    out.push_str(&format!(
        "| added from phrase file | {} |\n",
        stats.from_phrases
    ));
    out.push_str(&format!(
        "| added char-by-char (inferred) | {} |\n",
        stats.inferred
    ));
    out.push_str(&format!(
        "| skipped without reading | {} |\n",
        stats.no_reading
    ));
    out.push_str(&format!("| new entries written | {} |\n", stats.added));
    out.push_str("\n## new words\n\n");
    for word in new_words {
        out.push_str(&format!("- {word}\n"));
    }
    out
}

/// `merge-vocab` 的统计：只有数字。
///
/// 合规红线：报告里绝不出现词条正文——两份输入里 base 是上游词表派生（当前为
/// rime-wanxiang，CC-BY-4.0，且可能叠加更严的上游/语料条款），所以这里只写计数与词形数，
/// 不贴任何词。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MergeStats {
    /// base 的词条数（行）。
    pub base_entries: usize,
    /// base 的词形数（不同文本数）。
    pub base_texts: usize,
    /// add 的词条数（行）。
    pub add_entries: usize,
    /// add 的词形数（不同文本数）。
    pub add_texts: usize,
    /// 追加的词条数（行）。
    pub added_entries: usize,
    /// 追加的词形数（不同文本数）。
    pub added_texts: usize,
    /// 跳过的词条数（行）：text 在 base 里已经存在。
    pub skipped_entries: usize,
    /// 跳过的词形数（不同文本数）。
    pub skipped_texts: usize,
    /// 输出总词条数（行）。
    pub out_entries: usize,
    /// 输出总词形数（不同文本数）。
    pub out_texts: usize,
    /// 去重前的词形数（base 与 add 的文本并集）。
    pub texts_before_dedup: usize,
}

/// `merge-vocab` 的报告：只有统计数字。
pub fn render_merge_report(stats: &MergeStats) -> String {
    let mut out = String::from("# lx-build merge-vocab report\n\n");
    out.push_str("| metric | count |\n|---|---:|\n");
    out.push_str(&format!("| base entries | {} |\n", stats.base_entries));
    out.push_str(&format!("| base unique texts | {} |\n", stats.base_texts));
    out.push_str(&format!("| add entries | {} |\n", stats.add_entries));
    out.push_str(&format!("| add unique texts | {} |\n", stats.add_texts));
    out.push_str(&format!(
        "| unique texts before dedup | {} |\n",
        stats.texts_before_dedup
    ));
    out.push_str(&format!(
        "| unique texts after dedup | {} |\n",
        stats.out_texts
    ));
    out.push_str(&format!("| added entries | {} |\n", stats.added_entries));
    out.push_str(&format!("| added unique texts | {} |\n", stats.added_texts));
    out.push_str(&format!(
        "| skipped entries (text already in base) | {} |\n",
        stats.skipped_entries
    ));
    out.push_str(&format!(
        "| skipped unique texts | {} |\n",
        stats.skipped_texts
    ));
    out.push_str(&format!("| output entries | {} |\n", stats.out_entries));
    out.push_str(&format!("| output unique texts | {} |\n", stats.out_texts));
    out.push_str("\n规则：base 赢且行逐字节不动；add 里 text 在 base 中已存在的整组丢弃，其余按 add 的原序追加。\n");
    out
}

/// `filter-vocab` 的统计：只有数字。
///
/// 与 `MergeStats` 同一条合规红线：报告里绝不出现词条正文——输入是上游词表派生
/// （当前为 rime-wanxiang，CC-BY-4.0）加上 THUOCL 类别词，所以这里只写计数与词形数。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FilterStats {
    /// 字符数门槛（`--min-chars`）。
    pub min_chars: usize,
    /// 输入词条数（行）。
    pub input_entries: usize,
    /// 输入词形数（不同文本数）。
    pub input_texts: usize,
    /// 留下的词条数（行）。
    pub kept_entries: usize,
    /// 在常规字符数门槛下额外保留的三字词。
    pub short_coverage_entries: usize,
    /// 留下的词形数（不同文本数）。
    pub kept_texts: usize,
    /// 被筛掉的词条数（行）。
    pub dropped_entries: usize,
    /// 被筛掉的词形数（不同文本数）。
    pub dropped_texts: usize,
}

/// `filter-vocab` 的报告：只有统计数字。
pub fn render_filter_report(stats: &FilterStats) -> String {
    let mut out = String::from("# lx-build filter-vocab report\n\n");
    out.push_str("| metric | count |\n|---|---:|\n");
    out.push_str(&format!("| min characters | {} |\n", stats.min_chars));
    out.push_str(&format!("| input entries | {} |\n", stats.input_entries));
    out.push_str(&format!("| input unique texts | {} |\n", stats.input_texts));
    out.push_str(&format!("| kept entries | {} |\n", stats.kept_entries));
    if stats.short_coverage_entries > 0 {
        out.push_str(&format!(
            "| short coverage entries | {} |\n",
            stats.short_coverage_entries
        ));
    }
    out.push_str(&format!("| kept unique texts | {} |\n", stats.kept_texts));
    out.push_str(&format!(
        "| dropped entries (text shorter than threshold) | {} |\n",
        stats.dropped_entries
    ));
    out.push_str(&format!(
        "| dropped unique texts | {} |\n",
        stats.dropped_texts
    ));
    out.push_str(
        "\n规则：按文本的 Unicode 字符数筛，留下的行逐字节原样写出；同一个文本的各读音整组保留。\n",
    );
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

/// `import-rime --samples` 落盘的内容：掉行样例（原文可能含上游词表的词条/注释）与残余
/// 平局样例，跟 `--report` 分开成独立文件，这样 `--report` 的输出永远可以直接提交，不受
/// 上游许可条款约束。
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
    pub character: Option<CharacterStats>,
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
        "- input entries: {}\n\
         - dropped ambiguous (count below threshold): {}\n\
         - dropped category words (raw count below threshold): {}\n\
         - reserved basic slots: {}\n\
         - reserved category slots: {}\n\
         - pruned total (every entry dropped from the dictionary): {}\n\
         - of which basic tier (reservation overflow): {}\n\
         - of which category tier (reservation overflow): {}\n\
         - kept entries: {}\n\
         - kept with zero corpus count: {}\n\
         - exempt from min_category_count by tier protection: {}\n\
         - exempt from ambiguous_min_count by tier protection: {}\n\
         - total c_eff: {:.1}\n",
        r.score.input,
        r.score.dropped_ambiguous,
        r.score.dropped_category,
        r.score.reserved_basic,
        r.score.reserved_category,
        r.score.pruned,
        r.score.pruned_basic,
        r.score.pruned_category,
        r.score.kept,
        r.score.zero_count,
        r.score.exempt_min_category,
        r.score.exempt_ambiguous,
        r.score.total_c_eff
    ));
    out.push_str("\n## language model\n\n");
    out.push_str(&format!(
        "- text pairs read: {}\n- unknown text pairs: {}\n- pairs after prior split: {}\n- pruned below min count: {}\n- pruned by per-row cap: {}\n- kept pairs: {}\n- rows with successors: {}\n- start pairs: {}\n- replica ratio (split / text): {:.3}\n\n### stage units\n\n- start input text pairs: {}\n- start unknown text pairs: {}\n- start reading pairs pruned below min count: {}\n- start reading pairs pruned by cap: {}\n- start reading pairs kept: {}\n- ordinary input text pairs: {}\n- ordinary unknown text pairs: {}\n- ordinary reading pairs pruned below min count: {}\n- ordinary reading pairs pruned by cap: {}\n- ordinary reading pairs kept: {}\n",
        r.lm.text_pairs,
        r.lm.unknown_text,
        r.lm.split_pairs,
        r.lm.pruned_min,
        r.lm.pruned_cap,
        r.lm.kept_pairs,
        r.lm.rows_with_successors,
        r.lm.start_pairs,
        r.lm.split_pairs as f64 / r.lm.text_pairs.max(1) as f64,
        r.lm.start.input_text_pairs,
        r.lm.start.unknown_text_pairs,
        r.lm.start.pruned_reading_pairs_min,
        r.lm.start.pruned_reading_pairs_cap,
        r.lm.start.kept_reading_pairs,
        r.lm.ordinary.input_text_pairs,
        r.lm.ordinary.unknown_text_pairs,
        r.lm.ordinary.pruned_reading_pairs_min,
        r.lm.ordinary.pruned_reading_pairs_cap,
        r.lm.ordinary.kept_reading_pairs
    ));
    if let Some(character) = &r.character {
        out.push_str(&format!(
            "\n### character backoff\n\n- start rows: {}\n- start kept: {}\n- pair rows: {}\n- pair kept: {}\n- pairs below min count: {}\n- pairs at the -4 floor (not stored): {}\n- triple rows: {}\n- triple kept: {}\n- triples below min count: {}\n- triples at the -4 floor (not stored): {}\n",
            character.start_rows,
            character.start_kept,
            character.pair_rows,
            character.pair_kept,
            character.pair_pruned_min,
            character.pair_pruned_floor,
            character.triple_rows,
            character.triple_kept,
            character.triple_pruned_min,
            character.triple_pruned_floor,
        ));
    }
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
