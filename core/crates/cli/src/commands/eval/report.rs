//! markdown 报告与一行摘要。日期由 Makefile 放进文件名，这里不引日期库。
use std::path::Path;
use std::time::Duration;

use engine::{EngineConfig, FUZZY_RULES};

use super::metrics::{BUCKETS, Stats};

pub struct RunInfo<'a> {
    pub set: &'a Path,
    pub lines: usize,
    pub dict: &'a Path,
    pub dict_bytes: u64,
    pub scheme: &'a str,
    pub tunes: &'a [String],
    pub config: &'a EngineConfig,
    pub has_lm: bool,
    pub elapsed: Duration,
    /// 头部附加说明（学习目录挂载等），每条一行，出现在 config 行之后。
    pub notes: &'a [String],
}

pub fn render(info: &RunInfo<'_>, stats: &Stats) -> String {
    let mut out = render_header(info, stats);
    out.push_str(&render_metrics(info, stats));
    out.push_str(&render_buckets(stats));
    out.push_str(&render_errors(stats));
    out
}

/// 标题、可选的无语言模型警告，以及 set/scheme/dict/tune/config/build 信息行。
fn render_header(info: &RunInfo<'_>, stats: &Stats) -> String {
    let mut out = String::from("# lingxi eval report\n\n");
    if !info.has_lm {
        out.push_str("> ⚠ 词库没有语言模型：整句只按一元链打分，本报告不代表语言模型质量。\n\n");
    }
    let considered = stats.evaluated + stats.skipped;
    let subset = if considered == 0 {
        0.0
    } else {
        100.0 * stats.evaluated as f64 / considered as f64
    };
    out.push_str(&format!(
        "- set: `{}`（{} 行；评测 {}，跳过 {}（按键数 > max_keys={}），评测子集占比 {subset:.1}%）\n",
        info.set.display(),
        info.lines,
        stats.evaluated,
        stats.skipped,
        info.config.max_keys
    ));
    out.push_str(&format!("- scheme: {}\n", info.scheme));
    out.push_str(&format!(
        "- dict: `{}`（{} 字节，语言模型：{}）\n",
        info.dict.display(),
        info.dict_bytes,
        if info.has_lm { "有" } else { "无" }
    ));
    out.push_str(&format!(
        "- tune: {}\n",
        if info.tunes.is_empty() {
            "无".to_string()
        } else {
            info.tunes.join(", ")
        }
    ));
    out.push_str(&format!("- config: {}\n", config_line(info.config)));
    for note in info.notes {
        out.push_str(&format!("- {note}\n"));
    }
    out.push_str(&format!(
        "- build: {}，{} {}\n\n",
        if cfg!(debug_assertions) {
            "debug（延迟数字无意义）"
        } else {
            "release"
        },
        std::env::consts::OS,
        std::env::consts::ARCH
    ));
    out
}

/// `## 指标`：整句首选率、字准确率、每键延迟 p50/p99、按键总数、总耗时。
fn render_metrics(info: &RunInfo<'_>, stats: &Stats) -> String {
    let mut out = String::from("## 指标\n\n| 指标 | 值 |\n|---|---:|\n");
    out.push_str(&format!(
        "| 整句首选率 | {} |\n",
        pct(stats.exact, stats.evaluated)
    ));
    out.push_str(&format!(
        "| 字准确率 | {} |\n",
        pct(stats.matched, stats.ref_chars)
    ));
    out.push_str(&format!("| 每键延迟 p50 | {} µs |\n", stats.p50_us()));
    out.push_str(&format!("| 每键延迟 p99 | {} µs |\n", stats.p99_us()));
    out.push_str(&format!(
        "| 上屏键延迟 p50 | {} µs |\n",
        stats.commit_p50_us()
    ));
    out.push_str(&format!(
        "| 上屏键延迟 p99 | {} µs |\n",
        stats.commit_p99_us()
    ));
    out.push_str(&format!("| 按键总数 | {} |\n", stats.keys));
    out.push_str(&format!(
        "| 总耗时 | {:.1} s |\n",
        info.elapsed.as_secs_f64()
    ));
    out
}

