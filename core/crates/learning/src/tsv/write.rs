//! 写出（spec §8.3）：文本字段禁制表符与换行，写前校验，违规条目丢弃并计数；原子写 = 同目录临时
//! 文件 → `sync_all` → rename。n-gram 前文以空格连，前文里的词含空格同样违规（否则读回时二元会被
//! 当成三元）。行格式函数公开，`lingxi synth-learning` 复用。
use std::fs::File;
use std::io::Write;
use std::path::Path;

use engine::{LearnError, syllable};

use super::validation::{context_word_ok, word_ok};

use super::{
    COUNTS_FILE, EXPRESSIONS_FILE, NGRAM_FILE, PREFERENCES_FILE, Rows, WORDS_FILE, header,
};

/// `音节名 音节名\t文本\t建词tick\n`；空音节、未知音节 id 或文本违规为 None。
pub fn word_line(syllables: &[u16], text: &str, tick: u32) -> Option<String> {
    if syllables.is_empty() || !word_ok(text) {
        return None;
    }
    let names: Option<Vec<&str>> = syllables.iter().map(|&s| syllable(s)).collect();
    Some(format!("{}\t{text}\t{tick}\n", names?.join(" ")))
}

/// `文本\theat\tlast_tick\n`；heat 须有限且非负。
pub fn count_line(text: &str, heat: f32, last_tick: u32) -> Option<String> {
    let ok = word_ok(text) && heat.is_finite() && heat >= 0.0;
    ok.then(|| format!("{text}\t{heat}\t{last_tick}\n"))
}

/// `前文（一或两词以空格连）\t词\t次数\n`；前文词不得含空格，次数 ≥ 1。
pub fn ngram_line(context: &[&str], word: &str, count: u32) -> Option<String> {
    let ok = (1..=2).contains(&context.len())
        && context
            .iter()
            .enumerate()
            .all(|(i, c)| context_word_ok(c, i))
        && word_ok(word)
        && count > 0;
    ok.then(|| format!("{}\t{word}\t{count}\n", context.join(" ")))
}

/// 四个文件的完整内容（含首行）与被丢弃的条目数。
pub struct Rendered {
    pub expressions: String,
    pub preferences: String,
    pub words: String,
    pub counts: String,
    pub ngram: String,
    pub dropped: u32,
}

pub fn render(rows: &Rows) -> Rendered {
    let mut dropped = 0u32;
    let mut keep = |out: &mut String, line: Option<String>| match line {
        Some(line) => out.push_str(&line),
        None => dropped = dropped.saturating_add(1),
    };
    let mut words = header(rows.tick);
    for row in &rows.words {
        keep(&mut words, word_line(&row.syllables, &row.text, row.tick));
    }
    let mut counts = header(rows.tick);
    for row in &rows.counts {
        keep(&mut counts, count_line(&row.text, row.heat, row.last_tick));
    }
    let mut ngram = header(rows.tick);
    for row in &rows.ngrams {
        let context: Vec<&str> = row.context.iter().map(String::as_str).collect();
        keep(&mut ngram, ngram_line(&context, &row.word, row.count));
    }
    let mut expressions = header(rows.tick);
    for row in &rows.expressions {
        keep(&mut expressions, super::expressions::line(row));
    }
    let mut preferences = header(rows.tick);
    for row in &rows.preferences {
        keep(
            &mut preferences,
            (row.last_explicit_tick <= rows.tick)
                .then(|| super::preferences::line(row))
                .flatten(),
        );
    }
    Rendered {
        preferences,
        expressions,
        words,
        counts,
        ngram,
        dropped,
    }
}

/// 建目录后依次原子写四个文件；任一失败即返回，已写完的文件是完整的新版本，未写的保持旧版本。
///
/// 四个文件各自原子，整体不原子，所以写序按依赖排：counts → ngram → words → expressions。用户词的可见性取决于
/// 它在计数表里的热度，若先写 words 而 counts 失败，重开时新词没有热度、低于隐藏阈，表现得像丢了；
/// 反过来先写 counts 再失败，只多出几条计数，无害。n-gram 不影响可见性，夹在中间。
/// rename 之后没有对目录 `fsync`：断电时 rename 本身的持久性依赖文件系统（APFS 通常没问题），
/// 此处只记一笔，v1 不做。
pub fn write_all(dir: &Path, rendered: &Rendered) -> Result<(), LearnError> {
    std::fs::create_dir_all(dir).map_err(|source| LearnError::Persist {
        file: dir.display().to_string(),
        source,
    })?;
    write_atomic(dir, COUNTS_FILE, &rendered.counts)?;
    write_atomic(dir, NGRAM_FILE, &rendered.ngram)?;
    write_atomic(dir, WORDS_FILE, &rendered.words)?;
    write_atomic(dir, EXPRESSIONS_FILE, &rendered.expressions)?;
    write_atomic(dir, PREFERENCES_FILE, &rendered.preferences)
}

