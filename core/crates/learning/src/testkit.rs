//! 测试固定件：给 cli 的测试写一个小学习目录。只在 `cfg(test)` 或 feature `testkit` 下编译，
//! 不是学习层 API。词条手写，与样例词库 `assets/sample/sample.tsv` 的词对得上。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::{Path, PathBuf};

use crate::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE};

/// 一个用户词「好哒 hao da」，建词 tick 3（words 第三列）；它的热度 2 在 `SAMPLE_COUNTS`（counts 第二列），
/// 高于隐藏阈，可见。
pub const SAMPLE_WORDS: &str = "# learning v1 tick=10\nhao da\t好哒\t3\n";
pub const SAMPLE_COUNTS: &str = "# learning v1 tick=10\n好哒\t2\t10\n你好\t4\t10\n得\t4\t10\n";
/// 「你好」之后总是「得」：挂上后 `nihaode` 的首选从「你好的」翻成「你好得」。
pub const SAMPLE_NGRAM: &str = "# learning v1 tick=10\n你好\t得\t10\n";

/// 在 `dir`（不存在则建）写三个样例 TSV。
pub fn write_sample_tables(dir: &Path) {
    std::fs::create_dir_all(dir).expect("create learning dir");
    std::fs::write(dir.join(WORDS_FILE), SAMPLE_WORDS).expect("write words.tsv");
    std::fs::write(dir.join(COUNTS_FILE), SAMPLE_COUNTS).expect("write counts.tsv");
    std::fs::write(dir.join(NGRAM_FILE), SAMPLE_NGRAM).expect("write ngram.tsv");
}

/// 已发布的表；没有 manifest 的固定件仍使用旧版根目录布局。
pub fn current_table(dir: &Path, name: &str) -> PathBuf {
    let manifest = match std::fs::read_to_string(dir.join("learning-current")) {
        Ok(manifest) => manifest,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return dir.join(name),
        Err(error) => panic!("read fixture manifest: {error}"),
    };
    let generation = manifest
        .lines()
        .find_map(|line| line.strip_prefix("generation="))
        .expect("fixture generation");
    dir.join(format!("learning-generation-{generation}"))
        .join(name)
}

/// 用实际加载器与旧版导出器读取规范行，避免内容断言依赖当前持久化版本。
pub fn read_table(dir: &Path, name: &str) -> String {
    let (rows, report) = crate::tsv::read::load(dir);
    assert!(report.blocked_files.is_empty(), "{report:?}");
    let rendered = crate::tsv::write::render(&rows);
    match name {
        crate::tsv::WORDS_FILE => rendered.words,
        crate::tsv::COUNTS_FILE => rendered.counts,
        crate::tsv::NGRAM_FILE => rendered.ngram,
        crate::tsv::EXPRESSIONS_FILE => rendered.expressions,
        crate::tsv::PREFERENCES_FILE => rendered.preferences,
        _ => panic!("unknown fixture table {name}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{FileLearner, LearnerConfig, LoadReport, TableSizes};
    use engine::Learner;

    #[test]
    fn sample_tables_load_cleanly() {
        let root = tempfile::tempdir().unwrap();
        write_sample_tables(root.path());
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report(), &LoadReport::default());
        assert_eq!(
            learner.table_sizes(),
            TableSizes {
                user_words: 1,
                counts: 3,
                ngrams: 1
            }
        );
        // c(你好) = 10、c(你好, 得) = 10、c(得) = 10、N = 10：P2 = 1，μ 截到 0.5
        assert_eq!(learner.personal_log_prob(&["你好"], "得"), Some((0.0, 0.5)));
        assert!(learner.user_words().is_some());
    }
}

thread_local! {
    pub(crate) static EXPRESSION_ROWS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

pub fn take_expression_rows() -> usize {
    EXPRESSION_ROWS.with(|count| count.replace(0))
}
