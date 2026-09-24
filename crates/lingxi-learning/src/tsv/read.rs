//! 加载（spec §8.3）：逐行预校验后再交给内存表；坏行跳过并计入 `skipped_lines`；读不出或首行不合法
//! 的文件改名 `*.corrupt`、该表空表启动，文件名记入 `corrupt_files`。加载永不失败。
use std::io::ErrorKind;
use std::path::Path;

use lingxi_engine::{MAX_SYLLABLES, MAX_TEXT_BYTES, SENTENCE_START, syllable_id};

use super::{
    COUNTS_FILE, CountRow, HEADER_PREFIX, NGRAM_FILE, NgramRow, Rows, WORDS_FILE, WordRow,
};

/// 加载问题（spec §8.3）。`dropped_entries` 另由内存表（超容量）与落盘（写前校验）累加。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LoadReport {
    pub skipped_lines: u32,
    pub dropped_entries: u32,
    pub corrupt_files: Vec<String>,
}

pub fn load(dir: &Path) -> (Rows, LoadReport) {
    let mut report = LoadReport::default();
    let mut rows = Rows::default();
    if let Some((tick, body)) = read_table(dir, WORDS_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.words = parse_body(&body, parse_word, &mut report);
    }
    if let Some((tick, body)) = read_table(dir, COUNTS_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.counts = parse_body(&body, parse_count, &mut report);
    }
    if let Some((tick, body)) = read_table(dir, NGRAM_FILE, &mut report) {
        rows.tick = rows.tick.max(tick);
        rows.ngrams = parse_body(&body, parse_ngram, &mut report);
    }
    (rows, report)
}

/// 首行 `# lingxi-learning v1 tick=<u32>`，否则 None。
pub fn parse_header(content: &str) -> Option<u32> {
    content
        .lines()
        .next()?
        .strip_prefix(HEADER_PREFIX)?
        .parse()
        .ok()
}

/// 不存在为 None；读不出或首行不合法时改名 `*.corrupt` 并为 None。
fn read_table(dir: &Path, name: &str, report: &mut LoadReport) -> Option<(u32, String)> {
    let content = match std::fs::read_to_string(dir.join(name)) {
        Ok(content) => content,
        Err(err) if err.kind() == ErrorKind::NotFound => return None,
        Err(_) => {
            quarantine(dir, name, report);
            return None;
        }
    };
    let Some(tick) = parse_header(&content) else {
        quarantine(dir, name, report);
        return None;
    };
    Some((tick, content))
}

/// 改名到第一个不存在的 `name.corrupt`、`name.corrupt.1`、`name.corrupt.2`……，不覆盖更早的隔离文件。
///
/// 「查空名」与 rename 之间有 TOCTOU 窗口：别的进程恰好在这之间建了同名文件，Unix 的 rename 会把它
/// 覆盖掉。学习目录是单设备单实例独占（spec §13），不做加锁；多实例共享目录时要重新考虑这里。
fn quarantine(dir: &Path, name: &str, report: &mut LoadReport) {
    let free = (0..=u32::MAX)
        .map(|n| dir.join(corrupt_name(name, n)))
        .find(|path| !path.exists());
    let Some(target) = free else {
        report
            .corrupt_files
            .push(format!("{name} (no free .corrupt name; left in place)"));
        return;
    };
    match std::fs::rename(dir.join(name), &target) {
        Ok(()) => report.corrupt_files.push(name.to_string()),
        Err(err) => report
            .corrupt_files
            .push(format!("{name} (rename to .corrupt failed: {err})")),
    }
}

fn corrupt_name(name: &str, n: u32) -> String {
    if n == 0 {
        format!("{name}.corrupt")
    } else {
        format!("{name}.corrupt.{n}")
    }
}

fn parse_body<T>(content: &str, parse: fn(&str) -> Option<T>, report: &mut LoadReport) -> Vec<T> {
    let mut out = Vec::new();
    for line in content.lines().skip(1).filter(|line| !line.is_empty()) {
        match parse(line) {
            Some(row) => out.push(row),
            None => report.skipped_lines = report.skipped_lines.saturating_add(1),
        }
    }
    out
}

/// 恰好三列。
fn columns(line: &str) -> Option<[&str; 3]> {
    let mut parts = line.split('\t');
    let cols = [parts.next()?, parts.next()?, parts.next()?];
    parts.next().is_none().then_some(cols)
}

fn parse_word(line: &str) -> Option<WordRow> {
    let [names, text, tick] = columns(line)?;
    let syllables: Vec<u16> = names.split(' ').map(syllable_id).collect::<Option<_>>()?;
    let ok = syllables.len() <= MAX_SYLLABLES
        && !text.is_empty()
        && text.len() <= MAX_TEXT_BYTES
        && text != SENTENCE_START;
    if !ok {
        return None;
    }
    Some(WordRow {
        syllables,
        text: text.to_string(),
        tick: tick.parse().ok()?,
    })
}