/// `## 按参考长度分桶`：每个 BUCKETS 区间一行。
fn render_buckets(stats: &Stats) -> String {
    let mut out = String::from(
        "\n## 按参考长度分桶\n\n| 参考长度 | 句数 | 首选率 | 字准确率 |\n|---|---:|---:|---:|\n",
    );
    for ((name, _, _), b) in BUCKETS.iter().zip(&stats.buckets) {
        out.push_str(&format!(
            "| {name} | {} | {} | {} |\n",
            b.sentences,
            pct(b.exact, b.sentences),
            pct(b.matched, b.ref_chars)
        ));
    }
    out
}

/// `## 错例（前 20）`：行号、参考、假设。
fn render_errors(stats: &Stats) -> String {
    let mut out = String::from("\n## 错例（前 20）\n\n| 行 | 参考 | 假设 |\n|---:|---|---|\n");
    for (line, reference, hypothesis) in &stats.errors {
        out.push_str(&format!("| {line} | {reference} | {hypothesis} |\n"));
    }
    out
}

pub fn summary(stats: &Stats, max_keys: usize, elapsed: Duration) -> String {
    format!(
        "eval: {} evaluated, {} skipped (> max_keys {}); top1 {}; chars {}; p50 {}µs p99 {}µs; keys {}; {:.1}s; commit p50 {}µs p99 {}µs",
        stats.evaluated,
        stats.skipped,
        max_keys,
        pct(stats.exact, stats.evaluated),
        pct(stats.matched, stats.ref_chars),
        stats.p50_us(),
        stats.p99_us(),
        stats.keys,
        elapsed.as_secs_f64(),
        stats.commit_p50_us(),
        stats.commit_p99_us()
    )
}

/// `--learn` 的报告段（spec §11.2）：两遍字准确率、差值、教学句数、学习目录各表条目数。
pub fn learn_section(first: &Stats, second: &Stats, taught: usize, sizes: &str) -> String {
    format!(
        "\n## 学习回归（--learn）\n\n| 指标 | 值 |\n|---|---:|\n| 第一遍字准确率（冷评，无学习层） | {} |\n| 第二遍字准确率（挂载学习目录，只读） | {} |\n| 差值 | {:+.2} pp |\n| 教学句数 | {taught} |\n| 学习目录 | {sizes} |\n",
        pct(first.matched, first.ref_chars),
        pct(second.matched, second.ref_chars),
        delta_pp(first, second)
    )
}

pub fn learn_summary(first: &Stats, second: &Stats, sizes: &str) -> String {
    format!(
        "learn: first {}; second {}; delta {:+.2}pp; {sizes}",
        pct(first.matched, first.ref_chars),
        pct(second.matched, second.ref_chars),
        delta_pp(first, second)
    )
}

fn delta_pp(first: &Stats, second: &Stats) -> f64 {
    100.0 * (ratio(second.matched, second.ref_chars) - ratio(first.matched, first.ref_chars))
}

fn ratio(num: usize, den: usize) -> f64 {
    if den == 0 {
        0.0
    } else {
        num as f64 / den as f64
    }
}

fn pct(num: usize, den: usize) -> String {
    if den == 0 {
        return "n/a".to_string();
    }
    format!("{:.2}% ({num}/{den})", 100.0 * num as f64 / den as f64)
}

fn config_line(c: &EngineConfig) -> String {
    format!(
        "scheme {}, max_keys {}, max_candidates {}, max_paths_per_start {}, max_word_syllables {}, beam_width {}, span_candidates {}, abbrev_span_candidates {}, backoff_penalty {}, placeholder_score {}, user_unigram_floor {}, {}",
        c.scheme.protocol_key(),
        c.max_keys,
        c.max_candidates,
        c.max_paths_per_start,
        c.max_word_syllables,
        c.beam_width,
        c.span_candidates,
        c.abbrev_span_candidates,
        c.backoff_penalty,
        c.placeholder_score,
        c.user_unigram_floor,
        spelling_line(c)
    )
}