/// 同目录临时文件 → 写入 → `sync_all` → rename 覆盖目标。失败时目标文件不被改动，临时文件删除。
pub fn write_atomic(dir: &Path, name: &str, content: &str) -> Result<(), LearnError> {
    let path = dir.join(name);
    let tmp = dir.join(format!("{name}.tmp"));
    let result = write_then_rename(&tmp, &path, content);
    if result.is_err() {
        // 清理失败不掩盖原错误：返回的是写入 / 改名的那个错误；残留的 .tmp 下次落盘会被覆盖
        let _ = std::fs::remove_file(&tmp);
    }
    result.map_err(|source| LearnError::Persist {
        file: path.display().to_string(),
        source,
    })
}

fn write_then_rename(tmp: &Path, path: &Path, content: &str) -> std::io::Result<()> {
    let mut file = File::create(tmp)?;
    file.write_all(content.as_bytes())?;
    file.sync_all()?;
    drop(file);
    std::fs::rename(tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tsv::{CountRow, NgramRow, WordRow};
    use engine::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    #[test]
    fn lines_spell_out_their_fields() {
        assert_eq!(
            word_line(&syl("zhong guo"), "中国", 7).as_deref(),
            Some("zhong guo\t中国\t7\n")
        );
        assert_eq!(
            count_line("中国", 2.5, 9).as_deref(),
            Some("中国\t2.5\t9\n")
        );
        assert_eq!(ngram_line(&["我"], "爱", 3).as_deref(), Some("我\t爱\t3\n"));
        assert_eq!(
            ngram_line(&["我", "爱"], "北京", 1).as_deref(),
            Some("我 爱\t北京\t1\n")
        );
        // 词本身可以含空格（它独占一列），前文不行
        assert!(ngram_line(&["我"], "A 股", 1).is_some());
        // 句首前文 `<s>` 字面写出
        assert_eq!(
            ngram_line(&["<s>"], "我", 3).as_deref(),
            Some("<s>\t我\t3\n")
        );
        assert_eq!(
            ngram_line(&["<s>", "我"], "爱", 1).as_deref(),
            Some("<s> 我\t爱\t1\n")
        );
    }

    #[test]
    fn reserved_marker_is_only_a_leading_context() {
        assert!(word_line(&syl("hao"), "<s>", 1).is_none());
        assert!(count_line("<s>", 1.0, 1).is_none());
        assert!(ngram_line(&["我"], "<s>", 1).is_none());
        assert!(ngram_line(&["我", "<s>"], "你", 1).is_none());
        assert_eq!(
            ngram_line(&["<s>", "我"], "你", 1).as_deref(),
            Some("<s> 我\t你\t1\n")
        );
        assert!(count_line("x<s>", 1.0, 1).is_some());
        let rows = Rows {
            words: vec![WordRow {
                syllables: syl("hao"),
                text: "<s>".into(),
                tick: 1,
            }],
            counts: vec![CountRow {
                text: "<s>".into(),
                heat: 1.0,
                last_tick: 1,
            }],
            ngrams: vec![
                NgramRow {
                    context: vec!["我".into()],
                    word: "<s>".into(),
                    count: 1,
                },
                NgramRow {
                    context: vec!["我".into(), "<s>".into()],
                    word: "你".into(),
                    count: 1,
                },
            ],
            ..Rows::default()
        };
        let rendered = render(&rows);
        assert_eq!(rendered.dropped, 4);
        assert_eq!(rendered.words, header(0));
        assert_eq!(rendered.counts, header(0));
        assert_eq!(rendered.ngram, header(0));
    }

    #[test]
    fn invalid_fields_are_rejected() {
        assert_eq!(word_line(&[], "中国", 1), None);
        assert_eq!(word_line(&[9999], "中国", 1), None);
        assert_eq!(word_line(&syl("zhong"), "中\t国", 1), None);
        assert_eq!(count_line("", 1.0, 1), None);
        assert_eq!(count_line("中\n国", 1.0, 1), None);
        assert_eq!(count_line("中国", f32::NAN, 1), None);
        assert_eq!(count_line("中国", -1.0, 1), None);
        assert_eq!(ngram_line(&[], "爱", 1), None);
        assert_eq!(ngram_line(&["我", "爱", "你"], "们", 1), None);
        assert_eq!(ngram_line(&["我 们"], "爱", 1), None);
        assert_eq!(ngram_line(&["我"], "爱\r", 1), None);
        assert_eq!(ngram_line(&["我"], "爱", 0), None);
    }

    #[test]
    fn v1_render_counts_history_and_overflow_as_dropped_and_roundtrips_active_rows() {
        let preferences = [
            "hao\t好\tP\t0\t0\t4\t4",
            "hao\t豪\tV\t1\t4\t0\t5",
            "hao\t号\tH\t0\t0\t1\t2",
            "hao\t浩\tO\t1\t4\t0\t6",
        ]
        .map(|line| crate::tsv::preferences::parse_current(line).unwrap());
        let rendered = render(&Rows {
            tick: 6,
            preferences: preferences.to_vec(),
            ..Rows::default()
        });
        assert_eq!(rendered.dropped, 2);
        let dir = tempfile::tempdir().unwrap();
        write_all(dir.path(), &rendered).unwrap();
        let (loaded, report) = crate::tsv::read::load(dir.path());
        assert_eq!(report.skipped_lines, 0);
        assert_eq!(loaded.preferences, &preferences[..2]);
    }

    #[test]
    fn render_keeps_headers_and_counts_dropped_rows() {
        let rows = Rows {
            preferences: Vec::new(),
            expressions: Vec::new(),
            tick: 42,
            words: vec![
                WordRow {
                    syllables: syl("hao de"),
                    text: "豪的".into(),
                    tick: 3,
                },
                WordRow {
                    syllables: Vec::new(),
                    text: "坏".into(),
                    tick: 3,
                },
            ],
            counts: vec![CountRow {
                text: "豪的".into(),
                heat: 2.0,
                last_tick: 3,
            }],
            ngrams: vec![NgramRow {
                context: vec!["我 们".into()],
                word: "爱".into(),
                count: 1,
            }],
            ..Rows::default()
        };
        let rendered = render(&rows);
        assert_eq!(rendered.words, "# learning v1 tick=42\nhao de\t豪的\t3\n");
        assert_eq!(rendered.counts, "# learning v1 tick=42\n豪的\t2\t3\n");
        assert_eq!(rendered.ngram, "# learning v1 tick=42\n");
        assert_eq!(rendered.dropped, 2);
    }

    #[test]
    fn write_all_creates_the_directory_and_leaves_no_temp_files() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("a/b");
        let rendered = render(&Rows {
            tick: 1,
            ..Rows::default()
        });
        write_all(&dir, &rendered).unwrap();
        let mut names: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        assert_eq!(
            names,
            [
                "counts.tsv",
                "expressions-v1.tsv",
                "ngram.tsv",
                "selection-preferences-v1.tsv",
                "words.tsv"
            ]
        );
        assert_eq!(
            std::fs::read_to_string(dir.join("words.tsv")).unwrap(),
            "# learning v1 tick=1\n"
        );
    }

    #[test]
    fn a_failed_rename_leaves_no_temp_file_behind() {
        let dir = tempfile::tempdir().unwrap();
        // 目标名被一个非空目录占着：临时文件写得出来，rename 失败
        std::fs::create_dir_all(dir.path().join("words.tsv/inner")).unwrap();
        let err = write_atomic(dir.path(), "words.tsv", "x").unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(!dir.path().join("words.tsv.tmp").exists());
        assert!(
            dir.path().join("words.tsv/inner").exists(),
            "the target is untouched"
        );
    }

    #[test]
    fn user_words_are_written_last_so_a_failed_counts_write_keeps_the_old_words() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("words.tsv"), "old").unwrap();
        // counts.tsv 被非空目录占着：它的 rename 失败，后面的 words.tsv 不该被写
        std::fs::create_dir_all(dir.path().join("counts.tsv/inner")).unwrap();
        let rendered = render(&Rows {
            tick: 1,
            ..Rows::default()
        });
        let err = write_all(dir.path(), &rendered).unwrap_err();
        assert!(err.to_string().contains("counts.tsv"), "{err}");
        assert_eq!(
            std::fs::read_to_string(dir.path().join("words.tsv")).unwrap(),
            "old"
        );
        assert!(!dir.path().join("ngram.tsv").exists());
    }

    #[test]
    fn write_failures_name_the_file() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("not-a-dir");
        std::fs::write(&blocker, "x").unwrap();
        let err = write_all(&blocker, &render(&Rows::default())).unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(err.to_string().contains("not-a-dir"), "{err}");
        // 原文件不被动
        assert_eq!(std::fs::read_to_string(&blocker).unwrap(), "x");
    }
}