fn parse_count(line: &str) -> Option<CountRow> {
    let [text, heat, last_tick] = columns(line)?;
    let heat: f32 = heat.parse().ok()?;
    if text.is_empty() || text == SENTENCE_START || !heat.is_finite() || heat < 0.0 {
        return None;
    }
    Some(CountRow {
        text: text.to_string(),
        heat,
        last_tick: last_tick.parse().ok()?,
    })
}

fn parse_ngram(line: &str) -> Option<NgramRow> {
    let [context, word, count] = columns(line)?;
    let context: Vec<String> = context.split(' ').map(str::to_string).collect();
    let count: u32 = count.parse().ok()?;
    // 句首记号 `<s>` 只能在前文首位（spec §8.3，2026-09-24 修订（分期 4，句首上下文））
    let ok = (1..=2).contains(&context.len())
        && context.iter().all(|c| !c.is_empty())
        && context.iter().skip(1).all(|c| c != SENTENCE_START)
        && !word.is_empty()
        && word != SENTENCE_START
        && count > 0;
    ok.then(|| NgramRow {
        context,
        word: word.to_string(),
        count,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;

    fn put(dir: &Path, name: &str, body: &str) {
        std::fs::write(dir.join(name), body).unwrap();
    }

    #[test]
    fn a_missing_directory_loads_empty_without_complaints() {
        let root = tempfile::tempdir().unwrap();
        let (rows, report) = load(&root.path().join("nope"));
        assert_eq!(rows, Rows::default());
        assert_eq!(report, LoadReport::default());
    }

    #[test]
    fn reads_rows_and_takes_the_largest_tick() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            WORDS_FILE,
            "# lingxi-learning v1 tick=3\nhao de\t豪的\t2\n\n",
        );
        put(
            d,
            COUNTS_FILE,
            "# lingxi-learning v1 tick=7\n豪的\t2.5\t6\n",
        );
        put(
            d,
            NGRAM_FILE,
            "# lingxi-learning v1 tick=5\n我\t爱\t4\n我 爱\t北京\t1\n",
        );
        let (rows, report) = load(d);
        assert_eq!(report, LoadReport::default());
        assert_eq!(rows.tick, 7);
        assert_eq!(
            rows.words,
            [WordRow {
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                text: "豪的".into(),
                tick: 2,
            }]
        );
        assert_eq!(rows.counts[0].heat, 2.5);
        assert_eq!(rows.ngrams.len(), 2);
        assert_eq!(rows.ngrams[1].context, ["我", "爱"]);
    }

    #[test]
    fn bad_lines_are_skipped_and_counted() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            WORDS_FILE,
            "# lingxi-learning v1 tick=1\nxx de\t怪\t1\nhao de\t\t1\nhao de\t豪的\n\t豪的\t1\nhao de\t豪的\t1\n",
        );
        put(
            d,
            COUNTS_FILE,
            "# lingxi-learning v1 tick=1\n豪的\tnan\t1\n豪的\t-1\t1\n豪的\t1\t1\textra\n",
        );
        put(
            d,
            NGRAM_FILE,
            "# lingxi-learning v1 tick=1\n我 爱 你\t们\t1\n我\t爱\t0\n\t爱\t1\n我\t爱\t2\n",
        );
        let (rows, report) = load(d);
        assert_eq!(report.skipped_lines, 4 + 3 + 3);
        assert!(report.corrupt_files.is_empty());
        assert_eq!(
            (rows.words.len(), rows.counts.len(), rows.ngrams.len()),
            (1, 0, 1)
        );
    }

    #[test]
    fn the_sentence_marker_is_only_accepted_as_the_first_context() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            NGRAM_FILE,
            "# lingxi-learning v1 tick=1\n<s>\t我\t2\n<s> 我\t爱\t1\n我\t<s>\t1\n我 <s>\t爱\t1\n",
        );
        let (rows, report) = load(d);
        assert_eq!(report.skipped_lines, 2);
        assert!(report.corrupt_files.is_empty());
        let contexts: Vec<&[String]> = rows
            .ngrams
            .iter()
            .map(|row| row.context.as_slice())
            .collect();
        assert_eq!(
            contexts,
            [
                &["<s>".to_string()][..],
                &["<s>".to_string(), "我".to_string()][..]
            ]
        );
    }

    #[test]
    fn the_sentence_marker_is_rejected_in_words_and_counts() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            WORDS_FILE,
            "# lingxi-learning v1 tick=1\nhao\t<s>\t1\nhao de\t豪的\t1\n",
        );
        put(
            d,
            COUNTS_FILE,
            "# lingxi-learning v1 tick=1\n<s>\t1\t1\n豪的\t2\t1\n",
        );
        let (rows, report) = load(d);
        assert_eq!(report.skipped_lines, 2);
        assert!(report.corrupt_files.is_empty());
        assert_eq!(
            rows.words,
            [WordRow {
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                text: "豪的".into(),
                tick: 1,
            }]
        );
        assert_eq!(
            rows.counts,
            [CountRow {
                text: "豪的".into(),
                heat: 2.0,
                last_tick: 1,
            }]
        );
    }

    #[test]
    fn a_bad_header_is_quarantined_and_other_tables_still_load() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(
            d,
            WORDS_FILE,
            "# lingxi-learning v1 tick=2\nhao de\t豪的\t1\n",
        );
        put(d, COUNTS_FILE, "hello\n豪的\t1\t1\n");
        let (rows, report) = load(d);
        assert_eq!(report.corrupt_files, ["counts.tsv"]);
        assert!(rows.counts.is_empty());
        assert_eq!(rows.words.len(), 1);
        assert!(!d.join("counts.tsv").exists());
        assert_eq!(
            std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(),
            "hello\n豪的\t1\t1\n"
        );
    }

    #[test]
    fn unreadable_or_non_utf8_file_is_quarantined_not_overwritten() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        let bytes = [0xff, 0xfe, b'\n', 0x80];
        std::fs::write(d.join(WORDS_FILE), bytes).unwrap();
        put(d, NGRAM_FILE, "");
        let (rows, report) = load(d);
        assert_eq!(rows, Rows::default());
        assert_eq!(report.corrupt_files, ["words.tsv", "ngram.tsv"]);
        // 原字节保留在 .corrupt 里，原名空出来，之后的 persist 不会覆盖用户数据
        assert_eq!(std::fs::read(d.join("words.tsv.corrupt")).unwrap(), bytes);
        assert!(!d.join(WORDS_FILE).exists() && d.join("ngram.tsv.corrupt").exists());
    }

    #[test]
    fn repeated_quarantines_keep_earlier_copies() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(d, COUNTS_FILE, "first\n");
        load(d);
        put(d, COUNTS_FILE, "second\n");
        let (_, report) = load(d);
        assert_eq!(report.corrupt_files, ["counts.tsv"]);
        assert_eq!(
            std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(),
            "first\n"
        );
        assert_eq!(
            std::fs::read_to_string(d.join("counts.tsv.corrupt.1")).unwrap(),
            "second\n"
        );
    }

    #[test]
    fn a_third_quarantine_takes_the_next_free_suffix() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        for body in ["first\n", "second\n", "third\n"] {
            put(d, COUNTS_FILE, body);
            load(d);
        }
        assert_eq!(
            std::fs::read_to_string(d.join("counts.tsv.corrupt.2")).unwrap(),
            "third\n"
        );
        assert!(!d.join("counts.tsv.corrupt.3").exists());
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_quarantine_rename_is_reported_and_the_file_left_in_place() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path().join("ro");
        std::fs::create_dir(&d).unwrap();
        put(&d, WORDS_FILE, "garbage\n");
        // 目录只读：文件读得出来，改名失败
        std::fs::set_permissions(&d, std::fs::Permissions::from_mode(0o555)).unwrap();
        let (rows, report) = load(&d);
        std::fs::set_permissions(&d, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(rows, Rows::default());
        assert_eq!(report.corrupt_files.len(), 1);
        assert!(
            report.corrupt_files[0].starts_with("words.tsv (rename to .corrupt failed:"),
            "{:?}",
            report.corrupt_files
        );
        assert_eq!(
            std::fs::read_to_string(d.join(WORDS_FILE)).unwrap(),
            "garbage\n"
        );
    }

    #[test]
    fn a_header_only_file_is_an_empty_table_and_tick_zero_is_valid() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        put(d, WORDS_FILE, "# lingxi-learning v1 tick=0\n");
        put(d, COUNTS_FILE, "# lingxi-learning v1 tick=0");
        let (rows, report) = load(d);
        assert_eq!(report, LoadReport::default());
        assert_eq!(rows, Rows::default());
        assert!(d.join(WORDS_FILE).exists() && d.join(COUNTS_FILE).exists());
        assert_eq!(parse_header("# lingxi-learning v1 tick=0\n"), Some(0));
    }

    #[test]
    fn headers_parse_strictly() {
        assert_eq!(parse_header("# lingxi-learning v1 tick=12\nx"), Some(12));
        assert_eq!(parse_header("# lingxi-learning v1 tick=\n"), None);
        assert_eq!(parse_header("# lingxi-learning v2 tick=1\n"), None);
        // `str::lines` 把 \r\n 当一个行尾：CRLF 文件照常读
        assert_eq!(parse_header("# lingxi-learning v1 tick=1\r\n"), Some(1));
        assert_eq!(parse_header(""), None);
    }
}