/// 分期 3.5 的拼写项：四个惩罚、纠错开关、开着的模糊音规则、补全参数。
fn spelling_line(c: &EngineConfig) -> String {
    let fuzzy: Vec<&str> = FUZZY_RULES
        .into_iter()
        .filter(|rule| c.fuzzy.contains(*rule))
        .map(|rule| rule.name())
        .collect();
    format!(
        "abbrev_penalty {}, partial_penalty {}, fuzzy_penalty {}, correction_penalty {}, correction_enabled {}, fuzzy [{}], completion_min_syllables {}, completion_candidates {}",
        c.abbrev_penalty,
        c.partial_penalty,
        c.fuzzy_penalty,
        c.correction_penalty,
        u8::from(c.correction_enabled),
        fuzzy.join(" "),
        c.completion_min_syllables,
        c.completion_candidates
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_line_lists_spelling_tunables() {
        let mut config = EngineConfig::default();
        config.set("fuzzy_z_zh", "1").unwrap();
        config.set("fuzzy_n_l", "1").unwrap();
        config.set("abbrev_penalty", "-1.4").unwrap();
        config.set("correction_penalty", "-6.9").unwrap();
        // 纠错默认关（Task 5），这里显式打开以验证开关写进报告
        config.set("correction_enabled", "1").unwrap();
        let line = config_line(&config);
        assert!(line.contains("abbrev_penalty -1.4"), "{line}");
        assert!(line.contains("correction_penalty -6.9"), "{line}");
        assert!(line.contains("correction_enabled 1"), "{line}");
        assert!(line.contains("fuzzy [z_zh n_l]"), "{line}");
        assert!(line.contains("completion_candidates 4"), "{line}");
        assert!(line.contains("user_unigram_floor -8"), "{line}");
    }

    #[test]
    fn pct_and_summary_shapes() {
        assert_eq!(pct(3, 4), "75.00% (3/4)");
        assert_eq!(pct(0, 0), "n/a");
        let mut stats = Stats::default();
        stats.record(1, "你好", "你好");
        let line = summary(&stats, 48, Duration::from_millis(1500));
        assert!(line.starts_with("eval: 1 evaluated, 0 skipped (> max_keys 48); top1 100.00% (1/1); chars 100.00% (2/2); p50 0µs p99 0µs; keys 0; 1.5s"), "{line}");
        assert!(line.ends_with("; commit p50 0µs p99 0µs"), "{line}");
    }

    #[test]
    fn notes_follow_the_config_line() {
        let config = EngineConfig::default();
        let notes = vec!["learner: `x`".to_string()];
        let info = RunInfo {
            set: Path::new("s.tsv"),
            lines: 0,
            dict: Path::new("d.lx"),
            dict_bytes: 0,
            scheme: "quanpin",
            tunes: &[],
            config: &config,
            has_lm: true,
            elapsed: Duration::ZERO,
            notes: &notes,
        };
        let md = render(&info, &Stats::default());
        assert!(md.contains("\n- learner: `x`\n- build: "), "{md}");
    }

    #[test]
    fn learn_section_and_summary_report_both_passes() {
        let mut first = Stats::default();
        first.record(1, "你好得", "你好的");
        let mut second = Stats::default();
        second.record(1, "你好得", "你好得");
        let section = learn_section(&first, &second, 1, "用户词 1、计数 2、n-gram 3");
        assert!(
            section.contains("| 第一遍字准确率（冷评，无学习层） | 66.67% (2/3) |"),
            "{section}"
        );
        assert!(
            section.contains("| 第二遍字准确率（挂载学习目录，只读） | 100.00% (3/3) |"),
            "{section}"
        );
        assert!(section.contains("| 差值 | +33.33 pp |"), "{section}");
        assert!(
            section.contains("| 学习目录 | 用户词 1、计数 2、n-gram 3 |"),
            "{section}"
        );
        let line = learn_summary(&first, &second, "用户词 1、计数 2、n-gram 3");
        assert_eq!(
            line,
            "learn: first 66.67% (2/3); second 100.00% (3/3); delta +33.33pp; 用户词 1、计数 2、n-gram 3"
        );
    }
}
